//! Direct bindings to the libleptris C entry points used by the native
//! engine: the fast parse/read faces and the XPath 1.0 evaluator.
//!
//! libleptris is linked by the `leptris` dependency of `moxml`; these
//! declarations mirror the public C headers (`leptris.h` / `leptris/dom/*.h`)
//! so the extension can retain one raw document for cached XPath evaluation
//! instead of reconstructing a DOM per call.

#![allow(non_camel_case_types)]
#![allow(dead_code)]

use std::os::raw::{c_char, c_int};

pub type LeptrisStatus = c_int;
pub const OK: c_int = 0;

#[repr(C)]
pub struct LeptrisDocument {
    _private: [u8; 0],
}
#[repr(C)]
pub struct LeptrisElement {
    _private: [u8; 0],
}
#[repr(C)]
pub struct LeptrisNode {
    _private: [u8; 0],
}
#[repr(C)]
pub struct LeptrisAttribute {
    _private: [u8; 0],
}
#[repr(C)]
pub struct LeptrisNamespace {
    _private: [u8; 0],
}
#[repr(C)]
pub struct LeptrisDoctype {
    _private: [u8; 0],
}
#[repr(C)]
pub struct LeptrisXPathResult {
    _private: [u8; 0],
}
#[repr(C)]
pub struct LeptrisXPathNsSet {
    _private: [u8; 0],
}

pub type LeptrisNodeRef = *mut LeptrisNode;

pub const NODE_TYPE_ELEMENT: c_int = 0;
pub const NODE_TYPE_TEXT: c_int = 1;
pub const NODE_TYPE_COMMENT: c_int = 2;
pub const NODE_TYPE_CDATA: c_int = 3;
pub const NODE_TYPE_PI: c_int = 4;
pub const NODE_TYPE_DOCTYPE: c_int = 5;
pub const NODE_TYPE_ATTRIBUTE: c_int = 6;
pub const NODE_TYPE_ENTITY_REF: c_int = 10;

pub const XPATH_NODESET: c_int = 0;
pub const XPATH_BOOLEAN: c_int = 1;
pub const XPATH_NUMBER: c_int = 2;
pub const XPATH_STRING: c_int = 3;

pub const XPATH_NODE_ELEMENT: c_int = 0;
pub const XPATH_NODE_ATTRIBUTE: c_int = 1;
pub const XPATH_NODE_TEXT: c_int = 2;
pub const XPATH_NODE_OTHER: c_int = 3;

