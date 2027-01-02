//! Pull-reader record table and bounded-memory `iterparse` over the
//! moxml-rs 0.1.30 streaming faces.
//!
//! - `ReaderRecords` is the uniform record table behind `Moxml::Reader`
//!   (`reader_records` on the native adapter). It is built from
//!   `moxml::reader::Reader` steps: element rows carry their qualified
//!   name and source-order attributes, text/CDATA steps surface as text
//!   rows, and parent indices are recovered from the step depths.
//! - `Reader.iterparse_each` / `Reader.iterparse_file_each` drive
//!   `moxml::pipeline` (the bounded-memory incremental scanner) and
//!   reconstruct one element document per completed element, yielding it
//!   to the Ruby block as a parentless `Moxml::Native::Node`. `:top_level`
//!   streams `/*/*` matches through `FilterSink` so memory stays bounded
//!   by the largest top-level subtree; `:full_document` yields every
//!   element in post-order. Documents with a non-UTF-8 encoding (BOM or
//!   XML-declaration encoding) fall back to `moxml::reader::iterparse`,
//!   whose parse supports the decoding the UTF-8-only pipeline does not;
//!   that fallback materializes the parsed document.

use std::cell::RefCell;
use std::fs::File;
use std::io::{Cursor, Read, Seek, SeekFrom};
use std::rc::Rc;
use std::sync::Arc;

use magnus::scan_args::scan_args;
use magnus::{function, method, prelude::*, Error, RHash, Ruby, TryConvert, Value};
use moxml::document::{Document, Error as MoxmlError, NodeId, QName, Result as MoxmlResult};
use moxml::materializer::{MaterializedKind, MaterializedRecord};
use moxml::pipeline::{
    EventSink, FilterSink, Pipeline, PipelineError, PipelineStats, RecordSink, Selector,
    StartElement,
};
use moxml::reader::IterparseMode;

use crate::convert::Opts;
use crate::{
    native_error, parse_error, DocumentHandle, DocumentState, NodeHandle, NodeRef, SharedDoc,
};

const XML_NS: &str = "http://www.w3.org/XML/1998/namespace";

/// Default cap for the pipeline's per-token / element-frame buffers.
/// The pipeline is bounded by this cap and by the largest yielded
/// subtree; 16 MiB keeps large text payloads (base64 / embedded text)
/// from tripping the default 1 MiB moxml-rs pipeline cap.
const DEFAULT_MAX_BUFFER_BYTES: usize = 16 * 1024 * 1024;

fn wrong_type(ruby: &Ruby, what: &str) -> Error {
    Error::new(
        ruby.exception_type_error(),
        format!("wrong argument type (expected Moxml::Native::{what})"),
    )
}

// ---- Reader record table -------------------------------------------------

struct ReaderAttr {
    name: String,
    value: String,
    has_ws: bool,
}

struct ReaderRow {
    element: bool,
    view: String,
    parent: Option<usize>,
    attr_first: usize,
    attr_count: usize,
}

/// The record table consumed by `Moxml::Reader` (leptris-parity surface:
/// `count`, `element?`, `view`, `parent`, `attr_*`).
#[magnus::wrap(class = "Moxml::Native::ReaderRecords", free_immediately)]
pub(crate) struct ReaderRecordsHandle {
    rows: Vec<ReaderRow>,
    attrs: Vec<ReaderAttr>,
}

