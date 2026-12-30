//! Raw libleptris DOM <-> moxml arena bridge.
//!
//! Parsing reads the C DOM once and fills the moxml arena (the processing
//! model's representation) through its public API; the same C DOM is kept
//! beside the arena so XPath evaluation reuses it instead of serializing and
//! re-parsing the document on every call. Any mutation clears the retained
//! C DOM; the next XPath call rebuilds it from the arena once.

use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::ptr;
use std::sync::Arc;

use moxml::document::{
    Document, Error as MoxmlError, NodeId, NodeKind, QName, Result as MoxmlResult,
    SerializeOptions, XML_NS,
};

use crate::ffi;

/// A retained raw libleptris document. The source buffer is kept alive
/// because the engine's node strings can alias it.
pub struct RawDocument {
    ptr: *mut ffi::LeptrisDocument,
    _xml: CString,
}

// Access is serialized by the pointer's owner: a RawDocument lives inside
// the per-document Mutex and is never touched from two threads at once.
unsafe impl Send for RawDocument {}

impl Drop for RawDocument {
    fn drop(&mut self) {
        if !self.ptr.is_null() {
            unsafe { ffi::leptris_document_free(self.ptr) };
        }
    }
}

/// Node class reported by an XPath nodeset entry.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum XPathNodeClass {
    Element,
    Attribute,
    Text,
    Other,
}

/// One XPath nodeset entry: an arena identity when the node belongs to the
/// document, or a synthesized attribute/namespace node carrying its owner
/// and captured name/value.
pub struct XPathEntry {
    pub class: XPathNodeClass,
    pub node: Option<NodeId>,
    pub owner: Option<NodeId>,
    pub name: Option<String>,
    pub value: Option<String>,
}

/// Result of one XPath evaluation.
pub enum XPathOutcome {
    Nodes(Vec<XPathEntry>),
    Boolean(bool),
    Number(f64),
    String(String),
}

impl RawDocument {
    fn as_ptr(&self) -> *mut ffi::LeptrisDocument {
        self.ptr
    }

    /// Borrows a NUL-terminated engine string for the lifetime of the
    /// document.
    unsafe fn str<'a>(&'a self, ptr: *const c_char) -> Option<&'a str> {
        if ptr.is_null() {
            return None;
        }
        CStr::from_ptr(ptr).to_str().ok()
    }

    unsafe fn string(&self, ptr: *const c_char) -> Option<String> {
        self.str(ptr).map(str::to_string)
    }

    unsafe fn error_message(&self) -> String {
        let ptr = ffi::leptris_document_last_error(self.ptr);
        if ptr.is_null() {
            let global = ffi::leptris_last_error();
            if global.is_null() {
                return "leptris parse failed".into();
            }
            return CStr::from_ptr(global).to_string_lossy().into_owned();
        }
        CStr::from_ptr(ptr).to_string_lossy().into_owned()
    }
}

/// Parses XML bytes with libleptris into the raw DOM. The moxml processing
/// model arena is materialized lazily from it via [`convert_raw`].
pub fn parse_raw_document(xml: &str, allow_doctype: bool) -> MoxmlResult<RawDocument> {
    if std::str::from_utf8(xml.as_bytes()).is_err() {
        return Err(MoxmlError::Encoding);
    }
    let cxml =
        CString::new(xml).map_err(|_| MoxmlError::InvalidContent("NUL in XML input".into()))?;
    let mut status: ffi::LeptrisStatus = 0;
    let ptr = unsafe { ffi::leptris_parse_string(cxml.as_ptr(), xml.len(), &mut status) };
    if ptr.is_null() || status != ffi::OK {
        return Err(MoxmlError::Malformed {
            at: 0,
            message: parse_error_message(),
        });
    }
    let raw = RawDocument { ptr, _xml: cxml };
    if !allow_doctype && !unsafe { ffi::leptris_document_internal_subset(raw.ptr) }.is_null() {
        return Err(MoxmlError::DoctypeForbidden);
    }
    Ok(raw)
}