extern "C" {
    pub fn leptris_parse_string(
        xml: *const c_char,
        length: usize,
        status: *mut LeptrisStatus,
    ) -> *mut LeptrisDocument;
    pub fn leptris_document_free(doc: *mut LeptrisDocument);
    pub fn leptris_document_first_child(doc: *mut LeptrisDocument) -> LeptrisNodeRef;
    pub fn leptris_document_internal_subset(doc: *mut LeptrisDocument) -> *mut LeptrisDoctype;
    pub fn leptris_document_version(doc: *mut LeptrisDocument) -> *const c_char;
    pub fn leptris_document_encoding(doc: *mut LeptrisDocument) -> *const c_char;
    pub fn leptris_document_standalone(doc: *mut LeptrisDocument) -> c_int;
    pub fn leptris_last_error() -> *const c_char;
    pub fn leptris_document_last_error(doc: *mut LeptrisDocument) -> *const c_char;

    pub fn leptris_node_get_type(node: LeptrisNodeRef) -> c_int;
    pub fn leptris_node_first_child(node: LeptrisNodeRef) -> LeptrisNodeRef;
    pub fn leptris_node_next_sibling(node: LeptrisNodeRef) -> LeptrisNodeRef;
    pub fn leptris_element_as_node(elem: *mut LeptrisElement) -> LeptrisNodeRef;
    pub fn leptris_node_as_element(node: LeptrisNodeRef) -> *mut LeptrisElement;

    pub fn leptris_element_expanded_name(
        elem: *mut LeptrisElement,
        local_name: *mut *const c_char,
        prefix: *mut *const c_char,
        namespace_uri: *mut *const c_char,
    );
    pub fn leptris_element_namespace_count(elem: *mut LeptrisElement) -> usize;
    pub fn leptris_element_namespace_decl_prefix(
        elem: *mut LeptrisElement,
        index: usize,
    ) -> *const c_char;
    pub fn leptris_element_namespace_decl_uri(
        elem: *mut LeptrisElement,
        index: usize,
    ) -> *const c_char;

    pub fn leptris_element_first_attribute(elem: *mut LeptrisElement) -> *mut LeptrisAttribute;
    pub fn leptris_attribute_next(attr: *mut LeptrisAttribute) -> *mut LeptrisAttribute;
    pub fn leptris_attribute_get_name(attr: *mut LeptrisAttribute) -> *const c_char;
    pub fn leptris_attribute_get_value(
        elem: *mut LeptrisElement,
        attr: *mut LeptrisAttribute,
    ) -> *const c_char;
    pub fn leptris_attribute_prefix(attr: *mut LeptrisAttribute) -> *const c_char;
    pub fn leptris_attribute_namespace_uri(attr: *mut LeptrisAttribute) -> *const c_char;

    pub fn leptris_text_node_get_content(node: LeptrisNodeRef) -> *mut c_char;
    pub fn leptris_comment_node_get_content(node: LeptrisNodeRef) -> *const c_char;
    pub fn leptris_cdata_node_get_content(node: LeptrisNodeRef) -> *const c_char;
    pub fn leptris_pi_node_get_target(node: LeptrisNodeRef) -> *const c_char;
    pub fn leptris_pi_node_get_data(node: LeptrisNodeRef) -> *const c_char;

    pub fn leptris_xpath_eval(
        doc: *mut LeptrisDocument,
        context: *mut LeptrisElement,
        expression: *const c_char,
    ) -> *mut LeptrisXPathResult;
    pub fn leptris_xpath_eval_ns(
        doc: *mut LeptrisDocument,
        context: *mut LeptrisElement,
        expression: *const c_char,
        ns: *mut LeptrisXPathNsSet,
    ) -> *mut LeptrisXPathResult;
    pub fn leptris_xpath_ns_set_new() -> *mut LeptrisXPathNsSet;
    pub fn leptris_xpath_ns_set_free(set: *mut LeptrisXPathNsSet);
    pub fn leptris_xpath_ns_set_add(
        set: *mut LeptrisXPathNsSet,
        prefix: *const c_char,
        uri: *const c_char,
    ) -> LeptrisStatus;
    pub fn leptris_xpath_result_type(result: *mut LeptrisXPathResult) -> c_int;
    pub fn leptris_xpath_result_count(result: *mut LeptrisXPathResult) -> usize;
    pub fn leptris_xpath_result_get_node(
        result: *mut LeptrisXPathResult,
        index: usize,
    ) -> LeptrisNodeRef;
    pub fn leptris_xpath_result_node_kind(result: *mut LeptrisXPathResult, index: usize) -> c_int;
    pub fn leptris_xpath_result_node_name(
        result: *mut LeptrisXPathResult,
        index: usize,
    ) -> *const c_char;
    pub fn leptris_xpath_result_node_value(
        result: *mut LeptrisXPathResult,
        index: usize,
    ) -> *const c_char;
    pub fn leptris_xpath_result_node_owner(
        result: *mut LeptrisXPathResult,
        index: usize,
    ) -> *mut LeptrisElement;
    pub fn leptris_xpath_result_boolean(result: *mut LeptrisXPathResult) -> c_int;
    pub fn leptris_xpath_result_number(result: *mut LeptrisXPathResult) -> f64;
    pub fn leptris_xpath_result_string(result: *mut LeptrisXPathResult) -> *mut c_char;
    pub fn leptris_xpath_result_free(result: *mut LeptrisXPathResult);
    pub fn leptris_free_string(s: *mut c_char);
}
