//! magnus 0.9.5 native Rust engine behind the Moxml Ruby API.
//!
//! The processing model is `moxml` (moxml-rs 0.1.31): parse, serialize,
//! canonicalize, canonical digest, XPath 1.0, CSS, HTML, source spans,
//! schemas, XSLT, signatures, formats and introspection. Ruby never sees
//! a contract wrapper: `Document`, `Node` and `NodeSet` are thin
//! typed-data handles over a shared `Arc<Mutex<DocumentState>>` plus a
//! copyable node reference (arena `NodeId`, or an XPath-synthesized
//! attribute/namespace node, or a document-level declaration/doctype).

mod catalog;
mod convert;
mod encryption;
mod features;
mod formats;
mod reader;
mod schema;
mod sig;
mod typed_xslt;
mod writer;
mod xpath2;
mod xades;
mod xslt;

use std::collections::HashMap;
use std::sync::Arc;

use parking_lot::{Mutex, MutexGuard};

use magnus::scan_args::scan_args;
use magnus::{
    function, method, prelude::*, r_hash::ForEach, rb_sys::AsRawValue, Error, RArray, RHash,
    RString, Ruby, Symbol, TryConvert, TypedData, Value,
};
use moxml::document::{
    Document, Error as MoxmlError, NodeId, NodeKind, QName, Result as MoxmlResult, SourceSpan,
};
use moxml::extension::{ExtensionFunction, ExtensionFunctions};
use moxml::xpath::{XPathNodeKind, XPathVariable, XPathValue};

pub(crate) use convert::{
    class_error, native_error, parse_error, source_span_hash,
};

// ---- shared document state ---------------------------------------------

/// The per-document state guarded by one mutex. No evaluator cache is
/// kept: moxml-rs's XPathEvaluator owns a raw engine pointer without a
/// Send impl, and moxml-rs's own `Document::xpath` rebuilds the engine
/// snapshot per evaluation.
pub(crate) struct DocumentState {
    pub(crate) doc: Document,
    /// True for a document created without a root element (the facade
    /// `create_document` face): the placeholder root is invisible until
    /// the first element is attached.
    pub(crate) empty: bool,
    /// The original input bytes, retained for source line/column lookup
    /// (spans index the bytes passed to the parser).
    pub(crate) source: Option<Arc<Vec<u8>>>,
}

pub(crate) type SharedDoc = Arc<Mutex<DocumentState>>;

/// Wraps a handle that owns engine state without a `Send` impl. Ruby
/// typed data objects live on one Ractor/thread; the wrapper records
/// that invariant for magnus's `DataTypeFunctions: Send` bound.
pub(crate) struct SendBox<T>(pub(crate) T);
unsafe impl<T> Send for SendBox<T> {}

pub(crate) fn moxml_error(ruby: &Ruby, error: MoxmlError) -> Error {
    convert::moxml_error(ruby, error)
}

pub(crate) fn lock_doc(shared: &SharedDoc) -> MutexGuard<'_, DocumentState> {
    shared.lock()
}

// ---- fast typed-data access ---------------------------------------------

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

pub(crate) fn fast_node<'a>(ruby: &Ruby, value: Value) -> Result<&'a NodeHandle, Error> {
    typed_data_ptr::<NodeHandle>(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "wrong argument type (expected Moxml::Native::Node)",
        )
    })
}

pub(crate) fn fast_document<'a>(ruby: &Ruby, value: Value) -> Result<&'a DocumentHandle, Error> {
    typed_data_ptr::<DocumentHandle>(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "wrong argument type (expected Moxml::Native::Document)",
        )
    })
}

pub(crate) fn fast_nodeset<'a>(ruby: &Ruby, value: Value) -> Result<&'a NodeSetHandle, Error> {
    typed_data_ptr::<NodeSetHandle>(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "wrong argument type (expected Moxml::Native::NodeSet)",
        )
    })
}

// ---- node references ----------------------------------------------------

/// A node reference carried by a `Node` handle or a `NodeSet` entry.
/// Arena nodes are identified by their `NodeId` in the shared document;
/// XPath attribute/namespace nodes and attribute listings carry their
/// owner element plus the captured name/value; declarations and
/// doctypes are document-level state handles with mutable payloads.
#[derive(Clone)]
pub(crate) enum NodeRef {
    Arena(NodeId),
    Attribute {
        owner: Option<NodeId>,
        name: String,
        value: Option<String>,
        namespace: Option<String>,
    },
    Namespace {
        owner: Option<NodeId>,
        prefix: Option<String>,
        uri: String,
    },
    Doctype(Arc<Mutex<moxml::document::Doctype>>),
    Declaration(Arc<Mutex<moxml::document::Declaration>>),
}

/// NodeRef equality is logical identity: arena ids compare directly,
/// synthesized attribute/namespace nodes compare by owner and name,
/// and document-level part handles compare by value.
impl PartialEq for NodeRef {
    fn eq(&self, other: &Self) -> bool {
        match (self, other) {
            (NodeRef::Arena(a), NodeRef::Arena(b)) => a == b,
            (
                NodeRef::Attribute { owner: ao, name: an, .. },
                NodeRef::Attribute { owner: bo, name: bn, .. },
            ) => ao == bo && an == bn,
            (
                NodeRef::Namespace { owner: ao, prefix: ap, uri: au },
                NodeRef::Namespace { owner: bo, prefix: bp, uri: bu },
            ) => ao == bo && ap == bp && au == bu,
            (NodeRef::Doctype(a), NodeRef::Doctype(b)) => {
                if Arc::ptr_eq(a, b) {
                    return true;
                }
                let a = a.lock();
                let b = b.lock();
                a.raw == b.raw && a.name == b.name
            }
            (NodeRef::Declaration(a), NodeRef::Declaration(b)) => {
                if Arc::ptr_eq(a, b) {
                    return true;
                }
                let a = a.lock();
                let b = b.lock();
                a.version == b.version
                    && a.encoding == b.encoding
                    && a.standalone == b.standalone
            }
            _ => false,
        }
    }
}

impl Eq for NodeRef {}

pub(crate) fn local_of(name: &str) -> String {
    match name.split_once(':') {
        Some((_, local)) => local.to_string(),
        None => name.to_string(),
    }
}

pub(crate) fn prefix_of(name: &str) -> Option<String> {
    name.split_once(':').map(|(prefix, _)| prefix.to_string())
}

// ---- handles ------------------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::Document", free_immediately)]
pub(crate) struct DocumentHandle {
    pub(crate) inner: SharedDoc,
}

#[magnus::wrap(class = "Moxml::Native::Node", free_immediately)]
pub(crate) struct NodeHandle {
    pub(crate) doc: SharedDoc,
    pub(crate) inner: NodeRef,
}

#[derive(Clone)]
pub(crate) enum NodeSetItems {
    /// Arena-only result (children, element children): no per-entry wrapper
    /// enum allocation, the child-id vector is reused as-is.
    Arena(Vec<NodeId>),
    /// Mixed result (XPath nodesets can carry synthesized attribute or
    /// namespace nodes).
    Refs(Vec<NodeRef>),
}

impl NodeSetItems {
    pub(crate) fn len(&self) -> usize {
        match self {
            NodeSetItems::Arena(ids) => ids.len(),
            NodeSetItems::Refs(refs) => refs.len(),
        }
    }

    pub(crate) fn get(&self, index: usize) -> NodeRef {
        match self {
            NodeSetItems::Arena(ids) => NodeRef::Arena(ids[index]),
            NodeSetItems::Refs(refs) => refs[index].clone(),
        }
    }
}

#[magnus::wrap(class = "Moxml::Native::NodeSet", free_immediately)]
pub(crate) struct NodeSetHandle {
    pub(crate) doc: SharedDoc,
    pub(crate) items: NodeSetItems,
}

impl DocumentHandle {
    pub(crate) fn from_document(doc: Document, source: Option<Vec<u8>>) -> Self {
        DocumentHandle {
            inner: Arc::new(Mutex::new(DocumentState {
                doc,
                empty: false,
                source: source.map(Arc::new),
            })),
        }
    }

    pub(crate) fn from_empty() -> Result<Self, MoxmlError> {
        let doc = Document::with_root(QName::local("_moxml_empty_"))?;
        Ok(DocumentHandle {
            inner: Arc::new(Mutex::new(DocumentState {
                doc,
                empty: true,
                source: None,
            })),
        })
    }

    pub(crate) fn from_shared(inner: SharedDoc) -> Self {
        DocumentHandle { inner }
    }

    pub(crate) fn node(&self, inner: NodeRef) -> NodeHandle {
        NodeHandle {
            doc: Arc::clone(&self.inner),
            inner,
        }
    }
}

impl NodeHandle {
    pub(crate) fn arena_id(&self, ruby: &Ruby) -> Result<NodeId, Error> {
        match self.inner {
            NodeRef::Arena(id) => Ok(id),
            _ => Err(native_error(
                ruby,
                "operation requires a document node (not an XPath-synthesized attribute, namespace, doctype or declaration)",
            )),
        }
    }

    pub(crate) fn same_node(&self, id: NodeId) -> NodeHandle {
        NodeHandle {
            doc: Arc::clone(&self.doc),
            inner: NodeRef::Arena(id),
        }
    }

    pub(crate) fn optional_node(&self, id: Option<NodeId>) -> Option<NodeHandle> {
        id.map(|id| self.same_node(id))
    }

    pub(crate) fn node_set(&self, ids: Vec<NodeId>) -> NodeSetHandle {
        NodeSetHandle {
            doc: Arc::clone(&self.doc),
            items: NodeSetItems::Arena(ids),
        }
    }
}

pub(crate) fn arena_handle(doc: &SharedDoc, id: NodeId) -> NodeHandle {
    NodeHandle {
        doc: Arc::clone(doc),
        inner: NodeRef::Arena(id),
    }
}

// ---- attribute metadata helpers ----------------------------------------

/// Finds the stored attribute matching an attribute reference and
/// returns its resolved metadata: (qualified name, local, prefix,
/// namespace URI, current value).
pub(crate) fn attribute_meta(
    doc: &Document,
    owner: Option<NodeId>,
    name: &str,
) -> Option<(String, String, Option<String>, Option<String>, String)> {
    let owner = owner?;
    let attrs = doc.attributes(owner).ok()?;
    let found = attrs.iter().find(|a| {
        a.name.qualified() == name
            || (!name.contains(':') && a.name.local == name)
    })?;
    Some((
        found.name.qualified(),
        found.name.local.clone(),
        found.name.prefix.clone(),
        found.name.namespace.as_deref().map(str::to_string),
        found.value.clone(),
    ))
}

fn attribute_current_value(
    doc: &Document,
    owner: Option<NodeId>,
    name: &str,
    captured: &Option<String>,
) -> String {
    if let Some((_, _, _, _, value)) = attribute_meta(doc, owner, name) {
        return value;
    }
    captured.clone().unwrap_or_default()
}

// ---- parse / options -----------------------------------------------------

/// Parses XML under the moxml-rs ParseConfig built from Ruby keyword
/// options. The default is the safe profile (strict, DOCTYPE forbidden,
/// 256-level depth cap), matching `Moxml::Native.parse`.
pub(crate) fn parse_with_opts(
    ruby: &Ruby,
    xml: &str,
    opts: &convert::Opts,
) -> Result<DocumentHandle, Error> {
    use moxml::document::{EntityMode, ParseConfig};

    let mut config = ParseConfig::default();

    // `strict: false` or `recover: true` selects recover mode.
    let strict = opts.bool("strict", true)?;
    let recover = opts.bool("recover", false)?;
    config.strict = strict && !recover;

    config.allow_doctype = opts.bool("allow_doctype", false)?;
    if let Some(depth) = opts.opt_usize("max_depth")? {
        config.max_depth = depth;
    }
    if let Some(cap) = opts.opt_usize("max_entity_expansion")? {
        config.max_entity_expansion = cap;
    }
    config.huge = opts.bool("huge", false)?;
    if let Some(base_uri) = opts.opt_string("base_uri")? {
        config.base_uri = Some(base_uri);
    }
    config.allow_external_references = opts.bool("allow_external_references", false)?;

    if let Some(mode) = opts.opt_string("entity_mode")? {
        config.entity_mode = match mode.as_str() {
            "expand" => EntityMode::Expand,
            "keep" => EntityMode::Keep,
            "disabled" => EntityMode::Disabled,
            other => {
                return Err(Error::new(
                    ruby.exception_arg_error(),
                    format!("entity_mode must be :expand, :keep or :disabled (got {other:?})"),
                ))
            }
        };
    }
    if opts.has("entities") {
        if let Some(value) = opts.get("entities") {
            config.entities = convert::hash_to_strings(value)?;
        }
    }
    if let Some(value) = opts.get("catalog") {
        if let Some(resolver) = crate::catalog::resolver_from_value(ruby, value)? {
            config.catalog = Some(resolver);
        }
    }
    if let Some(value) = opts.opt_bool("resolve_external")? {
        config.resolve_external = Some(value);
    }
    if let Some(true) = opts.opt_bool("untrusted_profile")? {
        config.untrusted_profile = true;
    }
    let xinclude_requested = opts.bool("xinclude", false)?;
    config.xinclude = xinclude_requested;

    let doc = match Document::parse_with_config(xml.as_bytes(), &config) {
        Ok(doc) => doc,
        Err(MoxmlError::XInclude(_)) if xinclude_requested && !config.untrusted_profile => {
            // The ParseConfig path stringifies XInclude failures. Reparse
            // without XInclude (the document itself was valid) and run
            // the engine XInclude pass directly so the typed Ruby error
            // keeps the reason and href.
            let mut plain = config.clone();
            plain.xinclude = false;
            let mut doc = Document::parse_with_config(xml.as_bytes(), &plain)
                .map_err(|error| parse_config_error(ruby, error))?;
            let mut options = moxml::xinclude::XIncludeOptions::new();
            if let Some(resolver) = &config.catalog {
                options = options.with_resolver(resolver.clone());
            }
            if let Some(base_uri) = &config.base_uri {
                options = options.with_base_uri(base_uri.clone());
            }
            moxml::xinclude::process_with_options(&mut doc, &options)
                .map_err(|error| crate::catalog::xinclude_error(ruby, error))?;
            doc
        }
        Err(error) => return Err(parse_config_error(ruby, error)),
    };
    Ok(DocumentHandle::from_document(
        doc,
        Some(xml.as_bytes().to_vec()),
    ))
}