impl ReaderRecordsHandle {
    fn from_xml(xml: &[u8]) -> MoxmlResult<Self> {
        let mut reader = moxml::reader::Reader::new(xml)?;
        let mut rows: Vec<ReaderRow> = Vec::new();
        let mut attrs: Vec<ReaderAttr> = Vec::new();
        // Open element row indices; aligned by the step's element depth.
        let mut stack: Vec<usize> = Vec::new();
        while reader.read() {
            match reader.node_type() {
                Some(moxml::reader::TYPE_ELEMENT) => {
                    let depth = reader.node_depth();
                    while stack.len() > depth {
                        stack.pop();
                    }
                    let parent = stack.last().copied();
                    let attr_first = attrs.len();
                    // moxml-rs normalizes literal attribute whitespace
                    // at parse time; any tab/newline/CR still present
                    // came from a character reference. Moxml::Reader's
                    // contract normalizes those to spaces via the
                    // `attr_value_has_ws?` flag (matching the leptris
                    // drain table).
                    for (name, value) in reader.attribute_pairs() {
                        let has_ws = value.bytes().any(|b| matches!(b, b'\t' | b'\n' | b'\r'));
                        attrs.push(ReaderAttr {
                            name,
                            value,
                            has_ws,
                        });
                    }
                    let index = rows.len();
                    rows.push(ReaderRow {
                        element: true,
                        view: reader.name().unwrap_or_default().to_string(),
                        parent,
                        attr_first,
                        attr_count: attrs.len() - attr_first,
                    });
                    stack.push(index);
                }
                Some(moxml::reader::TYPE_TEXT) => {
                    let Some(value) = reader.value() else {
                        continue;
                    };
                    if value.is_empty() {
                        continue;
                    }
                    // Text steps arrive while their owning element is
                    // the top of the stack; document-level whitespace
                    // outside the root has no parent row and is skipped.
                    if let Some(&parent) = stack.last() {
                        rows.push(ReaderRow {
                            element: false,
                            view: value.to_string(),
                            parent: Some(parent),
                            attr_first: attrs.len(),
                            attr_count: 0,
                        });
                    }
                }
                Some(moxml::reader::TYPE_END_ELEMENT) => {
                    // Close the matching element row so following text
                    // rows attach to the right parent.
                    stack.pop();
                }
                _ => {}
            }
        }
        Ok(ReaderRecordsHandle { rows, attrs })
    }
}

fn reader_records_open(ruby: &Ruby, args: &[Value]) -> Result<ReaderRecordsHandle, Error> {
    let args = scan_args::<(magnus::RString,), (), (), (), RHash, ()>(args)?;
    let (xml,): (magnus::RString,) = args.required;
    let bytes = unsafe { xml.as_slice() };
    ReaderRecordsHandle::from_xml(bytes).map_err(|error| parse_error(ruby, error))
}

fn records_count(ruby: &Ruby, rb_self: Value) -> Result<usize, Error> {
    let records: &ReaderRecordsHandle =
        TryConvert::try_convert(rb_self).map_err(|_| wrong_type(ruby, "ReaderRecords"))?;
    Ok(records.rows.len())
}

fn records_element_p(ruby: &Ruby, rb_self: Value, index: usize) -> Result<bool, Error> {
    let records: &ReaderRecordsHandle =
        TryConvert::try_convert(rb_self).map_err(|_| wrong_type(ruby, "ReaderRecords"))?;
    Ok(records.rows.get(index).is_some_and(|row| row.element))
}

fn records_view(ruby: &Ruby, rb_self: Value, index: usize) -> Result<String, Error> {
    let records: &ReaderRecordsHandle =
        TryConvert::try_convert(rb_self).map_err(|_| wrong_type(ruby, "ReaderRecords"))?;
    Ok(records
        .rows
        .get(index)
        .map(|row| row.view.clone())
        .unwrap_or_default())
}

fn records_parent(ruby: &Ruby, rb_self: Value, index: usize) -> Result<Option<usize>, Error> {
    let records: &ReaderRecordsHandle =
        TryConvert::try_convert(rb_self).map_err(|_| wrong_type(ruby, "ReaderRecords"))?;
    Ok(records.rows.get(index).and_then(|row| row.parent))
}

fn records_attr_first(ruby: &Ruby, rb_self: Value, index: usize) -> Result<usize, Error> {
    let records: &ReaderRecordsHandle =
        TryConvert::try_convert(rb_self).map_err(|_| wrong_type(ruby, "ReaderRecords"))?;
    Ok(records
        .rows
        .get(index)
        .map(|row| row.attr_first)
        .unwrap_or(0))
}

