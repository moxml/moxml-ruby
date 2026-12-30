//! magnus 0.9.5 native Rust engine behind the Moxml Ruby API.
//!
//! The processing model is `moxml` (moxml-rs): parse, serialize, canonicalize,
//! canonical digest, XPath 1.0, HTML parse, and an arena of nodes addressed by
//! `NodeId`. Ruby never sees a contract wrapper: `Document`, `Node` and
//! `NodeSet` are thin typed-data handles over a shared `Arc<Mutex<Document>>`
//! plus a copyable node reference (arena `NodeId`, or an XPath-synthesized
//! attribute/namespace node), so wrapping a node allocates no Ruby ivars and
//! no per-node contract state.

mod convert;
mod ffi;

use std::collections::HashMap;
use std::ops::{Deref, DerefMut};
use std::sync::Arc;

use parking_lot::{Mutex, MutexGuard};

use magnus::{
    function, method,
    prelude::*,
    r_hash::ForEach,
    rb_sys::AsRawValue,
    scan_args::{get_kwargs, scan_args},
    Error, ExceptionClass, RArray, RHash, RString, Ruby, Symbol, TryConvert, TypedData, Value,
};
use moxml::c14n::CanonicalizeOptions;
use moxml::document::{
    Document, Error as MoxmlError, NodeId, NodeKind, QName, Result as MoxmlResult,
};

use convert::{
    build_xpath_map, convert_raw, eval_xpath, parse_raw_document, parse_serialized,
    xpath_serialize_options, RawDocument, XPathEntry, XPathNodeClass, XPathOutcome,
};

/// Default moxml parser policy depth cap (ParserPolicy::default().max_depth).
const MAX_DEPTH: usize = 256;

struct DocumentState {
    /// Materialized moxml arena. `None` for a freshly parsed document: the
    /// raw libleptris DOM is the parsed source of truth until a model
    /// operation (read, write, serialize, XPath) needs the arena.
    doc: Option<Document>,
    /// The raw libleptris DOM. Retained after the arena is built for fast
    /// XPath evaluation, when it still matches the arena. Cleared on any
    /// mutation.
    xpath_raw: Option<RawDocument>,
    /// Raw node address -> arena NodeId, built lazily for `xpath_raw`.
    xpath_map: Option<HashMap<usize, NodeId>>,
}

impl DocumentState {
    fn from_document(doc: Document) -> Self {
        DocumentState {
            doc: Some(doc),
            xpath_raw: None,
            xpath_map: None,
        }
    }

    fn from_raw(raw: RawDocument) -> Self {
        DocumentState {
            doc: None,
            xpath_raw: Some(raw),
            xpath_map: None,
        }
    }

    fn ensure_model(&mut self) -> MoxmlResult<()> {
        if self.doc.is_none() {
            let raw = self.xpath_raw.as_ref().ok_or(MoxmlError::InvalidNode)?;
            self.doc = Some(convert_raw(raw, MAX_DEPTH)?);
        }
        Ok(())
    }

    fn invalidate_xpath(&mut self) {
        self.xpath_raw = None;
        self.xpath_map = None;
    }

    fn ensure_xpath(&mut self) -> MoxmlResult<()> {
        self.ensure_model()?;
        if self.xpath_raw.is_none() {
            let xml = self
                .doc
                .as_ref()
                .ok_or(MoxmlError::InvalidNode)?
                .to_xml_with(&xpath_serialize_options())?;
            self.xpath_raw = Some(parse_serialized(&xml)?);
            self.xpath_map = None;
        }
        if self.xpath_map.is_none() {
            let raw = self.xpath_raw.as_ref().ok_or(MoxmlError::InvalidNode)?;
            let doc = self.doc.as_ref().ok_or(MoxmlError::InvalidNode)?;
            self.xpath_map = Some(build_xpath_map(doc, raw)?);
        }
        Ok(())
    }

    fn eval_xpath(
        &mut self,
        expression: &str,
        namespaces: &HashMap<String, String>,
    ) -> MoxmlResult<XPathOutcome> {
        self.ensure_xpath()?;
        let raw = self.xpath_raw.as_ref().ok_or(MoxmlError::InvalidNode)?;
        let map = self.xpath_map.as_ref().ok_or(MoxmlError::InvalidNode)?;
        eval_xpath(raw, map, expression, namespaces)
    }
}

type SharedDoc = Arc<Mutex<DocumentState>>;

fn lock_doc(shared: &SharedDoc) -> MutexGuard<'_, DocumentState> {
    shared.lock()
}

/// A document lock with the moxml arena guaranteed materialized.
struct ModelGuard<'a> {
    state: MutexGuard<'a, DocumentState>,
}

impl Deref for ModelGuard<'_> {
    type Target = Document;

    fn deref(&self) -> &Document {
        self.state
            .doc
            .as_ref()
            .expect("model materialized by lock_model")
    }
}

impl DerefMut for ModelGuard<'_> {
    fn deref_mut(&mut self) -> &mut Document {
        self.state
            .doc
            .as_mut()
            .expect("model materialized by lock_model")
    }
}

impl ModelGuard<'_> {
    fn invalidate_xpath(&mut self) {
        self.state.invalidate_xpath();
    }
}

fn lock_model(shared: &SharedDoc) -> MoxmlResult<ModelGuard<'_>> {
    let mut state = lock_doc(shared);
    state.ensure_model()?;
    Ok(ModelGuard { state })
}