fn parse_config_error(ruby: &Ruby, error: MoxmlError) -> Error {
    match &error {
        MoxmlError::Catalog(_) | MoxmlError::XInclude(_) => convert::moxml_error(ruby, error),
        _ => parse_error(ruby, error),
    }
}

// ---- option helpers shared with the feature modules ---------------------



pub(crate) fn serialize_options_from_opts(
    opts: &convert::Opts,
) -> Result<moxml::document::SerializeOptions, Error> {
    use moxml::document::{LineEnding, SerializeOptions};
    let mut out = SerializeOptions::default();
    if let Some(value) = opts.opt_bool("xml_declaration")? {
        out.xml_declaration = value;
    }
    if let Some(value) = opts.opt_bool("preserve_declaration")? {
        out.preserve_declaration = value;
    }
    if let Some(value) = opts.opt_bool("no_declaration")? {
        out.preserve_declaration = !value;
        if value {
            out.xml_declaration = false;
        }
    }
    if let Some(value) = opts.opt_bool("declaration")? {
        out.preserve_declaration = value;
    }
    if let Some(indent) = opts.opt_usize("indent")? {
        out.indent = if indent == 0 { None } else { Some(indent) };
    }
    if let Some(text) = opts.opt_string("indent_text")? {
        out.indent_text = Some(text);
    }
    if let Some(value) = opts.opt_bool("expand_empty")? {
        out.expand_empty = value;
    }
    if let Some(ending) = opts.opt_string("line_ending")? {
        out.line_ending = if ending == "\r\n" || ending == "crlf" {
            LineEnding::CrLf
        } else {
            LineEnding::Lf
        };
    }
    if let Some(value) = opts.opt_bool("include_prolog")? {
        out.include_prolog = value;
    }
    if let Some(value) = opts.opt_bool("include_epilog")? {
        out.include_epilog = value;
    }
    if let Some(value) = opts.opt_bool("include_doctype")? {
        out.include_doctype = value;
    }
    Ok(out)
}

/// Serializes a node (element, text, cdata, comment, PI, entity
/// reference, attr, namespace, declaration, doctype) with the plain
/// moxml-rs `SerializeOptions` mapping used by the adapter options.

// ---- name resolution helpers (shared with mutation code) ----------------

fn lookup_prefix_anywhere(doc: &Document, prefix: &str) -> Option<String> {
    let root = doc.root();
    let mut stack = vec![root];
    while let Some(id) = stack.pop() {
        if let Ok(decls) = doc.namespace_declarations(id) {
            for decl in decls {
                if decl.prefix.as_deref() == Some(prefix) && !decl.uri.is_empty() {
                    return Some(decl.uri);
                }
            }
        }
        if let Ok(children) = doc.child_elements(id) {
            stack.extend(children);
        }
    }
    None
}

pub(crate) fn set_attribute_resolved(
    doc: &mut Document,
    id: NodeId,
    name: &str,
    value: &str,
) -> MoxmlResult<()> {
    if let Some((prefix, local)) = name.split_once(':') {
        if prefix.is_empty() || local.is_empty() {
            return Err(MoxmlError::InvalidName(name.into()));
        }
        if prefix == "xml" {
            return doc.set_attribute(
                id,
                QName::ns(Some(prefix), local, "http://www.w3.org/XML/1998/namespace"),
                value,
            );
        }
        let uri = doc
            .in_scope_namespaces(id)?
            .into_iter()
            .rev()
            .find(|decl| decl.prefix.as_deref() == Some(prefix))
            .map(|decl| decl.uri)
            .or_else(|| lookup_prefix_anywhere(doc, prefix))
            .ok_or_else(|| MoxmlError::UnboundPrefix(prefix.into()))?;
        return doc.set_attribute(id, QName::ns(Some(prefix), local, &uri), value);
    }
    doc.set_attribute(id, QName::local(name), value)
}

pub(crate) fn resolve_qname(doc: &Document, scope: Option<NodeId>, name: &str) -> MoxmlResult<QName> {
    if let Some((prefix, local)) = name.split_once(':') {
        if prefix.is_empty() || local.is_empty() {
            return Err(MoxmlError::InvalidName(name.into()));
        }
        if prefix == "xml" {
            return Ok(QName::ns(
                Some(prefix),
                local,
                "http://www.w3.org/XML/1998/namespace",
            ));
        }
        let scope_id = match scope {
            Some(id) => id,
            None => doc.root(),
        };
        let uri = doc
            .in_scope_namespaces(scope_id)?
            .into_iter()
            .rev()
            .find(|decl| decl.prefix.as_deref() == Some(prefix))
            .map(|decl| decl.uri)
            .or_else(|| lookup_prefix_anywhere(doc, prefix))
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
pub(crate) fn declare_namespace(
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


/// Coalesces adjacent Text siblings under `parent` into one Text node:
/// XPath and serialization treat adjacent text as a single text node,
/// and moxml-rs's arena/raw positional mapping requires the arena to
/// carry the same maximal-text-node shape.
pub(crate) fn coalesce_text_children(doc: &mut Document, parent: NodeId) -> MoxmlResult<()> {
    let children = doc.child_ids(parent)?;
    let mut index = 0;
    while index + 1 < children.len() {
        let first = children[index];
        let second = children[index + 1];
        let both_text = doc.node_kind(first)? == NodeKind::Text
            && doc.node_kind(second)? == NodeKind::Text;
        if both_text {
            let mut combined = doc.content(first)?;
            combined.push_str(&doc.content(second)?);
            doc.set_content(first, &combined)?;
            doc.remove_node(second)?;
            // `children` still lists the removed id; skip past both.
            index += 2;
        } else {
            index += 1;
        }
    }
    Ok(())
}

pub(crate) fn apply_attrs(
    doc: &mut Document,
    id: NodeId,
    attrs: Vec<(String, String)>,
) -> MoxmlResult<()> {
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
        set_attribute_resolved(doc, id, key, value)?;
    }
    Ok(())
}

// ---- XPath result conversion ---------------------------------------------

pub(crate) fn xpath_node_to_ref(
    doc: &Document,
    node: &moxml::xpath::XPathNode,
) -> Option<NodeRef> {
    if let Some(id) = node.node {
        return Some(NodeRef::Arena(id));
    }
    match node.kind {
        XPathNodeKind::Attribute => {
            let name = node.name.clone().unwrap_or_default();
            let (qualified, namespace) = match attribute_meta(doc, node.owner, &name) {
                Some((q, _, _, ns, _)) => (q, ns),
                None => (name, None),
            };
            Some(NodeRef::Attribute {
                owner: node.owner,
                name: qualified,
                value: node.value.clone(),
                namespace,
            })
        }
        XPathNodeKind::Namespace | XPathNodeKind::Other => Some(NodeRef::Namespace {
            owner: node.owner,
            prefix: node.name.clone(),
            uri: node.value.clone().unwrap_or_default(),
        }),
        _ => None,
    }
}

pub(crate) fn xpath_value_to_ruby(
    ruby: &Ruby,
    shared: &SharedDoc,
    value: XPathValue,
) -> Result<Value, Error> {
    Ok(match value {
        XPathValue::Boolean(b) => ruby.into_value(b),
        XPathValue::Number(n) => ruby.into_value(n),
        XPathValue::String(s) => ruby.into_value(s),
        XPathValue::NodeSet(entries) => {
            let doc = lock_doc(shared);
            let refs: Vec<NodeRef> = entries
                .iter()
                .filter_map(|entry| xpath_node_to_ref(&doc.doc, entry))
                .collect();
            drop(doc);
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
    })
}

// ---- function helpers (Ruby extension functions / variables) -------------

/// Builds moxml-rs ExtensionFunctions from a Ruby Hash of
/// `name => callable` or `name => { callable:, arity: ... }` entries.
/// The callables are referenced by the caller's argument for the
/// duration of the call; the closures wrap them in `Opaque` only for
/// the synchronous evaluation.
pub(crate) fn extension_functions_from_ruby(
    ruby: &Ruby,
    value: Option<Value>,
) -> Result<ExtensionFunctions, Error> {
    let mut out = ExtensionFunctions::new();
    let Some(value) = value else {
        return Ok(out);
    };
    if value.is_nil() {
        return Ok(out);
    }
    let hash = RHash::from_value(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "functions must be a Hash of name => callable",
        )
    })?;
    hash.foreach(|key: Value, val: Value| -> Result<ForEach, Error> {
        let name = convert::value_to_string(key)?;
        let (callable, arity_spec) = if let Some(spec) = RHash::from_value(val) {
            let callable = ["callable", "call", "proc", "fn"]
                .iter()
                .find_map(|key| convert::hash_get(ruby, spec, key))
                .ok_or_else(|| {
                    Error::new(
                        ruby.exception_arg_error(),
                        format!("extension function {name} spec has no callable"),
                    )
                })?;
            let arity = convert::hash_get(ruby, spec, "arity");
            (callable, arity)
        } else {
            (val, None)
        };
        if callable.is_nil() {
            return Err(Error::new(
                ruby.exception_arg_error(),
                format!("extension function {name} has no callable"),
            ));
        }
        let mut function = ExtensionFunction::new(name.clone(), {
            let opaque = magnus::value::Opaque::from(callable);
            move |args: &[String]| -> Result<String, moxml::extension::ExtensionError> {
                let ruby = Ruby::get().map_err(|_| {
                    moxml::extension::ExtensionError::new("extension function called off the Ruby thread")
                })?;
                let target = ruby.get_inner(opaque);
                let mut argv: Vec<Value> = Vec::with_capacity(args.len());
                for arg in args {
                    argv.push(ruby.str_new(arg).as_value());
                }
                match target.funcall::<_, _, Value>("call", &argv[..]) {
                    Ok(result) => {
                        if let Ok(s) = String::try_convert(result) {
                            Ok(s)
                        } else {
                            result
                                .funcall::<_, _, String>("to_s", ())
                                .map_err(|e| {
                                    moxml::extension::ExtensionError::new(format!(
                                        "extension function {name}: {e}"
                                    ))
                                })
                        }
                    }
                    Err(error) => Err(moxml::extension::ExtensionError::new(format!(
                        "extension function {name}: {error}"
                    ))),
                }
            }
        });
        if let Some(arity_value) = arity_spec {
            let arity = parse_arity(ruby, arity_value)?;
            function = function.with_arity(arity);
        }
        out.insert(function);
        Ok(ForEach::Continue)
    })?;
    Ok(out)
}

pub(crate) fn parse_arity(ruby: &Ruby, value: Value) -> Result<moxml::extension::Arity, Error> {
    use moxml::extension::Arity;
    if let Some(sym) = Symbol::from_value(value) {
        match sym.name()?.as_ref() {
            "any" => return Ok(Arity::any()),
            _ => {}
        }
    }
    if let Ok(int) = usize::try_convert(value) {
        return Ok(Arity::exact(int));
    }
    if let Some(array) = RArray::from_value(value) {
        let mut items = array.into_iter().map(usize::try_convert);
        match (items.next(), items.next()) {
            (Some(Ok(min)), Some(Ok(max))) => return Ok(Arity::range(min, max)),
            _ => {}
        }
    }
    if let Some(range) = magnus::Range::from_value(value) {
        let exclusive: bool = range.funcall("exclude_end?", ()).unwrap_or(false);
        if exclusive {
            return Err(Error::new(
                ruby.exception_arg_error(),
                "extension function arity range must be inclusive",
            ));
        }
        let min: usize = range.funcall("begin", ())?;
        let max: usize = range.funcall("end", ())?;
        return Ok(Arity::range(min, max));
    }
    Err(Error::new(
        ruby.exception_arg_error(),
        "arity must be an Integer, [min, max], or :any",
    ))
}

pub(crate) fn xpath_variables_from_ruby(
    ruby: &Ruby,
    value: Option<Value>,
) -> Result<HashMap<String, XPathVariable>, Error> {
    let mut out = HashMap::new();
    let Some(value) = value else {
        return Ok(out);
    };
    if value.is_nil() {
        return Ok(out);
    }
    let hash = RHash::from_value(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "variables must be a Hash of name => value",
        )
    })?;
    hash.foreach(|key: Value, val: Value| -> Result<ForEach, Error> {
        let name = convert::value_to_string(key)?;
        let variable = if convert::is_true(val) {
            XPathVariable::Boolean(true)
        } else if convert::is_false(val) {
            XPathVariable::Boolean(false)
        } else if let Ok(i) = i64::try_convert(val) {
            XPathVariable::Number(i as f64)
        } else if let Ok(f) = f64::try_convert(val) {
            XPathVariable::Number(f)
        } else {
            XPathVariable::String(convert::value_to_string(val)?)
        };
        out.insert(name, variable);
        Ok(ForEach::Continue)
    })?;
    Ok(out)
}

// ---- module functions -------------------------------------------------

fn native_parse(ruby: &Ruby, args: &[Value]) -> Result<DocumentHandle, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (xml,): (String,) = args.required;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    parse_with_opts(ruby, &xml, &opts)
}

fn native_parse_html(ruby: &Ruby, args: &[Value]) -> Result<DocumentHandle, Error> {
    use moxml::document::{HtmlParseMode, HtmlParseOptions};
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (html,): (String,) = args.required;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let mode = match opts.string("mode", "whatwg")?.as_str() {
        "whatwg" | "html5" => HtmlParseMode::Whatwg,
        "html4" => HtmlParseMode::Html4,
        other => {
            return Err(Error::new(
                ruby.exception_arg_error(),
                format!("mode must be :whatwg or :html4 (got {other:?})"),
            ))
        }
    };
    let options = HtmlParseOptions {
        mode,
        scripting: opts.bool("scripting", false)?,
    };
    let doc = Document::parse_html_with(html.as_bytes(), &options)
        .map_err(|error| parse_error(ruby, error))?;
    Ok(DocumentHandle::from_document(doc, None))
}

fn native_parse_fragment(ruby: &Ruby, xml: String) -> Result<FragmentHandle, Error> {
    let fragment =
        Document::parse_fragment(xml.as_bytes()).map_err(|error| parse_error(ruby, error))?;
    Ok(FragmentHandle { inner: fragment })
}

fn native_parse_html_fragment(
    ruby: &Ruby,
    args: &[Value],
) -> Result<HtmlFragmentHandle, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (html,): (String,) = args.required;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let context_tag = opts.string("context_tag", "body")?;
    let scripting = opts.bool("scripting", false)?;
    let options = moxml::document::HtmlParseOptions {
        mode: moxml::document::HtmlParseMode::Whatwg,
        scripting,
    };
    let fragment = Document::parse_html_fragment_with_options(
        html.as_bytes(),
        &context_tag,
        &options,
    )
    .map_err(|error| parse_error(ruby, error))?;
    Ok(HtmlFragmentHandle { inner: fragment })
}