fn records_attr_count_of(ruby: &Ruby, rb_self: Value, index: usize) -> Result<usize, Error> {
    let records: &ReaderRecordsHandle =
        TryConvert::try_convert(rb_self).map_err(|_| wrong_type(ruby, "ReaderRecords"))?;
    Ok(records
        .rows
        .get(index)
        .map(|row| row.attr_count)
        .unwrap_or(0))
}

fn records_attr_name(ruby: &Ruby, rb_self: Value, index: usize) -> Result<String, Error> {
    let records: &ReaderRecordsHandle =
        TryConvert::try_convert(rb_self).map_err(|_| wrong_type(ruby, "ReaderRecords"))?;
    Ok(records
        .attrs
        .get(index)
        .map(|attr| attr.name.clone())
        .unwrap_or_default())
}

fn records_attr_value(ruby: &Ruby, rb_self: Value, index: usize) -> Result<String, Error> {
    let records: &ReaderRecordsHandle =
        TryConvert::try_convert(rb_self).map_err(|_| wrong_type(ruby, "ReaderRecords"))?;
    Ok(records
        .attrs
        .get(index)
        .map(|attr| attr.value.clone())
        .unwrap_or_default())
}

fn records_attr_value_has_ws_p(ruby: &Ruby, rb_self: Value, index: usize) -> Result<bool, Error> {
    let records: &ReaderRecordsHandle =
        TryConvert::try_convert(rb_self).map_err(|_| wrong_type(ruby, "ReaderRecords"))?;
    Ok(records.attrs.get(index).is_some_and(|attr| attr.has_ws))
}

// `Moxml::Reader` never calls #free (leptris records are freed by the
// binding's finalizer); kept for surface parity.
fn records_free(_ruby: &Ruby, _rb_self: Value) -> Result<(), Error> {
    Ok(())
}

// ---- iterparse: record-to-document reconstruction ------------------------

/// One reconstructed node in the subtree being assembled from the
/// pipeline's post-order records.
struct TreeNode {
    record: MaterializedRecord,
    children: Vec<TreeNode>,
}

fn qname_from(prefix: Option<&str>, local: &str, namespace: Option<&str>) -> MoxmlResult<QName> {
    match namespace.filter(|uri| !uri.is_empty()) {
        Some(uri) => Ok(QName::ns(prefix, local, uri)),
        None => {
            if let Some(prefix) = prefix {
                Err(MoxmlError::UnboundPrefix(prefix.to_string()))
            } else {
                Ok(QName::local(local))
            }
        }
    }
}

fn lookup_scope<'a>(
    scope: &'a [(Option<String>, String)],
    prefix: Option<&str>,
) -> Option<&'a str> {
    scope
        .iter()
        .rev()
        .find(|(bound, _)| bound.as_deref() == prefix)
        .map(|(_, uri)| uri.as_str())
}