extern "C" {
    /// Ruby's own typed-data checks (ruby/internal/core/rtypeddata.h). Used
    /// instead of magnus's `TryConvert for &T`, which wraps
    /// `rb_check_typeddata` in `rb_protect` on every method call. Calling the
    /// kind check first guarantees the cast cannot raise, so no protected
    /// frame is needed.
    fn rb_typeddata_is_kind_of(
        obj: usize,
        data_type: *const std::ffi::c_void,
    ) -> std::os::raw::c_int;
    fn rb_check_typeddata(obj: usize, data_type: *const std::ffi::c_void) -> *mut std::ffi::c_void;
    /// Declares the extension Ractor-safe (ruby/internal/intern/load.h).
    fn rb_ext_ractor_safe(flag: bool);
}

fn typed_data_ptr<'a, T: TypedData>(value: Value) -> Option<&'a T> {
    let data_type = T::data_type() as *const magnus::DataType as *const std::ffi::c_void;
    let raw = value.as_raw();
    let obj = match raw {
        0 => return None,
        v => v,
    };
    if unsafe { rb_typeddata_is_kind_of(obj as usize, data_type) } == 0 {
        return None;
    }
    let ptr = unsafe { rb_check_typeddata(obj as usize, data_type) } as *mut T;
    unsafe { ptr.as_ref() }
}

fn fast_node<'a>(ruby: &Ruby, value: Value) -> Result<&'a NodeHandle, Error> {
    typed_data_ptr::<NodeHandle>(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "wrong argument type (expected Moxml::Native::Node)",
        )
    })
}

fn fast_document<'a>(ruby: &Ruby, value: Value) -> Result<&'a DocumentHandle, Error> {
    typed_data_ptr::<DocumentHandle>(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "wrong argument type (expected Moxml::Native::Document)",
        )
    })
}

fn fast_nodeset<'a>(ruby: &Ruby, value: Value) -> Result<&'a NodeSetHandle, Error> {
    typed_data_ptr::<NodeSetHandle>(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "wrong argument type (expected Moxml::Native::NodeSet)",
        )
    })
}

fn exception_class(ruby: &Ruby, path: &str) -> ExceptionClass {
    ruby.class_object()
        .funcall::<_, _, ExceptionClass>("const_get", (path,))
        .unwrap_or_else(|_| ruby.exception_runtime_error())
}

fn native_error(ruby: &Ruby, message: impl Into<String>) -> Error {
    Error::new(
        exception_class(ruby, "Moxml::Native::Error"),
        message.into(),
    )
}

fn moxml_error(ruby: &Ruby, error: MoxmlError) -> Error {
    Error::new(
        exception_class(ruby, "Moxml::Native::Error"),
        error.to_string(),
    )
}

fn parse_error(ruby: &Ruby, error: MoxmlError) -> Error {
    Error::new(
        exception_class(ruby, "Moxml::Native::ParseError"),
        error.to_string(),
    )
}

/// A Ruby-value copy of any name/value argument (String stays String,
/// Symbol and others answer `#to_s`).
fn value_to_string(value: Value) -> Result<String, Error> {
    String::try_convert(value).or_else(|_| value.funcall::<_, _, String>("to_s", ()))
}

/// A node reference carried by a `Node` handle or a `NodeSet` entry.
/// Arena nodes are identified by their `NodeId` in the shared document;
/// XPath attribute/namespace nodes are synthesized by the evaluator and
/// carry their owner element plus the captured name/value.
#[derive(Clone)]
enum NodeRef {
    Arena(NodeId),
    Attribute {
        owner: Option<NodeId>,
        name: String,
        value: String,
    },
    Namespace {
        owner: Option<NodeId>,
        prefix: Option<String>,
        uri: String,
    },
}

#[magnus::wrap(class = "Moxml::Native::Document", free_immediately)]
struct DocumentHandle {
    inner: SharedDoc,
}

#[magnus::wrap(class = "Moxml::Native::Node", free_immediately)]
struct NodeHandle {
    doc: SharedDoc,
    inner: NodeRef,
}

#[derive(Clone)]
enum NodeSetItems {
    /// Arena-only result (children, element children): no per-entry wrapper
    /// enum allocation, the child-id vector is reused as-is.
    Arena(Vec<NodeId>),
    /// Mixed result (XPath nodesets can carry synthesized attribute or
    /// namespace nodes).
    Refs(Vec<NodeRef>),
}

impl NodeSetItems {
    fn len(&self) -> usize {
        match self {
            NodeSetItems::Arena(ids) => ids.len(),
            NodeSetItems::Refs(refs) => refs.len(),
        }
    }

    fn get(&self, index: usize) -> NodeRef {
        match self {
            NodeSetItems::Arena(ids) => NodeRef::Arena(ids[index]),
            NodeSetItems::Refs(refs) => refs[index].clone(),
        }
    }
}

#[magnus::wrap(class = "Moxml::Native::NodeSet", free_immediately)]
struct NodeSetHandle {
    doc: SharedDoc,
    items: NodeSetItems,
}

impl DocumentHandle {
    fn from_document(doc: Document) -> Self {
        DocumentHandle {
            inner: Arc::new(Mutex::new(DocumentState::from_document(doc))),
        }
    }

    fn from_raw(raw: RawDocument) -> Self {
        DocumentHandle {
            inner: Arc::new(Mutex::new(DocumentState::from_raw(raw))),
        }
    }

    fn node(&self, inner: NodeRef) -> NodeHandle {
        NodeHandle {
            doc: Arc::clone(&self.inner),
            inner,
        }
    }
}

impl NodeHandle {
    fn arena_id(&self, ruby: &Ruby) -> Result<NodeId, Error> {
        match self.inner {
            NodeRef::Arena(id) => Ok(id),
            _ => Err(native_error(
                ruby,
                "operation requires a document node (not an XPath-synthesized attribute or namespace)",
            )),
        }
    }

    fn same_node(&self, ruby: &Ruby, id: NodeId) -> Result<NodeHandle, Error> {
        let _ = ruby;
        Ok(NodeHandle {
            doc: Arc::clone(&self.doc),
            inner: NodeRef::Arena(id),
        })
    }