fn available() -> bool {
    true
}

fn native_version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

fn native_moxml_rs_version() -> &'static str {
    MOXML_RS_VERSION
}

const MOXML_RS_VERSION: &str = "0.1.31";

// ---- fragments --------------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::Fragment", free_immediately)]
pub(crate) struct FragmentHandle {
    inner: moxml::document::Fragment,
}

impl FragmentHandle {
    fn to_nodeset(&self) -> NodeSetHandle {
        let doc = self.inner.document().clone();
        let shared = Arc::new(Mutex::new(DocumentState {
            doc,
            empty: false,
            source: None,
        }));
        NodeSetHandle {
            doc: shared,
            items: NodeSetItems::Arena(self.inner.nodes().to_vec()),
        }
    }
}

fn fragment_size(fragment: &FragmentHandle) -> usize {
    fragment.inner.len()
}

fn fragment_empty(fragment: &FragmentHandle) -> bool {
    fragment.inner.is_empty()
}

fn fragment_to_xml(ruby: &Ruby, fragment: &FragmentHandle) -> Result<String, Error> {
    fragment
        .inner
        .to_xml()
        .map_err(|error| convert::moxml_error(ruby, error))
}

fn fragment_nodes(fragment: &FragmentHandle) -> NodeSetHandle {
    fragment.to_nodeset()
}

fn fragment_node_to_xml(
    ruby: &Ruby,
    fragment: &FragmentHandle,
    index: usize,
) -> Result<String, Error> {
    fragment
        .inner
        .node_to_xml(index)
        .map_err(|error| convert::moxml_error(ruby, error))
}

#[magnus::wrap(class = "Moxml::Native::HtmlFragment", free_immediately)]
pub(crate) struct HtmlFragmentHandle {
    inner: moxml::document::HtmlFragment,
}

impl HtmlFragmentHandle {
    fn to_nodeset(&self) -> NodeSetHandle {
        let doc = self.inner.document().clone();
        let shared = Arc::new(Mutex::new(DocumentState {
            doc,
            empty: false,
            source: None,
        }));
        NodeSetHandle {
            doc: shared,
            items: NodeSetItems::Arena(self.inner.children().to_vec()),
        }
    }
}

fn html_fragment_size(fragment: &HtmlFragmentHandle) -> usize {
    fragment.inner.size()
}

fn html_fragment_empty(fragment: &HtmlFragmentHandle) -> bool {
    fragment.inner.is_empty()
}

fn html_fragment_to_html(ruby: &Ruby, fragment: &HtmlFragmentHandle) -> Result<String, Error> {
    fragment
        .inner
        .to_html()
        .map_err(|error| convert::moxml_error(ruby, error))
}

fn html_fragment_children(fragment: &HtmlFragmentHandle) -> NodeSetHandle {
    fragment.to_nodeset()
}

// ---- Document ---------------------------------------------------------

fn document_new(ruby: &Ruby, args: &[Value]) -> Result<DocumentHandle, Error> {
    let args = scan_args::<(), (Option<String>,), (), (), (), ()>(args)?;
    let (name,): (Option<String>,) = args.optional;
    let name = name.unwrap_or_else(|| "root".to_string());
    let doc = Document::with_root(QName::local(&name)).map_err(|error| moxml_error(ruby, error))?;
    Ok(DocumentHandle::from_document(doc, None))
}

fn document_empty(ruby: &Ruby) -> Result<DocumentHandle, Error> {
    DocumentHandle::from_empty().map_err(|error| moxml_error(ruby, error))
}

fn document_root(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    if state.empty {
        return Ok(None);
    }
    let id = state.doc.root();
    drop(state);
    Ok(Some(rb_self.node(NodeRef::Arena(id))))
}

fn document_to_xml(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    let has_decl = state.doc.has_xml_declaration();
    let serialize_opts = serialize_options_from_opts(&opts)?;
    let result = if state.empty {
        String::new()
    } else {
        state
            .doc
            .to_xml_with(&serialize_opts)
            .map_err(|error| moxml_error(ruby, error))?
    };
    let _ = has_decl;
    Ok(result)
}

fn document_to_html(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    let options = moxml::document::HtmlSerializeOptions {
        indent: opts.opt_usize("indent")?,
        xhtml: opts.bool("xhtml", false)?,
    };
    state
        .doc
        .to_html_with(&options)
        .map_err(|error| moxml_error(ruby, error))
}

fn document_to_xhtml(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    let options = moxml::document::HtmlSerializeOptions {
        indent: opts.opt_usize("indent")?,
        xhtml: true,
    };
    state
        .doc
        .to_xhtml_with(&options)
        .map_err(|error| moxml_error(ruby, error))
}

fn with_comments_kw(ruby: &Ruby, args: &[Value]) -> Result<bool, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    opts.bool("with_comments", false)
}

fn document_canonicalize(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let with_comments = with_comments_kw(ruby, args)?;
    let state = lock_doc(&rb_self.inner);
    state
        .doc
        .canonicalize_with(&moxml::c14n::CanonicalizeOptions { with_comments })
        .map_err(|error| moxml_error(ruby, error))
}

fn document_canonical_digest(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let with_comments = with_comments_kw(ruby, args)?;
    let state = lock_doc(&rb_self.inner);
    state
        .doc
        .canonical_digest_with(&moxml::c14n::CanonicalizeOptions { with_comments })
        .map_err(|error| moxml_error(ruby, error))
}

fn document_xpath(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<Value, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (expression,): (String,) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let namespaces = convert::parse_namespaces(namespaces)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let variables = xpath_variables_from_ruby(ruby, opts.get("variables"))?;
    let functions = extension_functions_from_ruby(ruby, opts.get("functions"))?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let result = {
        let state = lock_doc(&rb_self.inner);
        eval_state_xpath(&state, None, &expression, &namespaces, &variables, &functions)
    }
    .map_err(|error| moxml_error(ruby, error))?;
    xpath_value_to_ruby(ruby, &rb_self.inner, result)
}

pub(crate) fn eval_state_xpath(
    state: &DocumentState,
    context: Option<NodeId>,
    expression: &str,
    namespaces: &HashMap<String, String>,
    variables: &HashMap<String, XPathVariable>,
    functions: &ExtensionFunctions,
) -> MoxmlResult<XPathValue> {
    if !functions.is_empty() {
        return moxml::xpath::evaluate_with_functions(
            &state.doc,
            context,
            expression,
            namespaces,
            variables,
            functions,
        );
    }
    if !variables.is_empty() {
        return moxml::xpath::evaluate_with_variables(
            &state.doc,
            context,
            expression,
            namespaces,
            variables,
        );
    }
    match context {
        Some(node) => moxml::xpath::evaluate_from(&state.doc, node, expression, namespaces),
        None => moxml::xpath::evaluate(&state.doc, expression, namespaces),
    }
}

fn document_at_xpath(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<Value, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (expression,): (String,) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let namespaces = convert::parse_namespaces(namespaces)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let variables = xpath_variables_from_ruby(ruby, opts.get("variables"))?;
    let functions = extension_functions_from_ruby(ruby, opts.get("functions"))?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let value = {
        let state = lock_doc(&rb_self.inner);
        eval_state_xpath(&state, None, &expression, &namespaces, &variables, &functions)
    }
    .map_err(|error| moxml_error(ruby, error))?;
    match value {
        XPathValue::NodeSet(entries) => {
            let state = lock_doc(&rb_self.inner);
            let first = entries
                .iter()
                .find_map(|entry| xpath_node_to_ref(&state.doc, entry));
            drop(state);
            match first {
                Some(inner) => Ok(ruby.obj_wrap(rb_self.node(inner)).as_value()),
                None => Ok(ruby.qnil().as_value()),
            }
        }
        other => xpath_value_to_ruby(ruby, &rb_self.inner, other),
    }
}

fn document_css(ruby: &Ruby, rb_self_value: Value, selector: String) -> Result<Value, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let ids = {
        let state = lock_doc(&rb_self.inner);
        state
            .doc
            .css(&selector)
            .map_err(|error| moxml_error(ruby, error))?
    };
    xpath_value_to_ruby(
        ruby,
        &rb_self.inner,
        XPathValue::NodeSet(
            ids.into_iter()
                .map(|id| moxml::xpath::XPathNode {
                    kind: XPathNodeKind::Element,
                    node: Some(id),
                    owner: None,
                    name: None,
                    value: None,
                })
                .collect(),
        ),
    )
}

fn document_at_css(ruby: &Ruby, rb_self_value: Value, selector: String) -> Result<Value, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let id = {
        let state = lock_doc(&rb_self.inner);
        state
            .doc
            .at_css(&selector)
            .map_err(|error| moxml_error(ruby, error))?
    };
    match id {
        Some(id) => Ok(ruby.obj_wrap(rb_self.node(NodeRef::Arena(id))).as_value()),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn document_create_element(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let id = {
        let mut state = lock_doc(&rb_self.inner);
        let qname = if state.empty {
            if let Some((prefix, local)) = name.split_once(':') {
                QName {
                    prefix: Some(prefix.to_string()),
                    local: local.to_string(),
                    namespace: None,
                }
            } else {
                QName::local(&name)
            }
        } else {
            let root = state.doc.root();
            resolve_qname(&state.doc, Some(root), &name)
                .map_err(|error| moxml_error(ruby, error))?
        };
        state
            .doc
            .create_element(qname)
            .map_err(|error| moxml_error(ruby, error))?
    };
    Ok(rb_self.node(NodeRef::Arena(id)))
}

fn document_import_node(
    ruby: &Ruby,
    rb_self_value: Value,
    node_value: Value,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let node = fast_node(ruby, node_value)?;
    let id = node.arena_id(ruby)?;
    let source_doc = {
        let state = lock_doc(&node.doc);
        state.doc.clone()
    };
    let new_id = {
        let mut state = lock_doc(&rb_self.inner);
        state
            .doc
            .import_node(&source_doc, id)
            .map_err(|error| moxml_error(ruby, error))?
    };
    Ok(arena_handle(&rb_self.inner, new_id))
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
    {
        let mut state = lock_doc(&rb_self.inner);
        state
            .doc
            .set_root(id)
            .map_err(|error| moxml_error(ruby, error))?;
        state.empty = false;
    }
    Ok(rb_self.node(NodeRef::Arena(id)))
}

fn document_add_child(
    ruby: &Ruby,
    rb_self_value: Value,
    child_value: Value,
) -> Result<Value, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let child = fast_node(ruby, child_value)?;
    match &child.inner {
        NodeRef::Declaration(decl) => {
            let decl = decl.lock().clone();
            let mut state = lock_doc(&rb_self.inner);
            state
                .doc
                .create_declaration(
                    &decl.version,
                    decl.encoding.as_deref(),
                    decl.standalone.as_deref(),
                )
                .map_err(|error| moxml_error(ruby, error))?;
            Ok(rb_self_value)
        }
        NodeRef::Doctype(doctype) => {
            let doctype = doctype.lock().clone();
            let mut state = lock_doc(&rb_self.inner);
            state
                .doc
                .create_doctype(
                    &doctype.name,
                    doctype.external_id.as_deref(),
                    doctype.system_id.as_deref(),
                )
                .map_err(|error| moxml_error(ruby, error))?;
            if let Some(subset) = &doctype.internal_subset {
                if let Some(current) = state.doc.doctype().cloned() {
                    let mut updated = current;
                    updated.internal_subset = Some(subset.clone());
                    state.doc.set_doctype(updated);
                }
            }
            Ok(rb_self_value)
        }
        NodeRef::Arena(id) => {
            if !Arc::ptr_eq(&rb_self.inner, &child.doc) {
                return Err(native_error(ruby, "node belongs to a different document"));
            }
            let mut state = lock_doc(&rb_self.inner);
            match state.doc.node_kind(*id).map_err(|e| moxml_error(ruby, e))? {
                NodeKind::Element => {
                    if state.empty {
                        state
                            .doc
                            .set_root(*id)
                            .map_err(|e| moxml_error(ruby, e))?;
                        state.empty = false;
                    } else {
                        return Err(class_error(
                            ruby,
                            "Moxml::ValidationError",
                            "Document already has a root element",
                        ));
                    }
                }
                NodeKind::Comment => {
                    let text = state
                        .doc
                        .content(*id)
                        .map_err(|e| moxml_error(ruby, e))?;
                    if state.empty {
                        state
                            .doc
                            .add_prolog_comment(&text)
                            .map_err(|e| moxml_error(ruby, e))?;
                    } else {
                        state
                            .doc
                            .add_epilog_comment(&text)
                            .map_err(|e| moxml_error(ruby, e))?;
                    }
                }
                NodeKind::ProcessingInstruction => {
                    let name = state
                        .doc
                        .node_name(*id)
                        .map_err(|e| moxml_error(ruby, e))?;
                    let data = state
                        .doc
                        .content(*id)
                        .map_err(|e| moxml_error(ruby, e))?;
                    if state.empty {
                        state
                            .doc
                            .add_prolog_pi(&name, &data)
                            .map_err(|e| moxml_error(ruby, e))?;
                    } else {
                        state
                            .doc
                            .add_epilog_pi(&name, &data)
                            .map_err(|e| moxml_error(ruby, e))?;
                    }
                }
                _ => {
                    return Err(native_error(
                        ruby,
                        "a document can only adopt an element root, comment, processing instruction, declaration or doctype",
                    ))
                }
            }
            Ok(rb_self_value)
        }
        _ => Err(native_error(
            ruby,
            "a document can only adopt an element root, comment, processing instruction, declaration or doctype",
        )),
    }
}


fn document_same_node(
    ruby: &Ruby,
    rb_self_value: Value,
    other_value: Value,
) -> Result<bool, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    match fast_document(ruby, other_value) {
        Ok(other) => Ok(Arc::ptr_eq(&rb_self.inner, &other.inner)),
        Err(_) => Ok(false),
    }
}

fn document_identity_key(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let _ = ruby;
    Ok(format!("{:p}", Arc::as_ptr(&rb_self.inner)))
}

// ---- Document metadata methods ----------------------------------------

fn document_doctype(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    match state.doc.doctype() {
        Some(doctype) => {
            let handle = rb_self.node(NodeRef::Doctype(Arc::new(Mutex::new(doctype.clone()))));
            drop(state);
            Ok(ruby.obj_wrap(handle).as_value())
        }
        None => Ok(ruby.qnil().as_value()),
    }
}