/// Installs an element's namespace declarations, attributes and name
/// needs on `id`, returning the resulting scope for its children.
///
/// Mirrors moxml-rs's node serializer (`write_open`): own declarations
/// first, then the bindings the element name and its attributes need
/// that are not already in scope; `xml` is prebound.
fn apply_element(
    doc: &mut Document,
    id: NodeId,
    record: &MaterializedRecord,
    parent_scope: &[(Option<String>, String)],
) -> MoxmlResult<Vec<(Option<String>, String)>> {
    let mut scope = parent_scope.to_vec();
    let mut declarations: Vec<(Option<String>, String)> = Vec::new();
    for (prefix, uri) in &record.namespaces {
        declarations.push((prefix.clone(), uri.clone()));
        scope.push((prefix.clone(), uri.clone()));
    }
    let mut need = |prefix: Option<&str>, uri: Option<&str>| -> MoxmlResult<()> {
        let want = uri.filter(|u| !u.is_empty()).unwrap_or("");
        let have = lookup_scope(&scope, prefix).unwrap_or("");
        if have != want {
            if declarations
                .iter()
                .any(|(bound, _)| bound.as_deref() == prefix)
            {
                return Err(MoxmlError::InvalidContent(format!(
                    "prefix '{}' is bound to two different namespaces on one element",
                    prefix.unwrap_or("")
                )));
            }
            declarations.push((prefix.map(str::to_string), want.to_string()));
            scope.push((prefix.map(str::to_string), want.to_string()));
        }
        Ok(())
    };
    let element_ns = record
        .namespace_uri
        .as_deref()
        .filter(|uri| !uri.is_empty());
    match record.prefix.as_deref() {
        Some(prefix) => {
            if element_ns.is_none() {
                return Err(MoxmlError::UnboundPrefix(prefix.to_string()));
            }
            need(Some(prefix), element_ns)?;
        }
        None => need(None, element_ns)?,
    }
    for attr in &record.attributes {
        if let Some(prefix) = attr.prefix.as_deref() {
            let attr_ns = attr.namespace_uri.as_deref().filter(|uri| !uri.is_empty());
            if attr_ns.is_none() {
                return Err(MoxmlError::UnboundPrefix(prefix.to_string()));
            }
            need(Some(prefix), attr_ns)?;
        }
    }
    for (prefix, uri) in &declarations {
        doc.declare_namespace(id, prefix.as_deref(), uri)?;
    }
    for attr in &record.attributes {
        let qname = qname_from(
            attr.prefix.as_deref(),
            &attr.name,
            attr.namespace_uri.as_deref(),
        )?;
        doc.set_attribute(id, qname, &attr.value)?;
    }
    Ok(scope)
}

fn append_tree_node(
    doc: &mut Document,
    parent: NodeId,
    node: &TreeNode,
    parent_scope: &[(Option<String>, String)],
) -> MoxmlResult<()> {
    let record = &node.record;
    if record.kind == MaterializedKind::Element {
        let local = record.qname.as_deref().unwrap_or("");
        let qname = qname_from(
            record.prefix.as_deref(),
            local,
            record.namespace_uri.as_deref(),
        )?;
        let id = doc.append_element(parent, qname)?;
        let scope = apply_element(doc, id, record, parent_scope)?;
        for child in &node.children {
            append_tree_node(doc, id, child, &scope)?;
        }
        return Ok(());
    }
    let text = record.text.as_deref().unwrap_or("");
    match record.kind {
        MaterializedKind::Text => {
            doc.append_text(parent, text)?;
        }
        MaterializedKind::CData => {
            doc.append_cdata(parent, text)?;
        }
        MaterializedKind::Comment => {
            doc.append_comment(parent, text)?;
        }
        MaterializedKind::ProcessingInstruction => {
            doc.append_processing_instruction(parent, record.qname.as_deref().unwrap_or(""), text)?;
        }
        MaterializedKind::EntityReference => {
            let name = record
                .qname
                .as_deref()
                .filter(|name| !name.is_empty())
                .unwrap_or(text)
                .trim_start_matches('&')
                .trim_end_matches(';');
            doc.append_entity_reference(parent, name)?;
        }
        MaterializedKind::Element => unreachable!(),
    }
    Ok(())
}

/// Builds a standalone document for one element subtree from its
/// materialized record.
fn build_document(node: &TreeNode) -> MoxmlResult<Document> {
    let record = &node.record;
    if record.kind != MaterializedKind::Element {
        return Err(MoxmlError::InvalidNode);
    }
    let local = record.qname.as_deref().unwrap_or("");
    let qname = qname_from(
        record.prefix.as_deref(),
        local,
        record.namespace_uri.as_deref(),
    )?;
    let mut doc = Document::with_root(qname)?;
    let root = doc.root();
    let prebound = vec![(Some("xml".to_string()), XML_NS.to_string())];
    let scope = apply_element(&mut doc, root, record, &prebound)?;
    for child in &node.children {
        append_tree_node(&mut doc, root, child, &scope)?;
    }
    Ok(doc)
}