    fn optional_node(&self, id: Option<NodeId>) -> Option<NodeHandle> {
        id.map(|id| NodeHandle {
            doc: Arc::clone(&self.doc),
            inner: NodeRef::Arena(id),
        })
    }

    fn child_ids(&self) -> MoxmlResult<Vec<NodeId>> {
        match self.inner {
            NodeRef::Arena(id) => {
                let doc = lock_model(&self.doc)?;
                match doc.node_kind(id)? {
                    NodeKind::Element => doc.child_ids(id),
                    _ => Ok(Vec::new()),
                }
            }
            _ => Ok(Vec::new()),
        }
    }
}

fn entry_to_node_ref(entry: XPathEntry) -> Option<NodeRef> {
    if let Some(id) = entry.node {
        return Some(NodeRef::Arena(id));
    }
    match entry.class {
        XPathNodeClass::Attribute => Some(NodeRef::Attribute {
            owner: entry.owner,
            name: entry.name.unwrap_or_default(),
            value: entry.value.unwrap_or_default(),
        }),
        XPathNodeClass::Other => Some(NodeRef::Namespace {
            owner: entry.owner,
            prefix: entry.name,
            uri: entry.value.unwrap_or_default(),
        }),
        _ => None,
    }
}

fn xpath_outcome_to_ruby(ruby: &Ruby, shared: &SharedDoc, outcome: XPathOutcome) -> Value {
    match outcome {
        XPathOutcome::Boolean(b) => ruby.into_value(b),
        XPathOutcome::Number(n) => ruby.into_value(n),
        XPathOutcome::String(s) => ruby.into_value(s),
        XPathOutcome::Nodes(entries) => {
            let refs: Vec<NodeRef> = entries.into_iter().filter_map(entry_to_node_ref).collect();
            let items = if refs.iter().all(|item| matches!(item, NodeRef::Arena(_))) {
                NodeSetItems::Arena(
                    refs.into_iter()
                        .filter_map(|item| match item {
                            NodeRef::Arena(id) => Some(id),
                            _ => None,
                        })
                        .collect(),
                )
            } else {
                NodeSetItems::Refs(refs)
            };
            ruby.obj_wrap(NodeSetHandle {
                doc: Arc::clone(shared),
                items,
            })
            .as_value()
        }
    }
}

fn parse_namespaces(value: Option<Value>) -> Result<HashMap<String, String>, Error> {
    let mut out = HashMap::new();
    let Some(value) = value else {
        return Ok(out);
    };
    if value.is_nil() {
        return Ok(out);
    }
    let hash = RHash::from_value(value).ok_or_else(|| {
        Error::new(
            Ruby::get_with(value).exception_type_error(),
            "namespaces must be a Hash of prefix => URI",
        )
    })?;
    hash.foreach(|key: Value, val: Value| -> Result<ForEach, Error> {
        out.insert(value_to_string(key)?, value_to_string(val)?);
        Ok(ForEach::Continue)
    })?;
    Ok(out)
}

fn parse_attrs(value: Option<Value>) -> Result<Vec<(String, String)>, Error> {
    let Some(value) = value else {
        return Ok(Vec::new());
    };
    if value.is_nil() {
        return Ok(Vec::new());
    }
    let ruby = Ruby::get_with(value);
    if let Some(hash) = RHash::from_value(value) {
        let mut out = Vec::with_capacity(hash.len());
        hash.foreach(|key: Value, val: Value| -> Result<ForEach, Error> {
            out.push((value_to_string(key)?, value_to_string(val)?));
            Ok(ForEach::Continue)
        })?;
        return Ok(out);
    }
    if let Some(array) = RArray::from_value(value) {
        let mut out = Vec::with_capacity(array.len());
        for item in array {
            let pair: RArray = RArray::try_convert(item).map_err(|_| {
                Error::new(
                    ruby.exception_type_error(),
                    "attributes must be a Hash or an Array of [name, value] pairs",
                )
            })?;
            let mut iter = pair.into_iter();
            let key = iter
                .next()
                .ok_or_else(|| Error::new(ruby.exception_arg_error(), "attribute pair is empty"))?;
            let val = iter.next().ok_or_else(|| {
                Error::new(ruby.exception_arg_error(), "attribute pair has one element")
            })?;
            out.push((value_to_string(key)?, value_to_string(val)?));
        }
        return Ok(out);
    }
    Err(Error::new(
        ruby.exception_type_error(),
        "attributes must be a Hash or an Array of [name, value] pairs",
    ))
}

/// Resolves a written name to an expanded QName in the scope of `scope`
/// (the parent element for child construction; the root for detached
/// names). Prefixed names resolve through in-scope declarations; an
/// unprefixed element name inherits the in-scope default namespace.
fn resolve_qname(doc: &Document, scope: Option<NodeId>, name: &str) -> MoxmlResult<QName> {
    if let Some((prefix, local)) = name.split_once(':') {
        if prefix.is_empty() || local.is_empty() {
            return Err(MoxmlError::InvalidName(name.into()));
        }
        let scope_id = scope.unwrap_or_else(|| doc.root());
        let uri = doc
            .in_scope_namespaces(scope_id)?
            .into_iter()
            .rev()
            .find(|decl| decl.prefix.as_deref() == Some(prefix))
            .map(|decl| decl.uri)
            .ok_or_else(|| MoxmlError::UnboundPrefix(prefix.into()))?;
        return Ok(QName::ns(Some(prefix), local, &uri));
    }
    let default_uri = scope
        .and_then(|id| doc.in_scope_namespaces(id).ok())
        .and_then(|decls| {
            decls
                .into_iter()
                .rev()
                .find(|decl| decl.prefix.is_none())
                .map(|decl| decl.uri)
        })
        .filter(|uri| !uri.is_empty());
    Ok(match default_uri {
        Some(uri) => QName::ns(None, name, &uri),
        None => QName::local(name),
    })
}