fn document_declaration(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    match state.doc.declaration() {
        Some(decl) => {
            let handle =
                rb_self.node(NodeRef::Declaration(Arc::new(Mutex::new(decl.clone()))));
            drop(state);
            Ok(ruby.obj_wrap(handle).as_value())
        }
        None => Ok(ruby.qnil().as_value()),
    }
}

fn document_has_declaration(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    Ok(lock_doc(&rb_self.inner).doc.has_xml_declaration())
}

fn document_remove_declaration(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let mut state = lock_doc(&rb_self.inner);
    state.doc.remove_declaration();
    Ok(ruby.qnil().as_value())
}

fn document_create_declaration(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<NodeHandle, Error> {
    let args = scan_args::<(), (Option<Value>, Option<Value>, Option<Value>), (), (), (), ()>(args)?;
    let (version_value, encoding_value, standalone_value): (Option<Value>, Option<Value>, Option<Value>) =
        args.optional;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let version = match version_value {
        Some(v) if !v.is_nil() => convert::value_to_string(v)?,
        _ => "1.0".to_string(),
    };
    let encoding = match encoding_value {
        Some(v) if !v.is_nil() => Some(convert::value_to_string(v)?),
        _ => Some("UTF-8".to_string()),
    };
    let standalone = match standalone_value {
        Some(v) if !v.is_nil() => Some(convert::value_to_string(v)?),
        _ => None,
    };
    let decl = moxml::document::Declaration {
        version,
        encoding,
        standalone,
        raw: None,
    };
    Ok(rb_self.node(NodeRef::Declaration(Arc::new(Mutex::new(decl)))))
}

fn document_create_doctype(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<NodeHandle, Error> {
    let args =
        scan_args::<(String,), (Option<Value>, Option<Value>), (), (), (), ()>(args)?;
    let (name,): (String,) = args.required;
    let (external_value, system_value): (Option<Value>, Option<Value>) = args.optional;
    let external_id = match external_value {
        Some(v) if !v.is_nil() => Some(convert::value_to_string(v)?),
        _ => None,
    };
    let system_id = match system_value {
        Some(v) if !v.is_nil() => Some(convert::value_to_string(v)?),
        _ => None,
    };
    let rb_self = fast_document(ruby, rb_self_value)?;
    let mut doctype = moxml::document::Doctype::new(
        &name,
        external_id.as_deref(),
        system_id.as_deref(),
    );
    if let Some(subset) = None::<String> {
        doctype.internal_subset = Some(subset);
    }
    Ok(rb_self.node(NodeRef::Doctype(Arc::new(Mutex::new(doctype)))))
}

fn document_base_uri(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    Ok(lock_doc(&rb_self.inner).doc.base_uri().map(str::to_string))
}

fn document_set_base_uri(
    ruby: &Ruby,
    rb_self_value: Value,
    uri: Option<String>,
) -> Result<Option<String>, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let mut state = lock_doc(&rb_self.inner);
    state.doc.set_base_uri(uri.as_deref());
    Ok(uri)
}

fn document_parse_diagnostics(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    let diagnostics = state.doc.parse_diagnostics();
    let array = ruby.ary_new_capa(diagnostics.len());
    for diag in diagnostics {
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("kind"), diag.kind.as_str())?;
        hash.aset(ruby.to_symbol("message"), diag.message.as_str())?;
        hash.aset(ruby.to_symbol("at"), diag.at)?;
        hash.aset(ruby.to_symbol("line"), diag.line.map(|v| v as i64))?;
        hash.aset(ruby.to_symbol("column"), diag.column.map(|v| v as i64))?;
        array.push(hash)?;
    }
    Ok(array)
}

fn document_parse_errors(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    let array = ruby.ary_new_capa(state.doc.parse_diagnostics().len());
    for diag in state.doc.parse_diagnostics() {
        array.push(diag.message.as_str())?;
    }
    Ok(array)
}

fn document_plan_rows(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    if state.empty {
        return Ok(ruby.ary_new());
    }
    let rows = state.doc.element_rows();
    let array = ruby.ary_new_capa(rows.len());
    for row in rows {
        let item = ruby.ary_new_capa(4);
        item.push(row.name.qualified())?;
        let attrs = ruby.ary_new_capa(row.attributes.len() * 2);
        for attr in &row.attributes {
            attrs.push(attr.name.qualified())?;
            attrs.push(attr.value.as_str())?;
        }
        item.push(attrs)?;
        // first text child (direct text content run's first Text row)
        let first_text = row.content.iter().find_map(|content| match content {
            moxml::document::ContentRow::Text(text) => Some(text.clone()),
            _ => None,
        });
        item.push(first_text.map(|t| ruby.str_new(&t).as_value()).unwrap_or_else(|| ruby.qnil().as_value()))?;
        item.push(row.depth)?;
        array.push(item)?;
    }
    Ok(array)
}

// ---- Node reads -------------------------------------------------------

fn node_type_name(node: &NodeHandle, doc: &Document) -> MoxmlResult<&'static str> {
    Ok(match &node.inner {
        NodeRef::Arena(id) => doc.node_kind(*id)?.name(),
        NodeRef::Attribute { .. } => "attribute",
        NodeRef::Namespace { .. } => "namespace",
        NodeRef::Doctype(_) => "doctype",
        NodeRef::Declaration(_) => "declaration",
    })
}

fn node_name(ruby: &Ruby, rb_self_value: Value) -> Result<RString, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<RString> = (|| match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id)? {
            NodeKind::Element => Ok(ruby.str_new(doc.name(*id)?.local.as_str())),
            _ => Ok(ruby.str_new(doc.node_name_ref(*id)?)),
        },
        NodeRef::Attribute { name, .. } => {
            let local = name.split_once(':').map_or(name.as_str(), |(_, local)| local);
            Ok(ruby.str_new(local))
        }
        NodeRef::Namespace { prefix, .. } => Ok(ruby.str_new(
            prefix.as_deref().unwrap_or("xmlns"),
        )),
        NodeRef::Doctype(doctype) => {
            let name = doctype.lock().name.clone();
            Ok(ruby.str_new(&name))
        }
        NodeRef::Declaration(_) => Ok(ruby.str_new("xml")),
    })();
    drop(state);
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_qualified_name(ruby: &Ruby, rb_self_value: Value) -> Result<RString, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<RString> = (|| match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id)? {
            NodeKind::Element => {
                let name = doc.name(*id)?.qualified();
                Ok(ruby.str_new(name.as_ref()))
            }
            _ => Ok(ruby.str_new(doc.node_name_ref(*id)?)),
        },
        NodeRef::Attribute { name, .. } => Ok(ruby.str_new(name)),
        NodeRef::Namespace { prefix, .. } => Ok(ruby.str_new(
            prefix.as_deref().unwrap_or("xmlns"),
        )),
        NodeRef::Doctype(doctype) => {
            let name = doctype.lock().name.clone();
            Ok(ruby.str_new(&name))
        }
        NodeRef::Declaration(_) => Ok(ruby.str_new("xml")),
    })();
    drop(state);
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_local_name(ruby: &Ruby, rb_self_value: Value) -> Result<RString, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<RString> = (|| match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id)? {
            NodeKind::Element => Ok(ruby.str_new(doc.name(*id)?.local.as_str())),
            _ => Ok(ruby.str_new(doc.node_name_ref(*id)?)),
        },
        NodeRef::Attribute { name, .. } => {
            let local = name.split_once(':').map_or(name.as_str(), |(_, local)| local);
            Ok(ruby.str_new(local))
        }
        NodeRef::Namespace { prefix, .. } => Ok(ruby.str_new(
            prefix.as_deref().unwrap_or("xmlns"),
        )),
        NodeRef::Doctype(doctype) => {
            let name = doctype.lock().name.clone();
            Ok(ruby.str_new(&name))
        }
        NodeRef::Declaration(_) => Ok(ruby.str_new("xml")),
    })();
    drop(state);
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_prefix(ruby: &Ruby, rb_self_value: Value) -> Result<Option<RString>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<Option<RString>> = (|| match &rb_self.inner {
        NodeRef::Arena(id) => Ok(doc.prefix_ref(*id)?.map(|prefix| ruby.str_new(prefix))),
        NodeRef::Attribute { name, namespace, .. } => {
            let prefix = name.split_once(':').map(|(prefix, _)| prefix);
            if prefix.is_some() || namespace.is_some() {
                Ok(prefix.map(|prefix| ruby.str_new(prefix)))
            } else {
                Ok(None)
            }
        }
        NodeRef::Namespace { prefix, .. } => {
            Ok(prefix.as_deref().map(|prefix| ruby.str_new(prefix)))
        }
        NodeRef::Doctype(_) | NodeRef::Declaration(_) => Ok(None),
    })();
    drop(state);
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_namespace_uri(ruby: &Ruby, rb_self_value: Value) -> Result<Option<RString>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<Option<RString>> = (|| match &rb_self.inner {
        NodeRef::Arena(id) => Ok(doc
            .namespace_uri_ref(*id)?
            .map(|uri| ruby.str_new(uri))),
        NodeRef::Attribute { owner, name, namespace, .. } => {
            if let Some(ns) = namespace {
                return Ok(Some(ruby.str_new(ns)));
            }
            Ok(attribute_meta(doc, *owner, name)
                .and_then(|(_, _, _, ns, _)| ns)
                .map(|ns| ruby.str_new(&ns)))
        }
        NodeRef::Namespace { uri, .. } => Ok(Some(ruby.str_new(uri))),
        NodeRef::Doctype(_) | NodeRef::Declaration(_) => Ok(None),
    })();
    drop(state);
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_expanded_name(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.expanded_name(*id),
            NodeRef::Attribute { owner, name, .. } => {
                if let Some((q, _, prefix, ns, _)) = attribute_meta(doc, *owner, name) {
                    Ok(match ns {
                        Some(uri) => format!("{{{uri}}}{}", local_of(&q)),
                        None => prefix
                            .map(|p| format!("{p}:{}", local_of(&q)))
                            .unwrap_or_else(|| local_of(&q)),
                    })
                } else {
                    Ok(name.clone())
                }
            }
            NodeRef::Namespace { prefix, .. } => {
                Ok(prefix.clone().unwrap_or_else(|| "xmlns".into()))
            }
            NodeRef::Doctype(doctype) => Ok(doctype.lock().name.clone()),
            NodeRef::Declaration(_) => Ok("xml".to_string()),
        }
    })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_namespace_declarations(
    ruby: &Ruby,
    rb_self_value: Value,
) -> Result<Vec<(Option<String>, String)>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<Vec<(Option<String>, String)>> = (|| -> MoxmlResult<Vec<(Option<String>, String)>> { match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id)? {
            NodeKind::Element => Ok(doc
                .namespace_declarations(*id)?
                .into_iter()
                .map(|decl| (decl.prefix, decl.uri))
                .collect()),
            _ => Ok(Vec::new()),
        },
        _ => Ok(Vec::new()),
    } })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_namespaces(ruby: &Ruby, rb_self_value: Value) -> Result<Vec<(Option<String>, String)>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<Vec<(Option<String>, String)>> = (|| -> MoxmlResult<Vec<(Option<String>, String)>> { match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id)? {
            NodeKind::Element => Ok(doc
                .in_scope_namespaces(*id)?
                .into_iter()
                .map(|decl| (decl.prefix, decl.uri))
                .collect()),
            _ => Ok(Vec::new()),
        },
        _ => Ok(Vec::new()),
    } })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_text(ruby: &Ruby, rb_self_value: Value) -> Result<RString, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<RString> = (|| match &rb_self.inner {
        NodeRef::Arena(id) => {
            let content = match doc.first_child(*id) {
                Ok(Some(first)) => {
                    let kind = doc.node_kind(first)?;
                    if kind == NodeKind::Text
                        && doc.next_sibling(first)?.is_none()
                    {
                        doc.content_ref(first)?
                    } else {
                        doc.content_ref(*id)?
                    }
                }
                Ok(None) => std::borrow::Cow::Borrowed(""),
                Err(_) => doc.content_ref(*id)?,
            };
            Ok(ruby.str_new(content.as_ref()))
        }
        NodeRef::Attribute { owner, name, value, .. } => Ok(ruby.str_new(
            &attribute_current_value(doc, *owner, name, value),
        )),
        NodeRef::Namespace { uri, .. } => Ok(ruby.str_new(uri)),
        NodeRef::Doctype(doctype) => {
            let raw = doctype.lock().raw.clone();
            Ok(ruby.str_new(&raw))
        }
        NodeRef::Declaration(decl) => {
            let decl = decl.lock();
            let mut out = format!("<?xml version=\"{}\"", decl.version);
            if let Some(enc) = &decl.encoding {
                out.push_str(&format!(" encoding=\"{enc}\""));
            }
            if let Some(standalone) = &decl.standalone {
                out.push_str(&format!(" standalone=\"{standalone}\""));
            }
            out.push_str("?>");
            Ok(ruby.str_new(&out))
        }
    })();
    drop(state);
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_raw_content(ruby: &Ruby, rb_self_value: Value) -> Result<RString, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<RString> = (|| match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id)? {
            NodeKind::Element => Ok(ruby.str_new(doc.text_ref(*id)?.as_ref())),
            _ => Ok(ruby.str_new(doc.content_ref(*id)?.as_ref())),
        },
        NodeRef::Attribute { owner, name, value, .. } => Ok(ruby.str_new(
            &attribute_current_value(doc, *owner, name, value),
        )),
        NodeRef::Namespace { uri, .. } => Ok(ruby.str_new(uri)),
        NodeRef::Doctype(doctype) => {
            let raw = doctype.lock().raw.clone();
            Ok(ruby.str_new(&raw))
        }
        NodeRef::Declaration(_) => Ok(ruby.str_new("")),
    })();
    drop(state);
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_value(ruby: &Ruby, rb_self_value: Value) -> Result<RString, Error> {
    node_text(ruby, rb_self_value)
}

fn node_node_type(ruby: &Ruby, rb_self_value: Value) -> Result<Symbol, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let name = node_type_name(rb_self, &state.doc).map_err(|e| moxml_error(ruby, e))?;
    Ok(ruby.to_symbol(name))
}

fn node_kind_is(ruby: &Ruby, rb_self_value: Value, kind: &str) -> Result<bool, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let name = node_type_name(rb_self, &state.doc).map_err(|e| moxml_error(ruby, e))?;
    Ok(name == kind)
}

macro_rules! node_kind_pred {
    ($name:ident, $kind:literal) => {
        fn $name(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
            node_kind_is(ruby, rb_self_value, $kind)
        }
    };
}