fn yield_element(ruby: &Ruby, node: &TreeNode, error: &RefCell<Option<Error>>) {
    if error.borrow().is_some() {
        return;
    }
    match build_document(node) {
        Ok(doc) => {
            let root_id = doc.root();
            let handle = DocumentHandle::from_document(doc, None);
            let node_handle = handle.node(NodeRef::Arena(root_id));
            let result: Result<Value, Error> = ruby.yield_value(node_handle);
            if let Err(err) = result {
                *error.borrow_mut() = Some(err);
            }
        }
        Err(err) => {
            *error.borrow_mut() = Some(crate::moxml_error(ruby, err));
        }
    }
}

/// Feeds one post-order `MaterializedRecord` into the open-element frame
/// stack, emitting completed elements (depths are relative to the
/// stream's base element, 0 for the first forwarded element).
fn feed_record<F: FnMut(&TreeNode)>(
    frames: &mut Vec<Vec<TreeNode>>,
    record: &MaterializedRecord,
    yield_all: bool,
    emit: &mut F,
) {
    let depth = record.depth;
    if record.kind == MaterializedKind::Element {
        let children = if frames.len() > depth {
            let taken = std::mem::take(&mut frames[depth]);
            frames.truncate(depth);
            taken
        } else {
            frames.truncate(depth);
            Vec::new()
        };
        let node = TreeNode {
            record: record.clone(),
            children,
        };
        if yield_all || depth == 0 {
            emit(&node);
        }
        if depth == 0 {
            frames.clear();
        } else {
            if frames.len() < depth {
                frames.resize_with(depth, Vec::new);
            }
            frames[depth - 1].push(node);
        }
    } else if depth > 0 {
        if frames.len() < depth {
            frames.resize_with(depth, Vec::new);
        }
        frames[depth - 1].push(TreeNode {
            record: record.clone(),
            children: Vec::new(),
        });
    }
}

/// `RecordSink` wrapper that aborts the pipeline as soon as the Ruby
/// block raises or `break`s, so a stopped iteration does not keep
/// scanning the rest of a large document.
struct AbortableSink<S> {
    inner: S,
    error: Rc<RefCell<Option<Error>>>,
}

impl<S> AbortableSink<S> {
    fn new(inner: S, error: Rc<RefCell<Option<Error>>>) -> Self {
        AbortableSink { inner, error }
    }
}

fn aborted() -> PipelineError {
    PipelineError::Io(std::io::Error::new(
        std::io::ErrorKind::Other,
        "ruby callback aborted",
    ))
}

impl<S: EventSink> AbortableSink<S> {
    fn check(&self) -> moxml::pipeline::Result<()> {
        if self.error.borrow().is_some() {
            Err(aborted())
        } else {
            Ok(())
        }
    }
}

impl<S: EventSink> EventSink for AbortableSink<S> {
    fn start_document(&mut self) -> moxml::pipeline::Result<()> {
        self.check()?;
        self.inner.start_document()
    }

    fn end_document(&mut self) -> moxml::pipeline::Result<()> {
        self.check()?;
        self.inner.end_document()
    }

    fn start_element(&mut self, event: &StartElement<'_>) -> moxml::pipeline::Result<()> {
        self.check()?;
        self.inner.start_element(event)
    }

    fn end_element(&mut self, name: &str) -> moxml::pipeline::Result<()> {
        // The record (and its Ruby yield) is emitted inside the
        // inner sink's end_element; a failure is reported before the
        // next event is processed (or after the run when the element
        // was the document root).
        self.check()?;
        self.inner.end_element(name)
    }

    fn characters(&mut self, text: &str) -> moxml::pipeline::Result<()> {
        self.check()?;
        self.inner.characters(text)
    }

    fn cdata(&mut self, text: &str) -> moxml::pipeline::Result<()> {
        self.check()?;
        self.inner.cdata(text)
    }

    fn comment(&mut self, text: &str) -> moxml::pipeline::Result<()> {
        self.check()?;
        self.inner.comment(text)
    }

    fn processing_instruction(&mut self, target: &str, data: &str) -> moxml::pipeline::Result<()> {
        self.check()?;
        self.inner.processing_instruction(target, data)
    }