/// Declares `xmlns[:prefix]="uri"` on an element under the model's one
/// declaration rule: the same URI is a no-op, a different URI is a named
/// error.
fn declare_namespace(
    doc: &mut Document,
    id: NodeId,
    prefix: Option<&str>,
    uri: &str,
) -> MoxmlResult<()> {
    let existing = doc.namespace_declarations(id)?;
    if let Some(decl) = existing
        .into_iter()
        .find(|decl| decl.prefix.as_deref() == prefix)
    {
        return if decl.uri == uri {
            Ok(())
        } else {
            Err(MoxmlError::InvalidContent(format!(
                "namespace {} is already declared with a different URI",
                match prefix {
                    Some(p) => format!("xmlns:{p}"),
                    None => "xmlns".into(),
                }
            )))
        };
    }
    doc.declare_namespace(id, prefix, uri)
}

fn apply_attrs(doc: &mut Document, id: NodeId, attrs: Vec<(String, String)>) -> MoxmlResult<()> {
    for (key, value) in &attrs {
        if key == "xmlns" {
            declare_namespace(doc, id, None, value)?;
        } else if let Some(prefix) = key.strip_prefix("xmlns:") {
            declare_namespace(doc, id, Some(prefix), value)?;
        }
    }
    for (key, value) in &attrs {
        if key == "xmlns" || key.starts_with("xmlns:") {
            continue;
        }
        doc.set_attribute_str(id, key, value)?;
    }
    Ok(())
}

fn ruby_attr_pair(ruby: &Ruby, name: &str, value: &str) -> RArray {
    let pair = ruby.ary_new_capa(2);
    let _ = pair.push(name);
    let _ = pair.push(value);
    pair
}

// ---- module functions -------------------------------------------------

fn native_parse(ruby: &Ruby, xml: String) -> Result<DocumentHandle, Error> {
    parse_raw_document(&xml, false)
        .map(DocumentHandle::from_raw)
        .map_err(|error| parse_error(ruby, error))
}

fn native_parse_html(ruby: &Ruby, html: String) -> Result<DocumentHandle, Error> {
    Document::parse_html(html.as_bytes())
        .map(DocumentHandle::from_document)
        .map_err(|error| parse_error(ruby, error))
}

fn available() -> bool {
    true
}

// ---- Document ---------------------------------------------------------

fn document_new(ruby: &Ruby, args: &[Value]) -> Result<DocumentHandle, Error> {
    let args = scan_args::<(), (Option<String>,), (), (), (), ()>(args)?;
    let (name,): (Option<String>,) = args.optional;
    let name = name.unwrap_or_else(|| "root".to_string());
    Document::with_root(QName::local(&name))
        .map(DocumentHandle::from_document)
        .map_err(|error| moxml_error(ruby, error))
}

fn document_root(ruby: &Ruby, rb_self_value: Value) -> Result<NodeHandle, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;

    let result: MoxmlResult<NodeId> = lock_model(&rb_self.inner).map(|doc| doc.root());
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    let _ = ruby;
    Ok(rb_self.node(NodeRef::Arena(id)))
}

fn document_to_xml(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;

    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.inner)?;
        doc.to_xml()
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn document_to_html(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;

    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.inner)?;
        doc.to_html()
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn with_comments_kw(args: &[Value]) -> Result<bool, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let kw = get_kwargs::<_, (), (Option<bool>,), ()>(args.keywords, &[], &["with_comments"])?;
    let (with_comments,) = kw.optional;
    Ok(with_comments.unwrap_or(false))
}

fn document_canonicalize(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;

    let with_comments = with_comments_kw(args)?;
    let options = CanonicalizeOptions { with_comments };
    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.inner)?;
        doc.canonicalize_with(&options)
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn document_canonical_digest(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;

    let with_comments = with_comments_kw(args)?;
    let options = CanonicalizeOptions { with_comments };
    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.inner)?;
        doc.canonical_digest_with(&options)
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn document_xpath(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<Value, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;

    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (expression,): (String,) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let namespaces = parse_namespaces(namespaces)?;
    let result = {
        let mut doc = lock_doc(&rb_self.inner);
        doc.eval_xpath(&expression, &namespaces)
    };
    let value = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(xpath_outcome_to_ruby(ruby, &rb_self.inner, value))
}

fn document_at_xpath(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<Value, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;

    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (expression,): (String,) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let namespaces = parse_namespaces(namespaces)?;
    let result = {
        let mut doc = lock_doc(&rb_self.inner);
        doc.eval_xpath(&expression, &namespaces)
    };
    let value = result.map_err(|error| moxml_error(ruby, error))?;
    match value {
        XPathOutcome::Nodes(entries) => match entries.into_iter().find_map(entry_to_node_ref) {
            Some(inner) => Ok(ruby.obj_wrap(rb_self.node(inner)).as_value()),
            None => Ok(ruby.qnil().as_value()),
        },
        other => Ok(xpath_outcome_to_ruby(ruby, &rb_self.inner, other)),
    }
}

fn document_create_element(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;

    let result: MoxmlResult<NodeId> = (|| -> MoxmlResult<NodeId> {
        let mut doc = lock_model(&rb_self.inner)?;
        let qname = resolve_qname(&doc, None, &name)?;
        doc.create_element(qname)
    })();
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(rb_self.node(NodeRef::Arena(id)))
}