node_kind_pred!(node_element_p, "element");
node_kind_pred!(node_text_p, "text");
node_kind_pred!(node_cdata_p, "cdata");
node_kind_pred!(node_comment_p, "comment");
node_kind_pred!(node_pi_p, "processing_instruction");
node_kind_pred!(node_entity_ref_p, "entity_reference");
node_kind_pred!(node_attribute_p, "attribute");
node_kind_pred!(node_namespace_p, "namespace");
node_kind_pred!(node_doctype_p, "doctype");
node_kind_pred!(node_declaration_p, "declaration");

fn node_children(ruby: &Ruby, rb_self_value: Value) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let ids: Vec<NodeId> = match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id) {
            Ok(NodeKind::Element) => doc
                .child_ids(*id)
                .map_err(|error| moxml_error(ruby, error))?,
            _ => Vec::new(),
        },
        _ => Vec::new(),
    };
    drop(state);
    Ok(rb_self.node_set(ids))
}

fn node_element_children(ruby: &Ruby, rb_self_value: Value) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let ids: Vec<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        let doc = &state.doc;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id) {
                Ok(NodeKind::Element) => doc
                    .child_elements(*id)
                    .map_err(|error| moxml_error(ruby, error))?,
                _ => Vec::new(),
            },
            _ => Vec::new(),
        }
    };
    Ok(rb_self.node_set(ids))
}

fn node_each_child(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    if !ruby.block_given() {
        return Ok(rb_self_value.enumeratorize("each_child", ()).as_value());
    }
    let ids: Vec<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => match state.doc.node_kind(*id) {
                Ok(NodeKind::Element) => state.doc.child_ids(*id).unwrap_or_default(),
                _ => Vec::new(),
            },
            _ => Vec::new(),
        }
    };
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
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let mut pairs = match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id) {
            Ok(NodeKind::Element) => doc.attribute_pairs_ref(*id).unwrap_or_default(),
            _ => Vec::new(),
        },
        _ => Vec::new(),
    };
    let array = ruby.ary_new_capa(pairs.len());
    for (name, value) in pairs.drain(..) {
        array.push(convert::pair_array(ruby, name.as_ref(), value))?;
    }
    Ok(array)
}

fn node_attribute_nodes(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let pairs: Vec<(String, String, Option<String>)> = {
        let state = lock_doc(&rb_self.doc);
        let doc = &state.doc;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id) {
                Ok(NodeKind::Element) => doc
                    .attributes_ref(*id)
                    .map(|attrs| {
                        attrs
                            .map(|attr| {
                                (
                                    attr.qualified().into_owned(),
                                    attr.value.to_string(),
                                    attr.namespace.map(str::to_string),
                                )
                            })
                            .collect()
                    })
                    .unwrap_or_default(),
                _ => Vec::new(),
            },
            _ => Vec::new(),
        }
    };
    let owner = match &rb_self.inner {
        NodeRef::Arena(id) => Some(*id),
        _ => None,
    };
    let array = ruby.ary_new_capa(pairs.len());
    for (name, value, namespace) in pairs {
        let handle = NodeHandle {
            doc: Arc::clone(&rb_self.doc),
            inner: NodeRef::Attribute {
                owner,
                name,
                value: Some(value),
                namespace,
            },
        };
        array.push(ruby.obj_wrap(handle))?;
    }
    Ok(array)
}

fn node_attributes(ruby: &Ruby, rb_self_value: Value) -> Result<RHash, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let hash = ruby.hash_new();
    if let NodeRef::Arena(id) = &rb_self.inner {
        if let Ok(NodeKind::Element) = doc.node_kind(*id) {
            if let Ok(attrs) = doc.attributes_ref(*id) {
                for attr in attrs {
                    let name = attr.qualified();
                    hash.aset(name.as_ref(), attr.value)?;
                }
            }
        }
    }
    Ok(hash)
}

fn node_attribute_names(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let array = ruby.ary_new();
    if let NodeRef::Arena(id) = &rb_self.inner {
        if let Ok(NodeKind::Element) = doc.node_kind(*id) {
            if let Ok(attrs) = doc.attributes_ref(*id) {
                for attr in attrs {
                    array.push(ruby.str_new(attr.qualified().as_ref()))?;
                }
            }
        }
    }
    Ok(array)
}

fn node_attribute_values(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let array = ruby.ary_new();
    if let NodeRef::Arena(id) = &rb_self.inner {
        if let Ok(NodeKind::Element) = doc.node_kind(*id) {
            if let Ok(attrs) = doc.attributes_ref(*id) {
                for attr in attrs {
                    array.push(ruby.str_new(attr.value))?;
                }
            }
        }
    }
    Ok(array)
}

fn node_attribute(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<Option<RString>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<Option<RString>> = (|| match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id)? {
            NodeKind::Element => Ok(doc
                .attribute_value_ref(*id, &name)?
                .map(|value| ruby.str_new(value))),
            _ => Ok(None),
        },
        _ => Ok(None),
    })();
    drop(state);
    result.map_err(|error| moxml_error(ruby, error))
}

/// Qualified-name-safe bare attribute read: only a no-namespace
/// attribute matches a bare name.
fn node_bare_attribute(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<Option<RString>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let id = match &rb_self.inner {
        NodeRef::Arena(id) => *id,
        _ => return Ok(None),
    };
    let attrs = match doc.attributes_ref(id) {
        Ok(attrs) => attrs,
        Err(_) => return Ok(None),
    };
    Ok(attrs
        .filter(|attr| attr.namespace.is_none() && attr.qualified().as_ref() == name.as_str())
        .map(|attr| ruby.str_new(attr.value))
        .next())
}

fn node_attribute_node(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let id = match &rb_self.inner {
        NodeRef::Arena(id) => *id,
        _ => return Ok(ruby.qnil().as_value()),
    };
    let found = doc.attributes(id).ok().and_then(|attrs| {
        attrs
            .iter()
            .find(|a| a.name.qualified() == name || (!name.contains(':') && a.name.local == name))
            .map(|a| (a.name.qualified(), a.name.namespace.as_deref().map(str::to_string), a.value.clone()))
    });
    drop(state);
    match found {
        Some((qualified, namespace, value)) => {
            let handle = NodeHandle {
                doc: Arc::clone(&rb_self.doc),
                inner: NodeRef::Attribute {
                    owner: Some(id),
                    name: qualified,
                    value: Some(value),
                    namespace,
                },
            };
            Ok(ruby.obj_wrap(handle).as_value())
        }
        None => Ok(ruby.qnil().as_value()),
    }
}

fn node_attribute_ns(
    ruby: &Ruby,
    rb_self_value: Value,
    uri: Option<String>,
    local: String,
) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let id = match &rb_self.inner {
        NodeRef::Arena(id) => *id,
        _ => return Ok(ruby.qnil().as_value()),
    };
    let found = doc.attributes(id).ok().and_then(|attrs| {
        attrs
            .iter()
            .find(|a| {
                a.name.local == local
                    && a.name.namespace.as_deref() == uri.as_deref()
            })
            .map(|a| (a.name.qualified(), a.name.namespace.as_deref().map(str::to_string), a.value.clone()))
    });
    drop(state);
    match found {
        Some((qualified, namespace, value)) => {
            let handle = NodeHandle {
                doc: Arc::clone(&rb_self.doc),
                inner: NodeRef::Attribute {
                    owner: Some(id),
                    name: qualified,
                    value: Some(value),
                    namespace,
                },
            };
            Ok(ruby.obj_wrap(handle).as_value())
        }
        None => Ok(ruby.qnil().as_value()),
    }
}

fn node_parent(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let parent: Option<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        let doc = &state.doc;
        match &rb_self.inner {
            NodeRef::Arena(id) => doc.parent(*id).ok().flatten(),
            NodeRef::Attribute { owner, .. } | NodeRef::Namespace { owner, .. } => *owner,
            NodeRef::Doctype(_) | NodeRef::Declaration(_) => None,
        }
    };
    Ok(rb_self.optional_node(parent))
}

fn node_next_sibling(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id: Option<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.next_sibling(*id).ok().flatten(),
            _ => None,
        }
    };
    Ok(rb_self.optional_node(id))
}

fn node_previous_sibling(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id: Option<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.previous_sibling(*id).ok().flatten(),
            _ => None,
        }
    };
    Ok(rb_self.optional_node(id))
}

fn node_next_element(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id: Option<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.next_element(*id).ok().flatten(),
            _ => None,
        }
    };
    Ok(rb_self.optional_node(id))
}

fn node_previous_element(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id: Option<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.previous_element(*id).ok().flatten(),
            _ => None,
        }
    };
    Ok(rb_self.optional_node(id))
}

fn node_first_child(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id: Option<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.first_child(*id).ok().flatten(),
            _ => None,
        }
    };
    Ok(rb_self.optional_node(id))
}

fn node_last_child(ruby: &Ruby, rb_self_value: Value) -> Result<Option<NodeHandle>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id: Option<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.last_child(*id).ok().flatten(),
            _ => None,
        }
    };
    Ok(rb_self.optional_node(id))
}

fn node_ancestors(ruby: &Ruby, rb_self_value: Value) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let ids: Vec<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.ancestors(*id).unwrap_or_default(),
            _ => Vec::new(),
        }
    };
    Ok(rb_self.node_set(ids))
}

fn node_descendants(ruby: &Ruby, rb_self_value: Value) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let ids: Vec<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.descendants(*id).unwrap_or_default(),
            _ => Vec::new(),
        }
    };
    Ok(rb_self.node_set(ids))
}

fn node_following_siblings(ruby: &Ruby, rb_self_value: Value) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let ids: Vec<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.following_siblings(*id).unwrap_or_default(),
            _ => Vec::new(),
        }
    };
    Ok(rb_self.node_set(ids))
}

fn node_preceding_siblings(ruby: &Ruby, rb_self_value: Value) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let ids: Vec<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.preceding_siblings(*id).unwrap_or_default(),
            _ => Vec::new(),
        }
    };
    Ok(rb_self.node_set(ids))
}

fn node_siblings(ruby: &Ruby, rb_self_value: Value) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let ids: Vec<NodeId> = {
        let state = lock_doc(&rb_self.doc);
        match &rb_self.inner {
            NodeRef::Arena(id) => state.doc.siblings(*id).unwrap_or_default(),
            _ => Vec::new(),
        }
    };
    Ok(rb_self.node_set(ids))
}

fn node_to_xml(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let serialize_opts = serialize_options_from_opts(&opts)?;
    let doc = &state.doc;
    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> { match &rb_self.inner {
        NodeRef::Arena(id) => {
            let kind = doc.node_kind(*id)?;
            match kind {
                NodeKind::Text => {
                    let text = doc.content(*id)?;
                    Ok(moxml::c14n::escape_text(&text))
                }
                NodeKind::CData => {
                    let text = doc.content(*id)?;
                    Ok(format!("<![CDATA[{text}]]>"))
                }
                NodeKind::Comment => {
                    let text = doc.content(*id)?;
                    Ok(format!("<!--{text}-->"))
                }
                NodeKind::ProcessingInstruction => {
                    let target = doc.node_name(*id)?;
                    let data = doc.content(*id)?;
                    if data.is_empty() {
                        Ok(format!("<?{target}?>"))
                    } else {
                        Ok(format!("<?{target} {data}?>"))
                    }
                }
                NodeKind::EntityReference => {
                    let name = doc.node_name(*id)?;
                    Ok(format!("&{name};"))
                }
                _ => doc.to_xml_node_with(*id, &serialize_opts),
            }
        }
        NodeRef::Attribute { owner, name, value, .. } => {
            let current = attribute_current_value(doc, *owner, name, value);
            Ok(format!(
                "{}=\"{}\"",
                name,
                moxml::c14n::escape_attribute(&current)
            ))
        }
        NodeRef::Namespace { prefix, uri, .. } => Ok(match prefix {
            Some(prefix) => {
                format!("xmlns:{prefix}=\"{}\"", moxml::c14n::escape_attribute(uri))
            }
            None => format!("xmlns=\"{}\"", moxml::c14n::escape_attribute(uri)),
        }),
        NodeRef::Doctype(doctype) => Ok(doctype.lock().raw.clone()),
        NodeRef::Declaration(decl) => {
            let decl = decl.lock();
            let mut out = format!("<?xml version=\"{}\"", decl.version);
            if let Some(enc) = &decl.encoding {
                out.push_str(&format!(" encoding=\"{enc}\""));
            }
            if let Some(standalone) = &decl.standalone {
                out.push_str(&format!(" standalone=\"{standalone}\""));
            }
            out.push_str("?>");
            Ok(out)
        }
    } })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_inner_xml(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> { match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id)? {
            NodeKind::Element => doc.inner_xml(*id),
            _ => Ok(String::new()),
        },
        _ => Ok(String::new()),
    } })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_set_inner_xml(
    ruby: &Ruby,
    rb_self_value: Value,
    xml: String,
) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id = rb_self.arena_id(ruby)?;
    let ids = {
        let mut state = lock_doc(&rb_self.doc);
        let ids = state
            .doc
            .set_inner_xml(id, &xml)
            .map_err(|error| moxml_error(ruby, error))?;
        coalesce_text_children(&mut state.doc, id)
            .map_err(|error| moxml_error(ruby, error))?;
        ids
    };
    Ok(rb_self.node_set(ids))
}

fn node_append_xml(
    ruby: &Ruby,
    rb_self_value: Value,
    xml: String,
) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id = rb_self.arena_id(ruby)?;
    let ids = {
        let mut state = lock_doc(&rb_self.doc);
        let ids = state
            .doc
            .append_xml(id, &xml)
            .map_err(|error| moxml_error(ruby, error))?;
        coalesce_text_children(&mut state.doc, id)
            .map_err(|error| moxml_error(ruby, error))?;
        ids
    };
    Ok(rb_self.node_set(ids))
}

fn node_path(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> { match &rb_self.inner {
        NodeRef::Arena(id) => match doc.node_kind(*id)? {
            NodeKind::Element => doc.node_path(*id),
            _ => Ok(String::new()),
        },
        _ => Ok(String::new()),
    } })();
    result.map_err(|error| moxml_error(ruby, error))
}

fn node_document(ruby: &Ruby, rb_self_value: Value) -> Result<DocumentHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    Ok(DocumentHandle {
        inner: Arc::clone(&rb_self.doc),
    })
}