/// Materializes the moxml arena from an already parsed raw DOM.
pub fn convert_raw(raw: &RawDocument, max_depth: usize) -> MoxmlResult<Document> {
    convert_document(raw, max_depth)
}

fn parse_error_message() -> String {
    let ptr = unsafe { ffi::leptris_last_error() };
    if ptr.is_null() {
        return "leptris parse failed".into();
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned()
}

/// Parses a serialized arena document for XPath evaluation (already free
/// of DOCTYPE because the serializer omits it).
pub fn parse_serialized(xml: &str) -> MoxmlResult<RawDocument> {
    let cxml =
        CString::new(xml).map_err(|_| MoxmlError::InvalidContent("NUL in XML input".into()))?;
    let mut status: ffi::LeptrisStatus = 0;
    let ptr = unsafe { ffi::leptris_parse_string(cxml.as_ptr(), xml.len(), &mut status) };
    if ptr.is_null() || status != ffi::OK {
        return Err(MoxmlError::Malformed {
            at: 0,
            message: parse_error_message(),
        });
    }
    Ok(RawDocument { ptr, _xml: cxml })
}

/// Matches the evaluation-context serialization moxml-rs uses.
pub fn xpath_serialize_options() -> SerializeOptions {
    SerializeOptions {
        xml_declaration: false,
        include_doctype: false,
        ..SerializeOptions::default()
    }
}

fn convert_document(raw: &RawDocument, max_depth: usize) -> MoxmlResult<Document> {
    let mut tops = Vec::new();
    let mut node = unsafe { ffi::leptris_document_first_child(raw.as_ptr()) };
    while !node.is_null() {
        let kind = unsafe { ffi::leptris_node_get_type(node) };
        if kind != ffi::NODE_TYPE_DOCTYPE {
            tops.push(node);
        }
        node = unsafe { ffi::leptris_node_next_sibling(node) };
    }
    let root_pos = tops
        .iter()
        .position(|n| unsafe { ffi::leptris_node_get_type(*n) } == ffi::NODE_TYPE_ELEMENT)
        .ok_or_else(|| MoxmlError::Malformed {
            at: 0,
            message: "document has no root element".into(),
        })?;
    let root_node = tops[root_pos];
    let root_elem = unsafe { ffi::leptris_node_as_element(root_node) };
    let root_qname = element_qname(raw, root_elem);

    let mut doc = Document::with_root(root_qname)?;
    apply_declaration(&mut doc, raw)?;
    let root_arena = doc.root();
    apply_namespaces(&mut doc, root_arena, root_elem, raw)?;
    apply_attributes(&mut doc, root_arena, root_elem, raw)?;

    for node in &tops[..root_pos] {
        match unsafe { ffi::leptris_node_get_type(*node) } {
            ffi::NODE_TYPE_COMMENT => {
                let text = unsafe { raw.str(ffi::leptris_comment_node_get_content(*node)) };
                doc.add_prolog_comment(text.unwrap_or(""))?;
            }
            ffi::NODE_TYPE_PI => {
                let target = unsafe { raw.str(ffi::leptris_pi_node_get_target(*node)) };
                let data = unsafe { raw.str(ffi::leptris_pi_node_get_data(*node)) };
                doc.add_prolog_pi(target.unwrap_or(""), data.unwrap_or(""))?;
            }
            _ => {}
        }
    }

    convert_children(&mut doc, root_arena, root_node, 1, max_depth, raw)?;

    for node in &tops[root_pos + 1..] {
        match unsafe { ffi::leptris_node_get_type(*node) } {
            ffi::NODE_TYPE_COMMENT => {
                let text = unsafe { raw.str(ffi::leptris_comment_node_get_content(*node)) };
                doc.add_epilog_comment(text.unwrap_or(""))?;
            }
            ffi::NODE_TYPE_PI => {
                let target = unsafe { raw.str(ffi::leptris_pi_node_get_target(*node)) };
                let data = unsafe { raw.str(ffi::leptris_pi_node_get_data(*node)) };
                doc.add_epilog_pi(target.unwrap_or(""), data.unwrap_or(""))?;
            }
            _ => {}
        }
    }
    Ok(doc)
}

fn apply_declaration(doc: &mut Document, raw: &RawDocument) -> MoxmlResult<()> {
    let version_ptr = unsafe { ffi::leptris_document_version(raw.as_ptr()) };
    if version_ptr.is_null() {
        return Ok(());
    }
    let version = unsafe { raw.str(version_ptr) }.unwrap_or("1.0");
    let encoding = unsafe { raw.str(ffi::leptris_document_encoding(raw.as_ptr())) };
    let standalone = match unsafe { ffi::leptris_document_standalone(raw.as_ptr()) } {
        0 => Some("no"),
        1 => Some("yes"),
        _ => None,
    };
    doc.create_declaration(version, encoding, standalone)?;
    Ok(())
}

fn element_qname(raw: &RawDocument, elem: *mut ffi::LeptrisElement) -> QName {
    let mut local: *const c_char = ptr::null();
    let mut prefix: *const c_char = ptr::null();
    let mut namespace: *const c_char = ptr::null();
    unsafe {
        ffi::leptris_element_expanded_name(elem, &mut local, &mut prefix, &mut namespace);
    }
    let local = unsafe { raw.str(local) }.unwrap_or("").to_string();
    let prefix = unsafe { raw.string(prefix) };
    let namespace = unsafe { raw.str(namespace) }
        .filter(|uri| !uri.is_empty())
        .map(Arc::<str>::from);
    QName {
        prefix,
        local,
        namespace,
    }
}

fn apply_namespaces(
    doc: &mut Document,
    id: NodeId,
    elem: *mut ffi::LeptrisElement,
    raw: &RawDocument,
) -> MoxmlResult<()> {
    let count = unsafe { ffi::leptris_element_namespace_count(elem) };
    for index in 0..count {
        let prefix = unsafe { raw.str(ffi::leptris_element_namespace_decl_prefix(elem, index)) };
        let uri =
            unsafe { raw.str(ffi::leptris_element_namespace_decl_uri(elem, index)) }.unwrap_or("");
        doc.declare_namespace(id, prefix, uri)?;
    }
    Ok(())
}

fn apply_attributes(
    doc: &mut Document,
    id: NodeId,
    elem: *mut ffi::LeptrisElement,
    raw: &RawDocument,
) -> MoxmlResult<()> {
    let mut attr = unsafe { ffi::leptris_element_first_attribute(elem) };
    while !attr.is_null() {
        let name = unsafe { raw.str(ffi::leptris_attribute_get_name(attr)) }.unwrap_or("");
        let value = unsafe { raw.str(ffi::leptris_attribute_get_value(elem, attr)) }.unwrap_or("");
        let qname = if name.contains(':') {
            let prefix = unsafe { raw.str(ffi::leptris_attribute_prefix(attr)) };
            let namespace = unsafe { raw.str(ffi::leptris_attribute_namespace_uri(attr)) }
                .filter(|uri| !uri.is_empty());
            let (prefix, local) = match prefix {
                Some(p) => (
                    Some(p),
                    name.strip_prefix(p)
                        .and_then(|rest| rest.strip_prefix(':'))
                        .unwrap_or(name),
                ),
                None => (None, name),
            };
            match (prefix, namespace) {
                (Some(p), Some(uri)) => QName::ns(Some(p), local, uri),
                (Some(p), None) => QName {
                    prefix: Some(p.to_string()),
                    local: local.to_string(),
                    namespace: None,
                },
                (None, _) => QName::local(local),
            }
        } else {
            QName::local(name)
        };
        doc.set_attribute(id, qname, value)?;
        attr = unsafe { ffi::leptris_attribute_next(attr) };
    }
    Ok(())
}

fn convert_children(
    doc: &mut Document,
    parent: NodeId,
    parent_raw: *mut ffi::LeptrisNode,
    level: usize,
    max_depth: usize,
    raw: &RawDocument,
) -> MoxmlResult<()> {
    let mut child = unsafe { ffi::leptris_node_first_child(parent_raw) };
    while !child.is_null() {
        match unsafe { ffi::leptris_node_get_type(child) } {
            ffi::NODE_TYPE_ELEMENT => {
                if level >= max_depth {
                    return Err(MoxmlError::DepthLimit);
                }
                let elem = unsafe { ffi::leptris_node_as_element(child) };
                let id = doc.append_element(parent, element_qname(raw, elem))?;
                apply_namespaces(doc, id, elem, raw)?;
                apply_attributes(doc, id, elem, raw)?;
                convert_children(doc, id, child, level + 1, max_depth, raw)?;
            }
            ffi::NODE_TYPE_TEXT => {
                let text =
                    unsafe { raw.str(ffi::leptris_text_node_get_content(child) as *const c_char) }
                        .unwrap_or("");
                doc.append_text(parent, text)?;
            }
            ffi::NODE_TYPE_CDATA => {
                let text =
                    unsafe { raw.str(ffi::leptris_cdata_node_get_content(child)) }.unwrap_or("");
                doc.append_cdata(parent, text)?;
            }
            ffi::NODE_TYPE_COMMENT => {
                let text =
                    unsafe { raw.str(ffi::leptris_comment_node_get_content(child)) }.unwrap_or("");
                doc.append_comment(parent, text)?;
            }
            ffi::NODE_TYPE_PI => {
                let target =
                    unsafe { raw.str(ffi::leptris_pi_node_get_target(child)) }.unwrap_or("");
                let data = unsafe { raw.str(ffi::leptris_pi_node_get_data(child)) }.unwrap_or("");
                doc.append_processing_instruction(parent, target, data)?;
            }
            _ => {}
        }
        child = unsafe { ffi::leptris_node_next_sibling(child) };
    }
    Ok(())
}

/// Builds the raw-node-address -> arena-NodeId map for a retained raw
/// document by walking both trees together. Serialization coalesces
/// adjacent arena text nodes (for example, `add_text` after parsed text)
/// into one raw text node, so consecutive arena text siblings map to the
/// raw text node that represents their concatenation.
pub fn build_xpath_map(doc: &Document, raw: &RawDocument) -> MoxmlResult<HashMap<usize, NodeId>> {
    let mut raw_top = Vec::new();
    let mut node = unsafe { ffi::leptris_document_first_child(raw.as_ptr()) };
    while !node.is_null() {
        if unsafe { ffi::leptris_node_get_type(node) } != ffi::NODE_TYPE_DOCTYPE {
            raw_top.push(node);
        }
        node = unsafe { ffi::leptris_node_next_sibling(node) };
    }
    let mut arena_top = Vec::with_capacity(doc.prolog().len() + 1 + doc.epilog().len());
    arena_top.extend_from_slice(doc.prolog());
    arena_top.push(doc.root());
    arena_top.extend_from_slice(doc.epilog());
    let mut map = HashMap::with_capacity(raw_top.len());
    align_nodes(doc, &raw_top, &arena_top, &mut map)?;
    Ok(map)
}

fn raw_children(node: ffi::LeptrisNodeRef) -> Vec<ffi::LeptrisNodeRef> {
    let mut children = Vec::new();
    let mut child = unsafe { ffi::leptris_node_first_child(node) };
    while !child.is_null() {
        children.push(child);
        child = unsafe { ffi::leptris_node_next_sibling(child) };
    }
    children
}

fn raw_kind(node: ffi::LeptrisNodeRef) -> i32 {
    unsafe { ffi::leptris_node_get_type(node) }
}

fn align_nodes(
    doc: &Document,
    raw_nodes: &[ffi::LeptrisNodeRef],
    arena_ids: &[NodeId],
    map: &mut HashMap<usize, NodeId>,
) -> MoxmlResult<()> {
    let mut ri = 0;
    let mut ai = 0;
    while ri < raw_nodes.len() && ai < arena_ids.len() {
        let rk = raw_kind(raw_nodes[ri]);
        let ak = arena_log_type(doc, arena_ids[ai]);
        if rk == ak {
            map.insert(raw_nodes[ri] as usize, arena_ids[ai]);
            if rk == ffi::NODE_TYPE_ELEMENT {
                let raw_kids = raw_children(raw_nodes[ri]);
                let arena_kids = doc.child_ids(arena_ids[ai])?;
                align_nodes(doc, &raw_kids, &arena_kids, map)?;
            }
            ri += 1;
            if rk == ffi::NODE_TYPE_TEXT {
                let next_raw_text =
                    ri < raw_nodes.len() && raw_kind(raw_nodes[ri]) == ffi::NODE_TYPE_TEXT;
                if !next_raw_text {
                    while ai + 1 < arena_ids.len()
                        && arena_log_type(doc, arena_ids[ai + 1]) == ffi::NODE_TYPE_TEXT
                    {
                        ai += 1;
                    }
                }
            }
            ai += 1;
            continue;
        }
        if ak == ffi::NODE_TYPE_TEXT {
            ai += 1;
            continue;
        }
        if rk == ffi::NODE_TYPE_TEXT {
            ri += 1;
            continue;
        }
        if ai + 1 < arena_ids.len() && rk == arena_log_type(doc, arena_ids[ai + 1]) {
            ai += 1;
            continue;
        }
        if ri + 1 < raw_nodes.len() && raw_kind(raw_nodes[ri + 1]) == ak {
            ri += 1;
            continue;
        }
        ri += 1;
        ai += 1;
    }
    Ok(())
}

fn arena_log_type(doc: &Document, id: NodeId) -> i32 {
    match doc.node_kind(id) {
        Ok(NodeKind::Element) => ffi::NODE_TYPE_ELEMENT,
        Ok(NodeKind::Text) => ffi::NODE_TYPE_TEXT,
        Ok(NodeKind::Comment) => ffi::NODE_TYPE_COMMENT,
        Ok(NodeKind::CData) => ffi::NODE_TYPE_CDATA,
        Ok(NodeKind::ProcessingInstruction) => ffi::NODE_TYPE_PI,
        Ok(NodeKind::EntityReference) => ffi::NODE_TYPE_ENTITY_REF,
        Err(_) => -1,
    }
}

/// Evaluates an XPath 1.0 expression against the retained raw DOM and maps
/// result nodes back to arena identities.
pub fn eval_xpath(
    raw: &RawDocument,
    map: &HashMap<usize, NodeId>,
    expression: &str,
    namespaces: &HashMap<String, String>,
) -> MoxmlResult<XPathOutcome> {
    if expression.trim().is_empty() {
        return Err(MoxmlError::XPath("empty expression".into()));
    }
    let expr =
        CString::new(expression).map_err(|_| MoxmlError::XPath("NUL in expression".into()))?;
    let ns_set = if namespaces.is_empty() {
        ptr::null_mut()
    } else {
        let set = unsafe { ffi::leptris_xpath_ns_set_new() };
        if set.is_null() {
            return Err(MoxmlError::XPath("failed to allocate namespace set".into()));
        }
        for (prefix, uri) in namespaces {
            let p = match CString::new(prefix.as_str()) {
                Ok(p) => p,
                Err(_) => {
                    unsafe { ffi::leptris_xpath_ns_set_free(set) };
                    return Err(MoxmlError::XPath("NUL in namespace prefix".into()));
                }
            };
            let u = match CString::new(uri.as_str()) {
                Ok(u) => u,
                Err(_) => {
                    unsafe { ffi::leptris_xpath_ns_set_free(set) };
                    return Err(MoxmlError::XPath("NUL in namespace URI".into()));
                }
            };
            let status = unsafe { ffi::leptris_xpath_ns_set_add(set, p.as_ptr(), u.as_ptr()) };
            if status != ffi::OK {
                unsafe { ffi::leptris_xpath_ns_set_free(set) };
                return Err(MoxmlError::XPath(format!(
                    "invalid namespace binding {prefix}={uri}"
                )));
            }
        }
        set
    };
    let result = unsafe {
        if ns_set.is_null() {
            ffi::leptris_xpath_eval(raw.as_ptr(), ptr::null_mut(), expr.as_ptr())
        } else {
            ffi::leptris_xpath_eval_ns(raw.as_ptr(), ptr::null_mut(), expr.as_ptr(), ns_set)
        }
    };
    if !ns_set.is_null() {
        unsafe { ffi::leptris_xpath_ns_set_free(ns_set) };
    }
    if result.is_null() {
        return Err(MoxmlError::XPath(xpath_error_message(raw)));
    }
    let value = unsafe { read_result(raw, map, result) };
    unsafe { ffi::leptris_xpath_result_free(result) };
    value
}

fn xpath_error_message(raw: &RawDocument) -> String {
    let ptr = unsafe { ffi::leptris_last_error() };
    let message = if ptr.is_null() {
        unsafe { raw.error_message() }
    } else {
        unsafe { CStr::from_ptr(ptr) }
            .to_string_lossy()
            .into_owned()
    };
    if message.is_empty() {
        "XPath evaluation failed".into()
    } else {
        message
    }
}

unsafe fn read_result(
    raw: &RawDocument,
    map: &HashMap<usize, NodeId>,
    result: *mut ffi::LeptrisXPathResult,
) -> MoxmlResult<XPathOutcome> {
    let kind = unsafe { ffi::leptris_xpath_result_type(result) };
    Ok(match kind {
        ffi::XPATH_NODESET => {
            let count = unsafe { ffi::leptris_xpath_result_count(result) };
            let mut entries = Vec::with_capacity(count);
            for index in 0..count {
                let raw_kind = unsafe { ffi::leptris_xpath_result_node_kind(result, index) };
                let class = match raw_kind {
                    ffi::XPATH_NODE_ELEMENT => XPathNodeClass::Element,
                    ffi::XPATH_NODE_ATTRIBUTE => XPathNodeClass::Attribute,
                    ffi::XPATH_NODE_TEXT => XPathNodeClass::Text,
                    _ => XPathNodeClass::Other,
                };
                let node_ptr = unsafe { ffi::leptris_xpath_result_get_node(result, index) };
                let owner_elem = unsafe { ffi::leptris_xpath_result_node_owner(result, index) };
                let owner = if owner_elem.is_null() {
                    None
                } else {
                    let owner_node = unsafe { ffi::leptris_element_as_node(owner_elem) };
                    map.get(&(owner_node as usize)).copied()
                };
                let node = if node_ptr.is_null() {
                    None
                } else {
                    map.get(&(node_ptr as usize)).copied()
                };
                // Arena nodes answer name/text from the arena later; only
                // synthesized nodes need their captured name/value now.
                let (name, value) = if node.is_some() {
                    (None, None)
                } else {
                    (
                        unsafe { raw.string(ffi::leptris_xpath_result_node_name(result, index)) },
                        unsafe { raw.string(ffi::leptris_xpath_result_node_value(result, index)) },
                    )
                };
                entries.push(XPathEntry {
                    class,
                    node,
                    owner,
                    name,
                    value,
                });
            }
            XPathOutcome::Nodes(entries)
        }
        ffi::XPATH_BOOLEAN => {
            XPathOutcome::Boolean(unsafe { ffi::leptris_xpath_result_boolean(result) } != 0)
        }
        ffi::XPATH_NUMBER => {
            XPathOutcome::Number(unsafe { ffi::leptris_xpath_result_number(result) })
        }
        ffi::XPATH_STRING => {
            let ptr = unsafe { ffi::leptris_xpath_result_string(result) };
            let text = unsafe { raw.string(ptr) }.unwrap_or_default();
            if !ptr.is_null() {
                unsafe { ffi::leptris_free_string(ptr) };
            }
            XPathOutcome::String(text)
        }
        _ => return Err(MoxmlError::XPath("unknown XPath result type".into())),
    })
}

// Keep the XML namespace constant referenced for clarity when comparing
// namespace declarations; the parser enforces the same reserved binding.
#[allow(dead_code)]
const _XML_NS: &str = XML_NS;