fn document_set_root(
    ruby: &Ruby,
    rb_self_value: Value,
    node_value: Value,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let node = fast_node(ruby, node_value)?;

    if !Arc::ptr_eq(&rb_self.inner, &node.doc) {
        return Err(native_error(ruby, "node belongs to a different document"));
    }
    let id = node.arena_id(ruby)?;
    let result: MoxmlResult<()> = (|| -> MoxmlResult<()> {
        let mut doc = lock_model(&rb_self.inner)?;
        let result = doc.set_root(id);
        if result.is_ok() {
            doc.invalidate_xpath();
        }
        result
    })();
    result.map_err(|error| moxml_error(ruby, error))?;
    Ok(rb_self.node(NodeRef::Arena(id)))
}

// ---- Node reads -------------------------------------------------------

fn node_name(ruby: &Ruby, rb_self_value: Value) -> Result<RString, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let doc = lock_model(&rb_self.doc).map_err(|error| moxml_error(ruby, error))?;
    match &rb_self.inner {
        NodeRef::Arena(id) => match doc.name(*id) {
            // The lock covers only the lookup and the Ruby String allocation
            // (no callback into Ruby code); it is released before returning.
            Ok(qname) => Ok(ruby.str_new(&qname.local)),
            Err(_) => match doc.node_name(*id) {
                Ok(name) => Ok(ruby.str_new(&name)),
                Err(error) => {
                    drop(doc);
                    Err(moxml_error(ruby, error))
                }
            },
        },
        NodeRef::Attribute { name, .. } => Ok(ruby.str_new(&local_of(name))),
        NodeRef::Namespace { prefix, .. } => {
            Ok(ruby.str_new(&prefix.clone().unwrap_or_else(|| "xmlns".into())))
        }
    }
}

fn local_of(name: &str) -> String {
    match name.split_once(':') {
        Some((_, local)) => local.to_string(),
        None => name.to_string(),
    }
}

fn prefix_of(name: &str) -> Option<String> {
    name.split_once(':').map(|(prefix, _)| prefix.to_string())
}

fn node_qualified_name(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id)? {
                NodeKind::Element => Ok(doc.name(*id)?.qualified()),
                _ => doc.node_name(*id),
            },
            NodeRef::Attribute { name, .. } => Ok(name.clone()),
            NodeRef::Namespace { prefix, .. } => {
                Ok(prefix.clone().unwrap_or_else(|| "xmlns".into()))
            }
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_local_name(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.local_name(*id),
            NodeRef::Attribute { name, .. } => Ok(local_of(name)),
            NodeRef::Namespace { prefix, .. } => {
                Ok(prefix.clone().unwrap_or_else(|| "xmlns".into()))
            }
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_prefix(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<String>> = (|| -> MoxmlResult<Option<String>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.prefix(*id),
            NodeRef::Attribute { name, .. } => Ok(prefix_of(name)),
            NodeRef::Namespace { prefix, .. } => Ok(prefix.clone()),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_namespace_uri(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<String>> = (|| -> MoxmlResult<Option<String>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.namespace_uri(*id),
            _ => Ok(None),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_text(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => {
                // Fast path for the common leaf element: one text/CDATA
                // child, no descendants to concatenate. `first_child` errors
                // on non-element nodes, which then answer their own content.
                match doc.first_child(*id) {
                    Ok(None) => Ok(String::new()),
                    Ok(Some(first)) => {
                        let kind = doc.node_kind(first)?;
                        if doc.next_sibling(first)?.is_none()
                            && matches!(kind, NodeKind::Text | NodeKind::CData)
                        {
                            doc.content(first)
                        } else {
                            doc.content(*id)
                        }
                    }
                    Err(_) => doc.content(*id),
                }
            }
            NodeRef::Attribute { value, .. } => Ok(value.clone()),
            NodeRef::Namespace { uri, .. } => Ok(uri.clone()),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_node_type(ruby: &Ruby, rb_self_value: Value) -> Result<Symbol, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<&'static str> = (|| -> MoxmlResult<&'static str> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => Ok(doc.node_kind(*id)?.name()),
            NodeRef::Attribute { .. } => Ok("attribute"),
            NodeRef::Namespace { .. } => Ok("namespace"),
        }
    })();
    let name = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(ruby.to_symbol(name))
}

fn node_element_p(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<bool> = (|| -> MoxmlResult<bool> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => Ok(doc.node_kind(*id)? == NodeKind::Element),
            _ => Ok(false),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_children(ruby: &Ruby, rb_self_value: Value) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result = rb_self.child_ids();
    let ids = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(NodeSetHandle {
        doc: Arc::clone(&rb_self.doc),
        items: NodeSetItems::Arena(ids),
    })
}

fn node_element_children(ruby: &Ruby, rb_self_value: Value) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Vec<NodeId>> = (|| -> MoxmlResult<Vec<NodeId>> {
        match rb_self.inner {
            NodeRef::Arena(id) => {
                let doc = lock_model(&rb_self.doc)?;
                match doc.node_kind(id)? {
                    NodeKind::Element => Ok(doc
                        .child_ids(id)?
                        .into_iter()
                        .filter(|child| doc.node_kind(*child).ok() == Some(NodeKind::Element))
                        .collect()),
                    _ => Ok(Vec::new()),
                }
            }
            _ => Ok(Vec::new()),
        }
    })();
    let ids = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(NodeSetHandle {
        doc: Arc::clone(&rb_self.doc),
        items: NodeSetItems::Arena(ids),
    })
}

fn node_each_child(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    if !ruby.block_given() {
        return Ok(rb_self_value.enumeratorize("each_child", ()).as_value());
    }
    let ids = rb_self
        .child_ids()
        .map_err(|error| moxml_error(ruby, error))?;
    if ids.is_empty() {
        return Ok(rb_self_value);
    }
    let doc = Arc::clone(&rb_self.doc);
    for id in ids {
        let node = NodeHandle {
            doc: Arc::clone(&doc),
            inner: NodeRef::Arena(id),
        };
        let _: Value = ruby.yield_value(node)?;
    }
    Ok(rb_self_value)
}

fn node_attribute_pairs(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Vec<(String, String)>> = (|| -> MoxmlResult<Vec<(String, String)>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id)? {
                NodeKind::Element => doc.attribute_pairs(*id),
                _ => Ok(Vec::new()),
            },
            _ => Ok(Vec::new()),
        }
    })();
    let pairs = result.map_err(|error| moxml_error(ruby, error))?;
    let array = ruby.ary_new_capa(pairs.len());
    for (name, value) in pairs {
        array.push(ruby_attr_pair(ruby, &name, &value))?;
    }
    Ok(array)
}