fn node_same_node(ruby: &Ruby, rb_self_value: Value, other_value: Value) -> Result<bool, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let other = match fast_node(ruby, other_value) {
        Ok(other) => other,
        Err(_) => return Ok(false),
    };
    if !Arc::ptr_eq(&rb_self.doc, &other.doc) {
        return Ok(false);
    }
    Ok(rb_self.inner == other.inner)
}

fn node_identity_key(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let addr = Arc::as_ptr(&rb_self.doc) as usize;
    let part = match &rb_self.inner {
        NodeRef::Arena(id) => format!("arena:{id:?}"),
        NodeRef::Attribute { owner, name, .. } => format!("attr:{owner:?}:{name}"),
        NodeRef::Namespace { owner, prefix, uri } => format!("ns:{owner:?}:{prefix:?}:{uri}"),
        NodeRef::Doctype(_) => "doctype".to_string(),
        NodeRef::Declaration(_) => "declaration".to_string(),
    };
    Ok(format!("{addr}:{part}"))
}

fn node_hash(ruby: &Ruby, rb_self_value: Value) -> Result<u64, Error> {
    let key = node_identity_key(ruby, rb_self_value)?;
    use std::hash::{Hash, Hasher};
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    key.hash(&mut hasher);
    Ok(hasher.finish())
}

// ---- spans / source positions ------------------------------------------

fn source_of_node<'a>(state: &'a DocumentState) -> Option<&'a [u8]> {
    state.source.as_deref().map(|v| v.as_slice())
}

fn node_source_span_fn(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let span: Option<SourceSpan> = match &rb_self.inner {
        NodeRef::Arena(id) => state.doc.node_source_span(*id),
        _ => None,
    };
    match span {
        Some(span) => Ok(source_span_hash(ruby, &span, source_of_node(&state)).as_value()),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn node_node_span_fn(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let span = match &rb_self.inner {
        NodeRef::Arena(id) => state.doc.node_span(*id),
        _ => None,
    };
    match span {
        Some(range) => Ok(convert::range_hash(ruby, range.start, range.end).as_value()),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn node_byte_offset(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let span = match &rb_self.inner {
        NodeRef::Arena(id) => state.doc.node_span(*id),
        _ => None,
    };
    match span {
        Some(range) => Ok(ruby.into_value(range.start)),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn node_source_position(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let span = match &rb_self.inner {
        NodeRef::Arena(id) => state.doc.node_span(*id),
        _ => None,
    };
    match (span, source_of_node(&state)) {
        (Some(range), Some(source)) => {
            let (line, col) = moxml::document::line_column(source, range.start);
            let hash = ruby.hash_new();
            hash.aset(ruby.to_symbol("line"), line)?;
            hash.aset(ruby.to_symbol("column"), col)?;
            drop(state);
            Ok(hash.as_value())
        }
        _ => Ok(ruby.qnil().as_value()),
    }
}

fn node_line_number(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let span = match &rb_self.inner {
        NodeRef::Arena(id) => state.doc.node_span(*id),
        _ => None,
    };
    match (span, source_of_node(&state)) {
        (Some(range), Some(source)) => {
            let (line, _) = moxml::document::line_column(source, range.start);
            Ok(ruby.into_value(line))
        }
        _ => Ok(ruby.qnil().as_value()),
    }
}

fn node_attribute_spans(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let array = ruby.ary_new();
    if let NodeRef::Arena(id) = &rb_self.inner {
        if let Ok(spans) = state.doc.attribute_spans(*id) {
            for span in spans {
                match span {
                    Some(range) => array.push(convert::range_hash(ruby, range.start, range.end))?,
                    None => array.push(ruby.qnil().as_value())?,
                }
            }
        }
    }
    Ok(array)
}

fn node_attribute_value_span(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    if let NodeRef::Arena(id) = &rb_self.inner {
        if let Some(range) = state.doc.attribute_value_span(*id, &name) {
            return Ok(convert::range_hash(ruby, range.start, range.end).as_value());
        }
    }
    Ok(ruby.qnil().as_value())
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
    let attrs = convert::parse_attrs(attrs)?;
    let parent_id = rb_self.arena_id(ruby)?;
    let id = {
        let mut state = lock_doc(&rb_self.doc);
        let qname = resolve_qname(&state.doc, Some(parent_id), &name)
            .map_err(|error| moxml_error(ruby, error))?;
        let id = state
            .doc
            .append_element(parent_id, qname)
            .map_err(|error| moxml_error(ruby, error))?;
        apply_attrs(&mut state.doc, id, attrs).map_err(|error| moxml_error(ruby, error))?;
        if let Some(text) = text {
            state
                .doc
                .append_text(id, &text)
                .map_err(|error| moxml_error(ruby, error))?;
        }
        coalesce_text_children(&mut state.doc, id)
            .map_err(|error| moxml_error(ruby, error))?;
        id
    };
    Ok(rb_self.same_node(id))
}

fn node_add_text(ruby: &Ruby, rb_self_value: Value, text: String) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let parent_id = rb_self.arena_id(ruby)?;
    let id = {
        let mut state = lock_doc(&rb_self.doc);
        let id = state
            .doc
            .append_text(parent_id, &text)
            .map_err(|error| moxml_error(ruby, error))?;
        coalesce_text_children(&mut state.doc, parent_id)
            .map_err(|error| moxml_error(ruby, error))?;
        id
    };
    Ok(rb_self.same_node(id))
}

fn node_add_cdata(ruby: &Ruby, rb_self_value: Value, text: String) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let parent_id = rb_self.arena_id(ruby)?;
    let id = {
        let mut state = lock_doc(&rb_self.doc);
        state
            .doc
            .append_cdata(parent_id, &text)
            .map_err(|error| moxml_error(ruby, error))?
    };
    Ok(rb_self.same_node(id))
}

fn node_add_comment(ruby: &Ruby, rb_self_value: Value, text: String) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let parent_id = rb_self.arena_id(ruby)?;
    let id = {
        let mut state = lock_doc(&rb_self.doc);
        state
            .doc
            .append_comment(parent_id, &text)
            .map_err(|error| moxml_error(ruby, error))?
    };
    Ok(rb_self.same_node(id))
}

fn node_add_processing_instruction(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (target,): (String,) = args.required;
    let (data_value,): (Option<Value>,) = args.optional;
    let parent_id = rb_self.arena_id(ruby)?;
    let data = match data_value {
        Some(v) if !v.is_nil() => convert::value_to_string(v)?,
        _ => String::new(),
    };
    let id = {
        let mut state = lock_doc(&rb_self.doc);
        state
            .doc
            .append_processing_instruction(parent_id, &target, &data)
            .map_err(|error| moxml_error(ruby, error))?
    };
    Ok(rb_self.same_node(id))
}

fn node_add_entity_reference(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let parent_id = rb_self.arena_id(ruby)?;
    let id = {
        let mut state = lock_doc(&rb_self.doc);
        state
            .doc
            .append_entity_reference(parent_id, &name)
            .map_err(|error| moxml_error(ruby, error))?
    };
    Ok(rb_self.same_node(id))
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
    {
        let mut state = lock_doc(&rb_self.doc);
        state
            .doc
            .append_child(parent_id, child_id)
            .map_err(|error| moxml_error(ruby, error))?;
        coalesce_text_children(&mut state.doc, parent_id)
            .map_err(|error| moxml_error(ruby, error))?;
    }
    Ok(rb_self.same_node(child_id))
}

fn node_add_previous_sibling(
    ruby: &Ruby,
    rb_self_value: Value,
    sibling_value: Value,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let sibling = fast_node(ruby, sibling_value)?;
    if !Arc::ptr_eq(&rb_self.doc, &sibling.doc) {
        return Err(native_error(ruby, "node belongs to a different document"));
    }
    let anchor = rb_self.arena_id(ruby)?;
    let node = sibling.arena_id(ruby)?;
    {
        let mut state = lock_doc(&rb_self.doc);
        state
            .doc
            .insert_before(anchor, node)
            .map_err(|error| moxml_error(ruby, error))?;
    }
    Ok(rb_self.same_node(node))
}

fn node_add_next_sibling(
    ruby: &Ruby,
    rb_self_value: Value,
    sibling_value: Value,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let sibling = fast_node(ruby, sibling_value)?;
    if !Arc::ptr_eq(&rb_self.doc, &sibling.doc) {
        return Err(native_error(ruby, "node belongs to a different document"));
    }
    let anchor = rb_self.arena_id(ruby)?;
    let node = sibling.arena_id(ruby)?;
    {
        let mut state = lock_doc(&rb_self.doc);
        state
            .doc
            .insert_after(anchor, node)
            .map_err(|error| moxml_error(ruby, error))?;
    }
    Ok(rb_self.same_node(node))
}

fn node_replace_children(
    ruby: &Ruby,
    rb_self_value: Value,
    children_value: Value,
) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let array = RArray::from_value(children_value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "replace_children expects an Array of Nodes",
        )
    })?;
    let mut ids = Vec::with_capacity(array.len());
    for item in array {
        let handle = fast_node(ruby, item)?;
        if !Arc::ptr_eq(&rb_self.doc, &handle.doc) {
            return Err(native_error(ruby, "node belongs to a different document"));
        }
        ids.push(handle.arena_id(ruby)?);
    }
    let parent_id = rb_self.arena_id(ruby)?;
    {
        let mut state = lock_doc(&rb_self.doc);
        state
            .doc
            .clear_children(parent_id)
            .map_err(|error| moxml_error(ruby, error))?;
        for id in ids {
            state
                .doc
                .append_child(parent_id, id)
                .map_err(|error| moxml_error(ruby, error))?;
        }
    }
    Ok(rb_self_value)
}

fn node_replace_with(
    ruby: &Ruby,
    rb_self_value: Value,
    replacement_value: Value,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let replacement = fast_node(ruby, replacement_value)?;
    if !Arc::ptr_eq(&rb_self.doc, &replacement.doc) {
        return Err(native_error(ruby, "node belongs to a different document"));
    }
    let target = rb_self.arena_id(ruby)?;
    let node = replacement.arena_id(ruby)?;
    {
        let mut state = lock_doc(&rb_self.doc);
        state
            .doc
            .replace_node(target, node)
            .map_err(|error| moxml_error(ruby, error))?;
    }
    Ok(rb_self.same_node(node))
}

fn node_duplicate(ruby: &Ruby, rb_self_value: Value) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id = rb_self.arena_id(ruby)?;
    let new_id = {
        let mut state = lock_doc(&rb_self.doc);
        let source = state.doc.clone();
        state
            .doc
            .import_node(&source, id)
            .map_err(|error| moxml_error(ruby, error))?
    };
    Ok(rb_self.same_node(new_id))
}

fn node_set_attribute(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
    value: String,
) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id = rb_self.arena_id(ruby)?;
    {
        let mut state = lock_doc(&rb_self.doc);
        if name == "xmlns" {
            declare_namespace(&mut state.doc, id, None, &value)
                .map_err(|error| moxml_error(ruby, error))?;
        } else if let Some(prefix) = name.strip_prefix("xmlns:") {
            declare_namespace(&mut state.doc, id, Some(prefix), &value)
                .map_err(|error| moxml_error(ruby, error))?;
        } else {
            set_attribute_resolved(&mut state.doc, id, &name, &value)
                .map_err(|error| moxml_error(ruby, error))?;
        }
    }
    Ok(value)
}

fn node_remove_attribute(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id = rb_self.arena_id(ruby)?;
    let mut state = lock_doc(&rb_self.doc);
    if name == "xmlns" {
        state
            .doc
            .remove_namespace(id, None)
            .map_err(|error| moxml_error(ruby, error))?;
        return Ok(None);
    }
    if let Some(prefix) = name.strip_prefix("xmlns:") {
        state
            .doc
            .remove_namespace(id, Some(prefix))
            .map_err(|error| moxml_error(ruby, error))?;
        return Ok(None);
    }
    let removed = state
        .doc
        .remove_attribute(id, &name)
        .map_err(|error| moxml_error(ruby, error))?;
    Ok(removed.map(|attr| attr.value))
}

fn node_declare_namespace(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let args = scan_args::<(Option<String>, String), (), (), (), (), ()>(args)?;
    let (prefix,): (Option<String>,) = (args.required.0,);
    let (uri,): (String,) = (args.required.1,);
    let id = rb_self.arena_id(ruby)?;
    {
        let mut state = lock_doc(&rb_self.doc);
        declare_namespace(&mut state.doc, id, prefix.as_deref(), &uri)
            .map_err(|error| moxml_error(ruby, error))?;
    }
    let handle = NodeHandle {
        doc: Arc::clone(&rb_self.doc),
        inner: NodeRef::Namespace {
            owner: Some(id),
            prefix,
            uri,
        },
    };
    Ok(ruby.obj_wrap(handle).as_value())
}

fn node_remove_namespace(
    ruby: &Ruby,
    rb_self_value: Value,
    prefix: Option<String>,
) -> Result<bool, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let id = rb_self.arena_id(ruby)?;
    let mut state = lock_doc(&rb_self.doc);
    state
        .doc
        .remove_namespace(id, prefix.as_deref())
        .map_err(|error| moxml_error(ruby, error))
}

fn node_set_name(ruby: &Ruby, rb_self_value: Value, name: String) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    match &rb_self.inner {
        NodeRef::Attribute { owner, name: old, .. } => {
            let owner = owner.ok_or_else(|| native_error(ruby, "detached attribute"))?;
            let mut state = lock_doc(&rb_self.doc);
            let old_value = attribute_current_value(&state.doc, Some(owner), old, &None);
            state
                .doc
                .remove_attribute(owner, old)
                .map_err(|error| moxml_error(ruby, error))?;
            set_attribute_resolved(&mut state.doc, owner, &name, &old_value)
                .map_err(|error| moxml_error(ruby, error))?;
            Ok(name)
        }
        _ => {
            let id = rb_self.arena_id(ruby)?;
            let mut state = lock_doc(&rb_self.doc);
            // Resolve the qualified name in this element's own in-scope
            // namespaces (its own declarations plus ancestors): a
            // namespace declared on the element before renaming it is
            // already in scope here.
            let qname = resolve_qname(&state.doc, Some(id), &name)
                .map_err(|error| moxml_error(ruby, error))?;
            state
                .doc
                .set_node_name(id, qname)
                .map_err(|error| moxml_error(ruby, error))?;
            Ok(name)
        }
    }
}