    fn buffered_bytes(&self) -> usize {
        self.inner.buffered_bytes()
    }

    fn bytes_out(&self) -> u64 {
        self.inner.bytes_out()
    }

    fn records(&self) -> u64 {
        self.inner.records()
    }
}

fn pipeline_error(ruby: &Ruby, error: PipelineError) -> Error {
    match error {
        PipelineError::Xml(err) => parse_error(ruby, err),
        PipelineError::BufferLimit { limit, requested } => native_error(
            ruby,
            format!(
                "iterparse token buffer exceeded (limit {limit} bytes, requested {requested} bytes); \
                 raise the cap with max_buffer_bytes:"
            ),
        ),
        PipelineError::Io(err) => Error::new(
            ruby.exception_io_error(),
            format!("iterparse I/O error: {err}"),
        ),
        PipelineError::Selector(message) => {
            native_error(ruby, format!("iterparse selector error: {message}"))
        }
    }
}

/// Streams `reader` through the bounded-memory pipeline and yields each
/// selected element document as a `Moxml::Native::Node`.
fn run_pipeline_iterparse<R: Read>(
    ruby: &Ruby,
    source: R,
    mode: IterparseMode,
    max_buffer_bytes: usize,
) -> Result<(), Error> {
    let error: Rc<RefCell<Option<Error>>> = Rc::new(RefCell::new(None));
    let frames: Rc<RefCell<Vec<Vec<TreeNode>>>> = Rc::new(RefCell::new(Vec::new()));
    let yield_all = mode == IterparseMode::FullDocument;
    let callback = {
        let error = Rc::clone(&error);
        let frames = Rc::clone(&frames);
        move |record: &MaterializedRecord| {
            if error.borrow().is_some() {
                return;
            }
            let mut frames = frames.borrow_mut();
            let mut emit = |node: &TreeNode| yield_element(ruby, node, &error);
            feed_record(&mut frames, record, yield_all, &mut emit);
        }
    };
    let sink = RecordSink::new(callback, max_buffer_bytes);
    let pipeline = Pipeline::new().with_max_buffer_bytes(max_buffer_bytes);
    let result: moxml::pipeline::Result<PipelineStats> = match mode {
        IterparseMode::TopLevel => {
            // `/*/*` selects the document element's children: each match
            // is forwarded as its own record window with depth 0 at the
            // matched root.
            let selector = Selector::parse("/*/*").map_err(|err| pipeline_error(ruby, err))?;
            let sink = AbortableSink::new(sink, Rc::clone(&error));
            let sink = FilterSink::new(selector, sink);
            pipeline.run(source, sink).map(|(_, stats)| stats)
        }
        IterparseMode::FullDocument => {
            let sink = AbortableSink::new(sink, Rc::clone(&error));
            pipeline.run(source, sink).map(|(_, stats)| stats)
        }
    };
    if let Some(ruby_error) = error.borrow_mut().take() {
        return Err(ruby_error);
    }
    match result {
        Ok(_) => Ok(()),
        Err(err) => Err(pipeline_error(ruby, err)),
    }
}

// ---- non-UTF-8 fallback: engine reader::iterparse callback ----------------

/// Whether the source needs the decoding-capable (materializing) engine
/// reader instead of the UTF-8-only streaming pipeline.
fn needs_engine_fallback(bytes: &[u8]) -> bool {
    if bytes.starts_with(&[0x00, 0x00, 0xFE, 0xFF]) || bytes.starts_with(&[0xFF, 0xFE]) {
        return true;
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        return true;
    }
    if bytes.iter().take(4).any(|byte| *byte == 0) {
        return true;
    }
    let Some(decl) = xml_declaration(bytes) else {
        return false;
    };
    let Some(encoding) = encoding_attr(decl) else {
        return false;
    };
    let lower = encoding.to_ascii_lowercase();
    !matches!(lower.as_str(), "utf-8" | "utf8" | "us-ascii" | "ascii")
}