fn node_attributes(ruby: &Ruby, rb_self_value: Value) -> Result<RHash, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Vec<(String, String)>> = (|| -> MoxmlResult<Vec<(String, String)>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id)? {
                NodeKind::Element => doc.attribute_pairs(*id),
                _ => Ok(Vec::new()),
            },
            _ => Ok(Vec::new()),
        }
    })();
    let pairs = result.map_err(|error| moxml_error(ruby, error))?;
    let hash = ruby.hash_new_capa(pairs.len());
    for (name, value) in pairs {
        hash.aset(name, value)?;
    }
    Ok(hash)
}

fn node_attribute_names(ruby: &Ruby, rb_self_value: Value) -> Result<Vec<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Vec<String>> = (|| -> MoxmlResult<Vec<String>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id)? {
                NodeKind::Element => Ok(doc
                    .attributes(*id)?
                    .iter()
                    .map(|a| a.name.qualified())
                    .collect()),
                _ => Ok(Vec::new()),
            },
            _ => Ok(Vec::new()),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_attribute_values(ruby: &Ruby, rb_self_value: Value) -> Result<Vec<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Vec<String>> = (|| -> MoxmlResult<Vec<String>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id)? {
                NodeKind::Element => Ok(doc
                    .attributes(*id)?
                    .iter()
                    .map(|a| a.value.clone())
                    .collect()),
                _ => Ok(Vec::new()),
            },
            _ => Ok(Vec::new()),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_attribute(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<String>> = (|| -> MoxmlResult<Option<String>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id)? {
                NodeKind::Element => Ok(doc.attribute(*id, &name)?.map(|attr| attr.value)),
                _ => Ok(None),
            },
            _ => Ok(None),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_namespace_declarations(
    ruby: &Ruby,
    rb_self_value: Value,
) -> Result<Vec<(Option<String>, String)>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Vec<(Option<String>, String)>> =
        (|| -> MoxmlResult<Vec<(Option<String>, String)>> {
            let doc = lock_model(&rb_self.doc)?;
            match &rb_self.inner {
                NodeRef::Arena(id) => match doc.node_kind(*id)? {
                    NodeKind::Element => Ok(doc
                        .namespace_declarations(*id)?
                        .into_iter()
                        .map(|decl| (decl.prefix, decl.uri))
                        .collect()),
                    _ => Ok(Vec::new()),
                },
                _ => Ok(Vec::new()),
            }
        })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_parent(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<NodeId>> = (|| -> MoxmlResult<Option<NodeId>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.parent(*id),
            NodeRef::Attribute { owner, .. } | NodeRef::Namespace { owner, .. } => Ok(*owner),
        }
    })();
    let parent = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(rb_self.optional_node(parent))
}

fn node_next_sibling(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<NodeId>> = (|| -> MoxmlResult<Option<NodeId>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.next_sibling(*id),
            _ => Ok(None),
        }
    })();
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(rb_self.optional_node(id))
}

fn node_previous_sibling(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<NodeId>> = (|| -> MoxmlResult<Option<NodeId>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.previous_sibling(*id),
            _ => Ok(None),
        }
    })();
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(rb_self.optional_node(id))
}

fn node_next_element(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<NodeId>> = (|| -> MoxmlResult<Option<NodeId>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.next_element(*id),
            _ => Ok(None),
        }
    })();
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(rb_self.optional_node(id))
}

fn node_previous_element(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<NodeId>> = (|| -> MoxmlResult<Option<NodeId>> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.previous_element(*id),
            _ => Ok(None),
        }
    })();
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(rb_self.optional_node(id))
}

fn node_first_child(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<NodeId>> = (|| -> MoxmlResult<Option<NodeId>> {
        match rb_self.inner {
            NodeRef::Arena(id) => {
                let doc = lock_model(&rb_self.doc)?;
                doc.first_child(id)
            }
            _ => Ok(None),
        }
    })();
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(rb_self.optional_node(id))
}

fn node_last_child(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<Option<NodeId>> = (|| -> MoxmlResult<Option<NodeId>> {
        match rb_self.inner {
            NodeRef::Arena(id) => {
                let doc = lock_model(&rb_self.doc)?;
                doc.last_child(id)
            }
            _ => Ok(None),
        }
    })();
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    Ok(rb_self.optional_node(id))
}