fn node_set_text(ruby: &Ruby, rb_self_value: Value, content: String) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    match &rb_self.inner {
        NodeRef::Attribute { owner, name, .. } => {
            let owner = owner.ok_or_else(|| native_error(ruby, "detached attribute"))?;
            let mut state = lock_doc(&rb_self.doc);
            set_attribute_resolved(&mut state.doc, owner, name, &content)
                .map_err(|error| moxml_error(ruby, error))?;
            Ok(content)
        }
        NodeRef::Namespace { .. } => Err(native_error(
            ruby,
            "a namespace declaration's URI cannot be set through set_text",
        )),
        _ => {
            let id = rb_self.arena_id(ruby)?;
            let mut state = lock_doc(&rb_self.doc);
            state
                .doc
                .set_content(id, &content)
                .map_err(|error| moxml_error(ruby, error))?;
            Ok(content)
        }
    }
}

fn node_remove(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    match &rb_self.inner {
        NodeRef::Attribute { owner, name, .. } => {
            if let Some(owner) = owner {
                let mut state = lock_doc(&rb_self.doc);
                state
                    .doc
                    .remove_attribute(*owner, name)
                    .map_err(|error| moxml_error(ruby, error))?;
            }
            Ok(ruby.qnil().as_value())
        }
        NodeRef::Arena(id) => {
            let id = *id;
            let mut state = lock_doc(&rb_self.doc);
            state
                .doc
                .remove_node(id)
                .map_err(|error| moxml_error(ruby, error))?;
            Ok(rb_self_value)
        }
        NodeRef::Doctype(_) => {
            let mut state = lock_doc(&rb_self.doc);
            state.doc.remove_doctype();
            Ok(rb_self_value)
        }
        NodeRef::Declaration(_) => {
            let mut state = lock_doc(&rb_self.doc);
            state.doc.remove_declaration();
            Ok(rb_self_value)
        }
        NodeRef::Namespace { .. } => Ok(rb_self_value),
    }
}

// ---- node-level XPath / CSS / C14N --------------------------------------

pub(crate) fn node_arena_context(node: &NodeHandle) -> Option<NodeId> {
    match &node.inner {
        NodeRef::Arena(id) => Some(*id),
        NodeRef::Attribute { owner, .. } | NodeRef::Namespace { owner, .. } => *owner,
        _ => None,
    }
}

fn node_xpath(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (expression,): (String,) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let namespaces = convert::parse_namespaces(namespaces)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let variables = xpath_variables_from_ruby(ruby, opts.get("variables"))?;
    let functions = extension_functions_from_ruby(ruby, opts.get("functions"))?;
    let rb_self = fast_node(ruby, rb_self_value)?;
    let context = node_arena_context(rb_self);
    let value = {
        let state = lock_doc(&rb_self.doc);
        eval_state_xpath(&state, context, &expression, &namespaces, &variables, &functions)
    }
    .map_err(|error| moxml_error(ruby, error))?;
    xpath_value_to_ruby(ruby, &rb_self.doc, value)
}

fn node_at_xpath(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (expression,): (String,) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let namespaces = convert::parse_namespaces(namespaces)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let variables = xpath_variables_from_ruby(ruby, opts.get("variables"))?;
    let functions = extension_functions_from_ruby(ruby, opts.get("functions"))?;
    let rb_self = fast_node(ruby, rb_self_value)?;
    let context = node_arena_context(rb_self);
    let value = {
        let state = lock_doc(&rb_self.doc);
        eval_state_xpath(&state, context, &expression, &namespaces, &variables, &functions)
    }
    .map_err(|error| moxml_error(ruby, error))?;
    match value {
        XPathValue::NodeSet(entries) => {
            let state = lock_doc(&rb_self.doc);
            let first = entries
                .iter()
                .find_map(|entry| xpath_node_to_ref(&state.doc, entry));
            drop(state);
            match first {
                Some(inner) => Ok(ruby.obj_wrap(rb_self.same_ref(inner)).as_value()),
                None => Ok(ruby.qnil().as_value()),
            }
        }
        other => xpath_value_to_ruby(ruby, &rb_self.doc, other),
    }
}

impl NodeHandle {
    fn same_ref(&self, inner: NodeRef) -> NodeHandle {
        NodeHandle {
            doc: Arc::clone(&self.doc),
            inner,
        }
    }
}

fn node_css(ruby: &Ruby, rb_self_value: Value, selector: String) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let context = node_arena_context(rb_self);
    let ids = {
        let state = lock_doc(&rb_self.doc);
        match context {
            Some(id) => state
                .doc
                .css_from(id, &selector)
                .map_err(|error| moxml_error(ruby, error))?,
            None => state
                .doc
                .css(&selector)
                .map_err(|error| moxml_error(ruby, error))?,
        }
    };
    xpath_value_to_ruby(
        ruby,
        &rb_self.doc,
        XPathValue::NodeSet(
            ids.into_iter()
                .map(|id| moxml::xpath::XPathNode {
                    kind: XPathNodeKind::Element,
                    node: Some(id),
                    owner: None,
                    name: None,
                    value: None,
                })
                .collect(),
        ),
    )
}

fn node_at_css(ruby: &Ruby, rb_self_value: Value, selector: String) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let context = node_arena_context(rb_self);
    let id = {
        let state = lock_doc(&rb_self.doc);
        match context {
            Some(id) => state
                .doc
                .at_css_from(id, &selector)
                .map_err(|error| moxml_error(ruby, error))?,
            None => state
                .doc
                .at_css(&selector)
                .map_err(|error| moxml_error(ruby, error))?,
        }
    };
    match id {
        Some(id) => Ok(ruby.obj_wrap(rb_self.same_node(id)).as_value()),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn c14n_options_from(
    opts: &convert::Opts,
) -> Result<moxml::c14n_extra::C14nOptions, Error> {
    use moxml::c14n_extra::C14nAlgorithm;
    let algorithm = match opts.string("algorithm", "inclusive10")?.as_str() {
        "inclusive10" | "inclusive_1_0" | "c14n" | "c14n10" => C14nAlgorithm::Inclusive10,
        "inclusive11" | "inclusive_1_1" | "c14n11" => C14nAlgorithm::Inclusive11,
        "exclusive10" | "exclusive" | "exc_c14n" => C14nAlgorithm::Exclusive10,
        other => {
            return Err(Error::new(
                Ruby::get().map(|r| r.exception_arg_error()).unwrap_or_else(|_| {
                    Ruby::get().unwrap().exception_arg_error()
                }),
                format!(
                    "algorithm must be :inclusive10, :inclusive11 or :exclusive10 (got {other:?})"
                ),
            ))
        }
    };
    Ok(moxml::c14n_extra::C14nOptions {
        with_comments: opts.bool("with_comments", false)?,
        algorithm,
        inclusive_namespaces: opts.string_list("inclusive_namespaces")?,
    })
}

fn node_digest(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let drop_ws_text = opts.bool("drop_ws_text", false)?;
    let rb_self = fast_node(ruby, rb_self_value)?;
    let NodeRef::Arena(id) = &rb_self.inner else {
        return Ok(ruby.qnil().as_value());
    };
    let state = lock_doc(&rb_self.doc);
    match state.doc.node_digest(*id, drop_ws_text) {
        Ok(digest) => Ok(ruby.into_value(digest)),
        Err(MoxmlError::InvalidNode) => Ok(ruby.qnil().as_value()),
        Err(error) => Err(moxml_error(ruby, error)),
    }
}

fn node_canonicalize(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = convert::Opts::from_ruby(ruby, args.keywords)?;
    let c14n_opts = c14n_options_from(&opts)?;
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let id = match &rb_self.inner {
        NodeRef::Arena(id) => *id,
        _ => return Err(native_error(ruby, "canonicalize requires a document node")),
    };
    moxml::c14n_extra::canonicalize_node(&state.doc, id, &c14n_opts)
        .map_err(|error| moxml_error(ruby, error))
}


// ---- namespace handle helpers -------------------------------------------

fn namespace_node_handle(owner: Option<NodeId>, prefix: Option<String>, uri: String) -> NodeRef {
    NodeRef::Namespace { owner, prefix, uri }
}

fn node_namespace_node(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let found: Option<(Option<String>, String)> = match &rb_self.inner {
        NodeRef::Arena(id) => {
            let uri = doc.namespace_uri(*id).ok().flatten();
            let prefix = doc.prefix(*id).ok().flatten();
            match uri {
                Some(uri) if !uri.is_empty() || prefix.is_some() => Some((prefix, uri)),
                Some(uri) => Some((prefix, uri)),
                None => None,
            }
        }
        NodeRef::Attribute { owner, name, namespace, .. } => {
            let (prefix, ns) = match attribute_meta(doc, *owner, name) {
                Some((_, _, prefix, ns, _)) => (prefix, ns),
                None => (prefix_of(name), namespace.clone()),
            };
            ns.filter(|uri| !uri.is_empty()).map(|uri| (prefix, uri))
        }
        NodeRef::Namespace { prefix, uri, .. } => Some((prefix.clone(), uri.clone())),
        NodeRef::Doctype(_) | NodeRef::Declaration(_) => None,
    };
    match found {
        Some((prefix, uri)) => {
            let handle = rb_self.same_ref(namespace_node_handle(
                match &rb_self.inner {
                    NodeRef::Arena(id) => Some(*id),
                    NodeRef::Attribute { owner, .. } | NodeRef::Namespace { owner, .. } => *owner,
                    _ => None,
                },
                prefix,
                uri,
            ));
            Ok(ruby.obj_wrap(handle).as_value())
        }
        None => Ok(ruby.qnil().as_value()),
    }
}

fn node_namespace_handle(
    ruby: &Ruby,
    rb_self_value: Value,
    prefix: Option<String>,
    uri: String,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let owner = match &rb_self.inner {
        NodeRef::Arena(id) => Some(*id),
        NodeRef::Attribute { owner, .. } | NodeRef::Namespace { owner, .. } => *owner,
        _ => None,
    };
    let _ = ruby;
    Ok(rb_self.same_ref(namespace_node_handle(owner, prefix, uri)))
}

fn node_namespace_declaration_nodes(
    ruby: &Ruby,
    rb_self_value: Value,
) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let refs: Vec<NodeRef> = {
        let state = lock_doc(&rb_self.doc);
        let doc = &state.doc;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id) {
                Ok(NodeKind::Element) => doc
                    .namespace_declarations(*id)
                    .map(|decls| {
                        decls
                            .into_iter()
                            .map(|decl| {
                                namespace_node_handle(Some(*id), decl.prefix, decl.uri)
                            })
                            .collect()
                    })
                    .unwrap_or_default(),
                _ => Vec::new(),
            },
            _ => Vec::new(),
        }
    };
    Ok(NodeSetHandle {
        doc: Arc::clone(&rb_self.doc),
        items: NodeSetItems::Refs(refs),
    })
}

fn node_in_scope_namespace_nodes(
    ruby: &Ruby,
    rb_self_value: Value,
) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let refs: Vec<NodeRef> = {
        let state = lock_doc(&rb_self.doc);
        let doc = &state.doc;
        match &rb_self.inner {
            NodeRef::Arena(id) => match doc.node_kind(*id) {
                Ok(NodeKind::Element) => doc
                    .in_scope_namespaces(*id)
                    .map(|decls| {
                        decls
                            .into_iter()
                            .map(|decl| {
                                namespace_node_handle(Some(*id), decl.prefix, decl.uri)
                            })
                            .collect()
                    })
                    .unwrap_or_default(),
                _ => Vec::new(),
            },
            _ => Vec::new(),
        }
    };
    Ok(NodeSetHandle {
        doc: Arc::clone(&rb_self.doc),
        items: NodeSetItems::Refs(refs),
    })
}

fn node_uri(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.doc);
    let doc = &state.doc;
    let result: MoxmlResult<String> = (|| -> MoxmlResult<String> {
        Ok(match &rb_self.inner {
            NodeRef::Namespace { uri, .. } => uri.clone(),
            NodeRef::Attribute { owner, name, namespace, .. } => {
                if let Some(ns) = namespace {
                    ns.clone()
                } else {
                    attribute_meta(doc, *owner, name)
                        .and_then(|(_, _, _, ns, _)| ns)
                        .unwrap_or_default()
                }
            }
            NodeRef::Arena(id) => doc.namespace_uri(*id)?.unwrap_or_default(),
            _ => String::new(),
        })
    })();
    result.map_err(|error| moxml_error(ruby, error))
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

fn nodeset_to_ary(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    nodeset_to_a(ruby, rb_self_value)
}

// ---- declaration / doctype accessors ------------------------------------

fn declaration_attr(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    if let NodeRef::Declaration(decl) = &rb_self.inner {
        let decl = decl.lock();
        return Ok(match name.as_str() {
            "version" => Some(decl.version.clone()),
            "encoding" => decl.encoding.clone(),
            "standalone" => decl.standalone.clone(),
            _ => None,
        });
    }
    Ok(None)
}

fn declaration_set_attr(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
    value: Option<String>,
) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    if let NodeRef::Declaration(decl) = &rb_self.inner {
        let mut decl = decl.lock();
        match name.as_str() {
            "version" => {
                if let Some(value) = &value {
                    decl.version = value.clone();
                }
            }
            "encoding" => decl.encoding = value.clone(),
            "standalone" => decl.standalone = value.clone(),
            _ => {}
        }
        return Ok(value);
    }
    Ok(None)
}

fn doctype_name(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    if let NodeRef::Doctype(doctype) = &rb_self.inner {
        return Ok(Some(doctype.lock().name.clone()));
    }
    Ok(None)
}

fn doctype_external_id(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    if let NodeRef::Doctype(doctype) = &rb_self.inner {
        return Ok(doctype.lock().external_id.clone());
    }
    Ok(None)
}

fn doctype_system_id(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    if let NodeRef::Doctype(doctype) = &rb_self.inner {
        return Ok(doctype.lock().system_id.clone());
    }
    Ok(None)
}