fn xml_declaration(bytes: &[u8]) -> Option<&[u8]> {
    let start = if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        3
    } else {
        0
    };
    let rest = bytes.get(start..)?;
    if !rest.starts_with(b"<?xml") {
        return None;
    }
    let end = rest.windows(2).position(|window| window == b"?>")?;
    Some(&rest[..end + 2])
}

fn encoding_attr(decl: &[u8]) -> Option<String> {
    let text = std::str::from_utf8(decl).ok()?;
    let index = text.find("encoding")?;
    let rest = text[index + "encoding".len()..].trim_start();
    let rest = rest.strip_prefix('=')?.trim_start();
    let quote = rest.chars().next()?;
    if quote != '"' && quote != '\'' {
        return None;
    }
    let rest = &rest[1..];
    let end = rest.find(quote)?;
    Some(rest[..end].to_string())
}

/// Engine `reader::iterparse` callback path for non-UTF-8 sources. The
/// engine decodes the source, parses the document, and invokes the
/// callback per completed element; `:top_level` imports each element
/// through its serialized subtree and `:full_document` yields nodes
/// from one shared document (preserving parent links, like leptris).
fn run_engine_fallback(ruby: &Ruby, bytes: &[u8], mode: IterparseMode) -> Result<(), Error> {
    let error: RefCell<Option<Error>> = RefCell::new(None);
    let shared: RefCell<Option<SharedDoc>> = RefCell::new(None);
    let mut build_error: Option<MoxmlError> = None;
    let result = moxml::reader::iterparse(bytes, mode, |doc, id| {
        if error.borrow().is_some() || build_error.is_some() {
            return;
        }
        let node_handle = match mode {
            IterparseMode::TopLevel => {
                let xml = match doc.to_xml_node(id) {
                    Ok(xml) => xml,
                    Err(err) => {
                        build_error = Some(err);
                        return;
                    }
                };
                let fresh = match Document::parse(xml.as_bytes()) {
                    Ok(fresh) => fresh,
                    Err(err) => {
                        build_error = Some(err);
                        return;
                    }
                };
                let root_id = fresh.root();
                let handle = DocumentHandle::from_document(fresh, None);
                handle.node(NodeRef::Arena(root_id))
            }
            IterparseMode::FullDocument => {
                let shared_doc = {
                    let mut slot = shared.borrow_mut();
                    if slot.is_none() {
                        *slot = Some(Arc::new(parking_lot::Mutex::new(DocumentState {
                            doc: doc.clone(),
                            empty: false,
                            source: None,
                        })));
                    }
                    Arc::clone(slot.as_ref().expect("just initialized"))
                };
                NodeHandle {
                    doc: shared_doc,
                    inner: NodeRef::Arena(id),
                }
            }
        };
        let result: Result<Value, Error> = ruby.yield_value(node_handle);
        if let Err(err) = result {
            *error.borrow_mut() = Some(err);
        }
    });
    if let Some(ruby_error) = error.into_inner() {
        return Err(ruby_error);
    }
    if let Some(err) = build_error {
        return Err(crate::moxml_error(ruby, err));
    }
    result.map_err(|err| parse_error(ruby, err))
}

// ---- bindings ------------------------------------------------------------

fn iterparse_mode(ruby: &Ruby, opts: &Opts) -> Result<IterparseMode, Error> {
    match opts.string("mode", "top_level")?.as_str() {
        "top_level" | "top-level" => Ok(IterparseMode::TopLevel),
        "full_document" | "full-document" => Ok(IterparseMode::FullDocument),
        other => Err(Error::new(
            ruby.exception_arg_error(),
            format!("mode must be :top_level or :full_document (got {other:?})"),
        )),
    }
}