fn node_to_xml(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.outer_xml(*id),
            NodeRef::Attribute { name, value, .. } => Ok(format!(
                "{}=\"{}\"",
                name,
                moxml::c14n::escape_attribute(value)
            )),
            NodeRef::Namespace { prefix, uri, .. } => Ok(match prefix {
                Some(prefix) => {
                    format!("xmlns:{prefix}=\"{}\"", moxml::c14n::escape_attribute(uri))
                }
                None => format!("xmlns=\"{}\"", moxml::c14n::escape_attribute(uri)),
            }),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_inner_xml(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id)? {
                NodeKind::Element => doc.inner_xml(*id),
                _ => Ok(String::new()),
            },
            _ => Ok(String::new()),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_path(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        let doc = lock_model(&rb_self.doc)?;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.node_path(*id),
            _ => Ok(String::new()),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_document(ruby: &Ruby, rb_self_value: Value) -> Result<DocumentHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    Ok(DocumentHandle {
        inner: Arc::clone(&rb_self.doc),
    })
}

// ---- Node mutations ---------------------------------------------------

fn node_add_element(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let args = scan_args::<(String,), (Option<Value>, Option<String>), (), (), (), ()>(args)?;
    let (name,): (String,) = args.required;
    let (attrs, text): (Option<Value>, Option<String>) = args.optional;
    let attrs = parse_attrs(attrs)?;
    let parent_id = rb_self.arena_id(ruby)?;
    let result: MoxmlResult<NodeId> = (|| -> MoxmlResult<NodeId> {
        let mut doc = lock_model(&rb_self.doc)?;
        let qname = resolve_qname(&doc, Some(parent_id), &name)?;
        let id = doc.append_element(parent_id, qname)?;
        apply_attrs(&mut doc, id, attrs)?;
        if let Some(text) = text {
            doc.append_text(id, &text)?;
        }
        doc.invalidate_xpath();
        Ok(id)
    })();
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    rb_self.same_node(ruby, id)
}

fn node_add_text(ruby: &Ruby, rb_self_value: Value, text: String) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let parent_id = rb_self.arena_id(ruby)?;
    let result: MoxmlResult<NodeId> = (|| -> MoxmlResult<NodeId> {
        let mut doc = lock_model(&rb_self.doc)?;
        let id = doc.append_text(parent_id, &text)?;
        doc.invalidate_xpath();
        Ok(id)
    })();
    let id = result.map_err(|error| moxml_error(ruby, error))?;
    rb_self.same_node(ruby, id)
}

fn node_add_child(
    ruby: &Ruby,
    rb_self_value: Value,
    child_value: Value,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let child = fast_node(ruby, child_value)?;

    if !Arc::ptr_eq(&rb_self.doc, &child.doc) {
        return Err(native_error(ruby, "node belongs to a different document"));
    }
    let parent_id = rb_self.arena_id(ruby)?;
    let child_id = child.arena_id(ruby)?;
    let result: MoxmlResult<()> = (|| -> MoxmlResult<()> {
        let mut doc = lock_model(&rb_self.doc)?;
        doc.append_child(parent_id, child_id)?;
        doc.invalidate_xpath();
        Ok(())
    })();
    result.map_err(|error| moxml_error(ruby, error))?;
    rb_self.same_node(ruby, child_id)
}

fn node_set_attribute(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
    value: String,
) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let id = rb_self.arena_id(ruby)?;
    let result: MoxmlResult<()> = (|| -> MoxmlResult<()> {
        let mut doc = lock_model(&rb_self.doc)?;
        if name == "xmlns" {
            declare_namespace(&mut doc, id, None, &value)?;
        } else if let Some(prefix) = name.strip_prefix("xmlns:") {
            declare_namespace(&mut doc, id, Some(prefix), &value)?;
        } else {
            doc.set_attribute_str(id, &name, &value)?;
        }
        doc.invalidate_xpath();
        Ok(())
    })();
    result.map_err(|error| moxml_error(ruby, error))?;
    Ok(value)
}