fn doctype_internal_subset(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let rb_self = fast_node(ruby, rb_self_value)?;
    if let NodeRef::Doctype(doctype) = &rb_self.inner {
        return Ok(doctype.lock().internal_subset.clone());
    }
    Ok(None)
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
    native.define_error("XPathError", error)?;
    native.define_error("CssError", error)?;
    native.define_error("XsltError", error)?;
    native.define_error("XsdError", error)?;
    native.define_error("RelaxNgError", error)?;
    native.define_error("SchematronError", error)?;
    native.define_error("DtdError", error)?;
    native.define_error("SignatureError", error)?;
    native.define_error("FormatError", error)?;
    native.define_error("SelectorError", error)?;
    native.define_error("ExtensionError", error)?;
    native.define_error("EngineError", error)?;
    native.define_error("CatalogError", error)?;
    native.define_error("XIncludeError", error)?;
    native.define_error("EncryptionError", error)?;

    let document = native.define_class("Document", ruby.class_object())?;
    let node = native.define_class("Node", ruby.class_object())?;
    let node_set = native.define_class("NodeSet", ruby.class_object())?;
    let fragment = native.define_class("Fragment", ruby.class_object())?;
    let html_fragment = native.define_class("HtmlFragment", ruby.class_object())?;

    native.define_module_function("parse", function!(native_parse, -1))?;
    native.define_module_function("parse_html", function!(native_parse_html, -1))?;
    native.define_module_function("parse_fragment", function!(native_parse_fragment, 1))?;
    native.define_module_function(
        "parse_html_fragment",
        function!(native_parse_html_fragment, -1),
    )?;
    native.define_module_function("available?", function!(available, 0))?;
    native.define_module_function("version", function!(native_version, 0))?;
    native.define_module_function(
        "moxml_rs_version",
        function!(native_moxml_rs_version, 0),
    )?;

    document.define_singleton_method("new", function!(document_new, -1))?;
    document.define_singleton_method("empty", function!(document_empty, 0))?;
    document.define_method("root", method!(document_root, 0))?;
    document.define_method("document_element", method!(document_root, 0))?;
    document.define_method("to_xml", method!(document_to_xml, -1))?;
    document.define_method("to_html", method!(document_to_html, -1))?;
    document.define_method("to_xhtml", method!(document_to_xhtml, -1))?;
    document.define_method("canonicalize", method!(document_canonicalize, -1))?;
    document.define_method("canonical_digest", method!(document_canonical_digest, -1))?;
    document.define_method("canonicalize_exclusive", method!(features::document_canonicalize_exclusive, -1))?;
    document.define_method(
        "canonicalize_with_algorithm",
        method!(features::document_canonicalize_with_algorithm, -1),
    )?;
    document.define_method("canonicalize_subset", method!(features::document_canonicalize_subset, -1))?;
    document.define_method("equivalent_to", method!(features::document_equivalent_to, -1))?;
    document.define_method("xpath", method!(document_xpath, -1))?;
    document.define_method("at_xpath", method!(document_at_xpath, -1))?;
    document.define_method("xpath_from", method!(features::document_xpath_from, -1))?;
    document.define_method("css", method!(document_css, 1))?;
    document.define_method("at_css", method!(document_at_css, 1))?;
    document.define_method("create_element", method!(document_create_element, 1))?;
    document.define_method("create_text", method!(features::document_create_text, 1))?;
    document.define_method("create_cdata", method!(features::document_create_cdata, 1))?;
    document.define_method("create_comment", method!(features::document_create_comment, 1))?;
    document.define_method(
        "create_processing_instruction",
        method!(features::document_create_pi, 2),
    )?;
    document.define_method(
        "create_entity_reference",
        method!(features::document_create_entity_reference, 1),
    )?;
    document.define_method(
        "create_doctype",
        method!(document_create_doctype, -1),
    )?;
    document.define_method(
        "create_declaration",
        method!(document_create_declaration, -1),
    )?;
    document.define_method("set_root", method!(document_set_root, 1))?;
    document.define_method("import_node", method!(document_import_node, 1))?;
    document.define_method("add_child", method!(document_add_child, 1))?;
    document.define_method("children", method!(features::document_children, 0))?;
    document.define_method("doctype", method!(document_doctype, 0))?;
    document.define_method("declaration", method!(document_declaration, 0))?;
    document.define_method(
        "has_declaration?",
        method!(document_has_declaration, 0),
    )?;
    document.define_method(
        "remove_declaration",
        method!(document_remove_declaration, 0),
    )?;
    document.define_method("base_uri", method!(document_base_uri, 0))?;
    document.define_method("base_uri=", method!(document_set_base_uri, 1))?;
    document.define_method(
        "parse_diagnostics",
        method!(document_parse_diagnostics, 0),
    )?;
    document.define_method("parse_errors", method!(document_parse_errors, 0))?;
    document.define_method("plan_rows", method!(document_plan_rows, 0))?;
    document.define_method("node_type", method!(features::document_node_type, 0))?;
    document.define_method("text", method!(features::document_text, 0))?;
    document.define_method("node_count", method!(features::document_node_count, 0))?;
    document.define_method("source_position", method!(features::document_source_position, 1))?;
    document.define_method("source_line_column", method!(features::document_source_line_column, 1))?;
    document.define_method("element_rows", method!(features::document_element_rows, 0))?;
    document.define_method("xpath_elements", method!(features::document_xpath_elements, -1))?;
    document.define_method("free", method!(features::document_free, 0))?;
    document.define_method("same_node?", method!(document_same_node, 1))?;
    document.define_method("==", method!(document_same_node, 1))?;
    document.define_method("identity_key", method!(document_identity_key, 0))?;

    node.define_method("name", method!(node_name, 0))?;
    node.define_method("qualified_name", method!(node_qualified_name, 0))?;
    node.define_method("local_name", method!(node_local_name, 0))?;
    node.define_method("prefix", method!(node_prefix, 0))?;
    node.define_method("namespace_uri", method!(node_namespace_uri, 0))?;
    node.define_method("expanded_name", method!(node_expanded_name, 0))?;
    node.define_method("text", method!(node_text, 0))?;
    node.define_method("content", method!(node_text, 0))?;
    node.define_method("inner_text", method!(node_text, 0))?;
    node.define_method("raw_content", method!(node_raw_content, 0))?;
    node.define_method("value", method!(node_value, 0))?;
    node.define_method("node_type", method!(node_node_type, 0))?;
    node.define_method("element?", method!(node_element_p, 0))?;
    node.define_method("text?", method!(node_text_p, 0))?;
    node.define_method("cdata?", method!(node_cdata_p, 0))?;
    node.define_method("comment?", method!(node_comment_p, 0))?;
    node.define_method("processing_instruction?", method!(node_pi_p, 0))?;
    node.define_method("entity_reference?", method!(node_entity_ref_p, 0))?;
    node.define_method("attribute?", method!(node_attribute_p, 0))?;
    node.define_method("namespace?", method!(node_namespace_p, 0))?;
    node.define_method("doctype?", method!(node_doctype_p, 0))?;
    node.define_method("declaration?", method!(node_declaration_p, 0))?;
    node.define_method("children", method!(node_children, 0))?;
    node.define_method("element_children", method!(node_element_children, 0))?;
    node.define_method("elements", method!(node_element_children, 0))?;
    node.define_method("each_child", method!(node_each_child, 0))?;
    node.define_method("attributes", method!(node_attributes, 0))?;
    node.define_method("attribute_pairs", method!(node_attribute_pairs, 0))?;
    node.define_method("attribute_nodes", method!(node_attribute_nodes, 0))?;
    node.define_method("attribute_names", method!(node_attribute_names, 0))?;
    node.define_method("attribute_values", method!(node_attribute_values, 0))?;
    node.define_method("attribute", method!(node_attribute, 1))?;
    node.define_method("bare_attribute", method!(node_bare_attribute, 1))?;
    node.define_method("attribute_node", method!(node_attribute_node, 1))?;
    node.define_method("attribute_ns", method!(node_attribute_ns, 2))?;
    node.define_method(
        "namespace_declarations",
        method!(node_namespace_declarations, 0),
    )?;
    node.define_method("namespaces", method!(node_namespaces, 0))?;
    node.define_method("namespace_node", method!(node_namespace_node, 0))?;
    node.define_method("namespace_handle", method!(node_namespace_handle, 2))?;
    node.define_method(
        "namespace_declaration_nodes",
        method!(node_namespace_declaration_nodes, 0),
    )?;
    node.define_method(
        "in_scope_namespace_nodes",
        method!(node_in_scope_namespace_nodes, 0),
    )?;
    node.define_method("uri", method!(node_uri, 0))?;
    node.define_method("value=", method!(node_set_text, 1))?;
    node.define_method("parent", method!(node_parent, 0))?;
    node.define_method("next_sibling", method!(node_next_sibling, 0))?;
    node.define_method("previous_sibling", method!(node_previous_sibling, 0))?;
    node.define_method("next_element", method!(node_next_element, 0))?;
    node.define_method("previous_element", method!(node_previous_element, 0))?;
    node.define_method("first_child", method!(node_first_child, 0))?;
    node.define_method("last_child", method!(node_last_child, 0))?;
    node.define_method("ancestors", method!(node_ancestors, 0))?;
    node.define_method("descendants", method!(node_descendants, 0))?;
    node.define_method("following_siblings", method!(node_following_siblings, 0))?;
    node.define_method("preceding_siblings", method!(node_preceding_siblings, 0))?;
    node.define_method("siblings", method!(node_siblings, 0))?;
    node.define_method("to_xml", method!(node_to_xml, -1))?;
    node.define_method("inner_xml", method!(node_inner_xml, 0))?;
    node.define_method("set_inner_xml", method!(node_set_inner_xml, 1))?;
    node.define_method("append_xml", method!(node_append_xml, 1))?;
    node.define_method("node_path", method!(node_path, 0))?;
    node.define_method("document", method!(node_document, 0))?;
    node.define_method("same_node?", method!(node_same_node, 1))?;
    node.define_method("==", method!(node_same_node, 1))?;
    node.define_method("eql?", method!(node_same_node, 1))?;
    node.define_method("hash", method!(node_hash, 0))?;
    node.define_method("identity_key", method!(node_identity_key, 0))?;
    node.define_method("source_span", method!(node_source_span_fn, 0))?;
    node.define_method("node_source_span", method!(node_source_span_fn, 0))?;
    node.define_method("node_span", method!(node_node_span_fn, 0))?;
    node.define_method("byte_offset", method!(node_byte_offset, 0))?;
    node.define_method("source_position", method!(node_source_position, 0))?;
    node.define_method("line_number", method!(node_line_number, 0))?;
    node.define_method("attribute_spans", method!(node_attribute_spans, 0))?;
    node.define_method("attribute_value_span", method!(node_attribute_value_span, 1))?;
    node.define_method("xpath", method!(node_xpath, -1))?;
    node.define_method("at_xpath", method!(node_at_xpath, -1))?;
    node.define_method("css", method!(node_css, 1))?;
    node.define_method("at_css", method!(node_at_css, 1))?;
    node.define_method("canonicalize", method!(node_canonicalize, -1))?;
    node.define_method("digest", method!(node_digest, -1))?;
    node.define_method("add_element", method!(node_add_element, -1))?;
    node.define_method("add_text", method!(node_add_text, 1))?;
    node.define_method("add_cdata", method!(node_add_cdata, 1))?;
    node.define_method("add_comment", method!(node_add_comment, 1))?;
    node.define_method(
        "add_processing_instruction",
        method!(node_add_processing_instruction, -1),
    )?;
    node.define_method("add_entity_reference", method!(node_add_entity_reference, 1))?;
    node.define_method("add_child", method!(node_add_child, 1))?;
    node.define_method(
        "add_previous_sibling",
        method!(node_add_previous_sibling, 1),
    )?;
    node.define_method("add_next_sibling", method!(node_add_next_sibling, 1))?;
    node.define_method("replace_children", method!(node_replace_children, 1))?;
    node.define_method("replace_with", method!(node_replace_with, 1))?;
    node.define_method("replace", method!(node_replace_with, 1))?;
    node.define_method("duplicate", method!(node_duplicate, 0))?;
    node.define_method("set_attribute", method!(node_set_attribute, 2))?;
    node.define_method("remove_attribute", method!(node_remove_attribute, 1))?;
    node.define_method("declare_namespace", method!(node_declare_namespace, -1))?;
    node.define_method("remove_namespace", method!(node_remove_namespace, 1))?;
    node.define_method("set_name", method!(node_set_name, 1))?;
    node.define_method("name=", method!(node_set_name, 1))?;
    node.define_method("set_text", method!(node_set_text, 1))?;
    node.define_method("set_content", method!(node_set_text, 1))?;
    node.define_method("remove", method!(node_remove, 0))?;
    node.define_method(
        "declaration_attribute",
        method!(declaration_attr, 1),
    )?;
    node.define_method(
        "set_declaration_attribute",
        method!(declaration_set_attr, 2),
    )?;
    node.define_method("doctype_name", method!(doctype_name, 0))?;
    node.define_method("doctype_external_id", method!(doctype_external_id, 0))?;
    node.define_method("doctype_system_id", method!(doctype_system_id, 0))?;
    node.define_method(
        "doctype_internal_subset",
        method!(doctype_internal_subset, 0),
    )?;
    node.define_method("to_s", method!(node_to_xml, -1))?;

    node_set.define_method("size", method!(nodeset_size, 0))?;
    node_set.define_method("length", method!(nodeset_size, 0))?;
    node_set.define_method("empty?", method!(nodeset_empty, 0))?;
    node_set.define_method("[]", method!(nodeset_index, 1))?;
    node_set.define_method("first", method!(nodeset_first, 0))?;
    node_set.define_method("last", method!(nodeset_last, 0))?;
    node_set.define_method("each", method!(nodeset_each, 0))?;
    node_set.define_method("to_a", method!(nodeset_to_a, 0))?;
    node_set.define_method("to_ary", method!(nodeset_to_ary, 0))?;
    node_set.include_module(ruby.module_enumerable())?;

    fragment.define_method("size", method!(fragment_size, 0))?;
    fragment.define_method("length", method!(fragment_size, 0))?;
    fragment.define_method("empty?", method!(fragment_empty, 0))?;
    fragment.define_method("to_xml", method!(fragment_to_xml, 0))?;
    fragment.define_method("nodes", method!(fragment_nodes, 0))?;
    fragment.define_method("node_to_xml", method!(fragment_node_to_xml, 1))?;
    fragment.include_module(ruby.module_enumerable())?;

    html_fragment.define_method("size", method!(html_fragment_size, 0))?;
    html_fragment.define_method("empty?", method!(html_fragment_empty, 0))?;
    html_fragment.define_method("to_html", method!(html_fragment_to_html, 0))?;
    html_fragment.define_method("children", method!(html_fragment_children, 0))?;
    html_fragment.define_method("nodes", method!(html_fragment_children, 0))?;

    features::init(ruby, &native)?;
    writer::init(ruby, &native)?;
    catalog::init(ruby, &native)?;
    schema::init(ruby, &native)?;
    formats::init(ruby, &native)?;
    sig::init(ruby, &native)?;
    xpath2::init(ruby, &native)?;
    encryption::init(ruby, &native)?;
    xslt::init(ruby, &native)?;
    typed_xslt::init(ruby, &native)?;
    xades::init(ruby, &native)?;

    Ok(())
}