fn iterparse_each(ruby: &Ruby, args: &[Value]) -> Result<(), Error> {
    let args = scan_args::<(magnus::RString,), (), (), (), RHash, ()>(args)?;
    let (xml,): (magnus::RString,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    if !ruby.block_given() {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "iterparse_each requires a block",
        ));
    }
    let mode = iterparse_mode(ruby, &opts)?;
    let max_buffer_bytes = opts
        .opt_usize("max_buffer_bytes")?
        .unwrap_or(DEFAULT_MAX_BUFFER_BYTES);
    if max_buffer_bytes == 0 {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "max_buffer_bytes must be positive",
        ));
    }
    // Copy the Ruby string bytes before any Ruby call: the block is
    // yielded mid-iteration and GC must not be able to move/free the
    // source buffer while the scanner reads it.
    let bytes = unsafe { xml.as_slice() }.to_vec();
    if needs_engine_fallback(&bytes) {
        return run_engine_fallback(ruby, &bytes, mode);
    }
    run_pipeline_iterparse(ruby, Cursor::new(bytes), mode, max_buffer_bytes)
}

fn iterparse_file_each(ruby: &Ruby, args: &[Value]) -> Result<(), Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (path,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    if !ruby.block_given() {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "iterparse_file_each requires a block",
        ));
    }
    let mode = iterparse_mode(ruby, &opts)?;
    let max_buffer_bytes = opts
        .opt_usize("max_buffer_bytes")?
        .unwrap_or(DEFAULT_MAX_BUFFER_BYTES);
    if max_buffer_bytes == 0 {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "max_buffer_bytes must be positive",
        ));
    }
    let mut file = match File::open(&path) {
        Ok(file) => file,
        Err(_) => {
            // Re-run through Ruby so the platform-accurate exception
            // class (Errno::ENOENT, Errno::EACCES, ...) is raised.
            let opened: Value = ruby
                .module_kernel()
                .funcall("open", (path.as_str(), "rb"))?;
            let _: Value = opened.funcall("close", ())?;
            return Err(Error::new(
                ruby.exception_io_error(),
                format!("cannot open {path}"),
            ));
        }
    };
    let mut head = [0u8; 512];
    let read = file.read(&mut head).map_err(|err| {
        Error::new(
            ruby.exception_io_error(),
            format!("cannot read {path}: {err}"),
        )
    })?;
    if needs_engine_fallback(&head[..read]) {
        let mut bytes = Vec::new();
        file.seek(SeekFrom::Start(0)).map_err(|err| {
            Error::new(
                ruby.exception_io_error(),
                format!("cannot seek {path}: {err}"),
            )
        })?;
        file.read_to_end(&mut bytes).map_err(|err| {
            Error::new(
                ruby.exception_io_error(),
                format!("cannot read {path}: {err}"),
            )
        })?;
        return run_engine_fallback(ruby, &bytes, mode);
    }
    file.seek(SeekFrom::Start(0)).map_err(|err| {
        Error::new(
            ruby.exception_io_error(),
            format!("cannot seek {path}: {err}"),
        )
    })?;
    run_pipeline_iterparse(ruby, file, mode, max_buffer_bytes)
}

pub(crate) fn init(
    _ruby: &Ruby,
    native: &magnus::RModule,
    reader: &magnus::RModule,
) -> Result<(), Error> {
    let records = native.define_class("ReaderRecords", _ruby.class_object())?;
    records.define_method("count", method!(records_count, 0))?;
    records.define_method("element?", method!(records_element_p, 1))?;
    records.define_method("view", method!(records_view, 1))?;
    records.define_method("parent", method!(records_parent, 1))?;
    records.define_method("attr_first", method!(records_attr_first, 1))?;
    records.define_method("attr_count_of", method!(records_attr_count_of, 1))?;
    records.define_method("attr_name", method!(records_attr_name, 1))?;
    records.define_method("attr_value", method!(records_attr_value, 1))?;
    records.define_method(
        "attr_value_has_ws?",
        method!(records_attr_value_has_ws_p, 1),
    )?;
    records.define_method("free", method!(records_free, 0))?;

    reader.define_module_function("records", function!(reader_records_open, -1))?;
    reader.define_module_function("iterparse_each", function!(iterparse_each, -1))?;
    reader.define_module_function("iterparse_file_each", function!(iterparse_file_each, -1))?;
    Ok(())
}