fn node_remove_attribute(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let id = rb_self.arena_id(ruby)?;
    let result: MoxmlResult<Option<String>> = (|| -> MoxmlResult<Option<String>> {
        let mut doc = lock_model(&rb_self.doc)?;
        let result = if name == "xmlns" {
            doc.remove_namespace(id, None)?;
            Ok(None)
        } else if let Some(prefix) = name.strip_prefix("xmlns:") {
            doc.remove_namespace(id, Some(prefix))?;
            Ok(None)
        } else {
            Ok(doc.remove_attribute(id, &name)?.map(|attr| attr.value))
        };
        doc.invalidate_xpath();
        result
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_remove(ruby: &Ruby, rb_self_value: Value) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;

    let id = rb_self.arena_id(ruby)?;
    let result: MoxmlResult<()> = (|| -> MoxmlResult<()> {
        let mut doc = lock_model(&rb_self.doc)?;
        doc.remove_node(id)?;
        doc.invalidate_xpath();
        Ok(())
    })();
    result.map_err(|error| moxml_error(ruby, error))?;
    rb_self.same_node(ruby, id)
}

// ---- NodeSet ----------------------------------------------------------

fn nodeset_size(ruby: &Ruby, rb_self_value: Value) -> Result<usize, Error> {
    let rb_self = fast_nodeset(ruby, rb_self_value)?;
    Ok(rb_self.items.len())
}

fn nodeset_empty(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    let rb_self = fast_nodeset(ruby, rb_self_value)?;
    Ok(rb_self.items.len() == 0)
}

fn nodeset_index(
    ruby: &Ruby,
    rb_self_value: Value,
    index: isize,
) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_nodeset(ruby, rb_self_value)?;

    let len = rb_self.items.len() as isize;
    let index = if index < 0 { len + index } else { index };
    if index < 0 || index >= len {
        return Ok(None);
    }
    Ok(Some(NodeHandle {
        doc: Arc::clone(&rb_self.doc),
        inner: rb_self.items.get(index as usize),
    }))
}

fn nodeset_first(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_nodeset(ruby, rb_self_value)?;

    if rb_self.items.len() == 0 {
        return Ok(None);
    }
    Ok(Some(NodeHandle {
        doc: Arc::clone(&rb_self.doc),
        inner: rb_self.items.get(0),
    }))
}

fn nodeset_last(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_nodeset(ruby, rb_self_value)?;

    let len = rb_self.items.len();
    if len == 0 {
        return Ok(None);
    }
    Ok(Some(NodeHandle {
        doc: Arc::clone(&rb_self.doc),
        inner: rb_self.items.get(len - 1),
    }))
}

fn nodeset_each(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_nodeset(ruby, rb_self_value)?;
    if !ruby.block_given() {
        return Ok(rb_self_value.enumeratorize("each", ()).as_value());
    }
    let len = rb_self.items.len();
    if len == 0 {
        return Ok(rb_self_value);
    }
    let items = rb_self.items.clone();
    let doc = Arc::clone(&rb_self.doc);
    for index in 0..items.len() {
        let node = NodeHandle {
            doc: Arc::clone(&doc),
            inner: items.get(index),
        };
        let _: Value = ruby.yield_value(node)?;
    }
    Ok(rb_self_value)
}

fn nodeset_to_a(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let rb_self = fast_nodeset(ruby, rb_self_value)?;

    let array = ruby.ary_new_capa(rb_self.items.len());
    for index in 0..rb_self.items.len() {
        array.push(ruby.obj_wrap(NodeHandle {
            doc: Arc::clone(&rb_self.doc),
            inner: rb_self.items.get(index),
        }))?;
    }
    Ok(array)
}

// ---- init -------------------------------------------------------------

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    // The extension holds no global mutable state: all state lives in
    // mutex-guarded per-document typed data, so independent documents may
    // be parsed and used from non-main Ractors.
    unsafe { rb_ext_ractor_safe(true) };

    let moxml = ruby.define_module("Moxml")?;
    let native = moxml.define_module("Native")?;

    let error = native.define_error("Error", ruby.exception_standard_error())?;
    native.define_error("ParseError", error)?;

    let document = native.define_class("Document", ruby.class_object())?;
    let node = native.define_class("Node", ruby.class_object())?;
    let node_set = native.define_class("NodeSet", ruby.class_object())?;

    native.define_module_function("parse", function!(native_parse, 1))?;
    native.define_module_function("parse_html", function!(native_parse_html, 1))?;
    native.define_module_function("available?", function!(available, 0))?;

    document.define_singleton_method("new", function!(document_new, -1))?;
    document.define_method("root", method!(document_root, 0))?;
    document.define_method("document_element", method!(document_root, 0))?;
    document.define_method("to_xml", method!(document_to_xml, 0))?;
    document.define_method("to_html", method!(document_to_html, 0))?;
    document.define_method("canonicalize", method!(document_canonicalize, -1))?;
    document.define_method("canonical_digest", method!(document_canonical_digest, -1))?;
    document.define_method("xpath", method!(document_xpath, -1))?;
    document.define_method("at_xpath", method!(document_at_xpath, -1))?;
    document.define_method("create_element", method!(document_create_element, 1))?;
    document.define_method("set_root", method!(document_set_root, 1))?;

    node.define_method("name", method!(node_name, 0))?;
    node.define_method("qualified_name", method!(node_qualified_name, 0))?;
    node.define_method("local_name", method!(node_local_name, 0))?;
    node.define_method("prefix", method!(node_prefix, 0))?;
    node.define_method("namespace_uri", method!(node_namespace_uri, 0))?;
    node.define_method("text", method!(node_text, 0))?;
    node.define_method("content", method!(node_text, 0))?;
    node.define_method("inner_text", method!(node_text, 0))?;
    node.define_method("node_type", method!(node_node_type, 0))?;
    node.define_method("element?", method!(node_element_p, 0))?;
    node.define_method("children", method!(node_children, 0))?;
    node.define_method("element_children", method!(node_element_children, 0))?;
    node.define_method("elements", method!(node_element_children, 0))?;
    node.define_method("each_child", method!(node_each_child, 0))?;
    node.define_method("attributes", method!(node_attributes, 0))?;
    node.define_method("attribute_pairs", method!(node_attribute_pairs, 0))?;
    node.define_method("attribute_names", method!(node_attribute_names, 0))?;
    node.define_method("attribute_values", method!(node_attribute_values, 0))?;
    node.define_method("attribute", method!(node_attribute, 1))?;
    node.define_method(
        "namespace_declarations",
        method!(node_namespace_declarations, 0),
    )?;
    node.define_method("parent", method!(node_parent, 0))?;
    node.define_method("next_sibling", method!(node_next_sibling, 0))?;
    node.define_method("previous_sibling", method!(node_previous_sibling, 0))?;
    node.define_method("next_element", method!(node_next_element, 0))?;
    node.define_method("previous_element", method!(node_previous_element, 0))?;
    node.define_method("first_child", method!(node_first_child, 0))?;
    node.define_method("last_child", method!(node_last_child, 0))?;
    node.define_method("to_xml", method!(node_to_xml, 0))?;
    node.define_method("inner_xml", method!(node_inner_xml, 0))?;
    node.define_method("node_path", method!(node_path, 0))?;
    node.define_method("document", method!(node_document, 0))?;
    node.define_method("add_element", method!(node_add_element, -1))?;
    node.define_method("add_text", method!(node_add_text, 1))?;
    node.define_method("add_child", method!(node_add_child, 1))?;
    node.define_method("set_attribute", method!(node_set_attribute, 2))?;
    node.define_method("remove_attribute", method!(node_remove_attribute, 1))?;
    node.define_method("remove", method!(node_remove, 0))?;

    node_set.define_method("size", method!(nodeset_size, 0))?;
    node_set.define_method("length", method!(nodeset_size, 0))?;
    node_set.define_method("empty?", method!(nodeset_empty, 0))?;
    node_set.define_method("[]", method!(nodeset_index, 1))?;
    node_set.define_method("first", method!(nodeset_first, 0))?;
    node_set.define_method("last", method!(nodeset_last, 0))?;
    node_set.define_method("each", method!(nodeset_each, 0))?;
    node_set.define_method("to_a", method!(nodeset_to_a, 0))?;
    node_set.include_module(ruby.module_enumerable())?;

    Ok(())
}
