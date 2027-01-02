//! Core feature faces beyond the DOM: C14N options, document child
//! listing, capabilities, engine registry, formatter, SAX, streaming
//! reader/iterparse, and the ElementSpec builder.

use std::sync::Arc;

use magnus::scan_args::scan_args;
use magnus::{
    function, prelude::*, Error, RArray, RHash, Ruby, TryConvert, Value,
};
use moxml::document::{ContentRow, Document, ElementSpec, NodeId, QName, Result as MoxmlResult};

use crate::convert::{self, Opts};
use crate::{
    arena_handle, eval_state_xpath, fast_document, fast_node, lock_doc, moxml_error,
    native_error, parse_error, xpath_value_to_ruby, NodeHandle, NodeRef, NodeSetHandle,
    NodeSetItems,
};

fn parse_opts_kw(ruby: &Ruby, args: &[Value]) -> Result<Opts, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    Opts::from_ruby(ruby, args.keywords)
}

// ---- C14N document faces ------------------------------------------------

pub(crate) fn document_canonicalize_exclusive(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let opts = parse_opts_kw(ruby, args)?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let options = moxml::c14n::ExclusiveOptions {
        with_comments: opts.bool("with_comments", false)?,
        inclusive_namespaces: opts.string_list("inclusive_namespaces")?,
    };
    let state = lock_doc(&rb_self.inner);
    state
        .doc
        .canonicalize_exclusive_with(&options)
        .map_err(|error| moxml_error(ruby, error))
}

fn c14n_algorithm(ruby: &Ruby, name: &str) -> Result<moxml::c14n_extra::C14nAlgorithm, Error> {
    use moxml::c14n_extra::C14nAlgorithm;
    match name {
        "inclusive10" | "inclusive_1_0" | "c14n" | "c14n10" => Ok(C14nAlgorithm::Inclusive10),
        "inclusive11" | "inclusive_1_1" | "c14n11" => Ok(C14nAlgorithm::Inclusive11),
        "exclusive10" | "exclusive" | "exc_c14n" => Ok(C14nAlgorithm::Exclusive10),
        other => Err(Error::new(
            ruby.exception_arg_error(),
            format!(
                "algorithm must be :inclusive10, :inclusive11 or :exclusive10 (got {other:?})"
            ),
        )),
    }
}

fn c14n_opts(ruby: &Ruby, opts: &Opts) -> Result<moxml::c14n_extra::C14nOptions, Error> {
    Ok(moxml::c14n_extra::C14nOptions {
        with_comments: opts.bool("with_comments", false)?,
        algorithm: c14n_algorithm(ruby, &opts.string("algorithm", "inclusive10")?)?,
        inclusive_namespaces: opts.string_list("inclusive_namespaces")?,
    })
}

pub(crate) fn document_canonicalize_with_algorithm(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let opts = parse_opts_kw(ruby, args)?;
    let c14n = c14n_opts(ruby, &opts)?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    moxml::c14n_extra::canonicalize_with_algorithm(&state.doc, &c14n)
        .map_err(|error| moxml_error(ruby, error))
}

pub(crate) fn document_canonicalize_subset(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (xpath,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let c14n = c14n_opts(ruby, &opts)?;
    let subset = moxml::c14n_extra::SubsetOptions {
        with_comments: c14n.with_comments,
        algorithm: c14n.algorithm,
        inclusive_namespaces: c14n.inclusive_namespaces,
    };
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    match opts.get("from") {
        Some(value) => {
            let node = fast_node(ruby, value)?;
            let id = match &node.inner {
                NodeRef::Arena(id) => *id,
                _ => {
                    return Err(native_error(
                        ruby,
                        "canonicalize_subset from: requires a document node",
                    ))
                }
            };
            moxml::c14n_extra::canonicalize_subset_from_node(&state.doc, id, &xpath, &subset)
                .map_err(|error| moxml_error(ruby, error))
        }
        None => state
            .doc
            .canonicalize_subset(&xpath, &subset)
            .map_err(|error| moxml_error(ruby, error)),
    }
}

pub(crate) fn document_equivalent_to(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<bool, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (other_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let c14n = c14n_opts(ruby, &opts)?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let other = fast_document(ruby, other_value)?;
    let left = lock_doc(&rb_self.inner);
    let right = lock_doc(&other.inner);
    moxml::c14n_extra::equivalent_with_algorithm(&left.doc, &right.doc, &c14n)
        .map_err(|error| moxml_error(ruby, error))
}

// ---- document children / misc ------------------------------------------

pub(crate) fn document_children(
    ruby: &Ruby,
    rb_self_value: Value,
) -> Result<NodeSetHandle, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    if state.empty {
        return Ok(NodeSetHandle {
            doc: Arc::clone(&rb_self.inner),
            items: NodeSetItems::Arena(Vec::new()),
        });
    }
    let mut refs: Vec<NodeRef> = Vec::new();
    for id in state.doc.prolog() {
        refs.push(NodeRef::Arena(*id));
    }
    if let Some(doctype) = state.doc.doctype() {
        refs.push(NodeRef::Doctype(Arc::new(parking_lot::Mutex::new(
            doctype.clone(),
        ))));
    }
    refs.push(NodeRef::Arena(state.doc.root()));
    for id in state.doc.epilog() {
        refs.push(NodeRef::Arena(*id));
    }
    drop(state);
    Ok(NodeSetHandle {
        doc: Arc::clone(&rb_self.inner),
        items: NodeSetItems::Refs(refs),
    })
}

pub(crate) fn document_node_type(ruby: &Ruby, _rb_self_value: Value) -> Result<magnus::Symbol, Error> {
    Ok(ruby.to_symbol("document"))
}

pub(crate) fn document_text(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    if state.empty {
        return Ok(String::new());
    }
    state
        .doc
        .content(state.doc.root())
        .map_err(|error| moxml_error(ruby, error))
}

pub(crate) fn document_node_count(ruby: &Ruby, rb_self_value: Value) -> Result<usize, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    if state.empty {
        return Ok(0);
    }
    let mut count = 1 + state.doc.prolog().len() + state.doc.epilog().len();
    let mut stack = vec![state.doc.root()];
    while let Some(id) = stack.pop() {
        if let Ok(children) = state.doc.child_ids(id) {
            count += children.len();
            stack.extend(children);
        }
    }
    Ok(count)
}

pub(crate) fn document_source_position(
    ruby: &Ruby,
    rb_self_value: Value,
    offset: usize,
) -> Result<Value, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    let Some(source) = state.source.as_deref() else {
        return Ok(ruby.qnil().as_value());
    };
    let (line, column) = moxml::document::line_column(source, offset);
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("line"), line)?;
    hash.aset(ruby.to_symbol("column"), column)?;
    Ok(hash.as_value())
}

pub(crate) fn document_source_line_column(
    ruby: &Ruby,
    rb_self_value: Value,
    offset: usize,
) -> Result<Option<(usize, usize)>, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    let Some(source) = state.source.as_deref() else {
        return Ok(None);
    };
    Ok(Some(moxml::document::line_column(source, offset)))
}

pub(crate) fn document_element_rows(
    ruby: &Ruby,
    rb_self_value: Value,
) -> Result<RArray, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let state = lock_doc(&rb_self.inner);
    let array = ruby.ary_new();
    if state.empty {
        return Ok(array);
    }
    for row in state.doc.element_rows() {
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("ordinal"), row.ordinal)?;
        hash.aset(ruby.to_symbol("parent"), row.parent.map(|p| p as i64))?;
        hash.aset(ruby.to_symbol("depth"), row.depth)?;
        hash.aset(ruby.to_symbol("name"), row.name.local.as_str())?;
        hash.aset(ruby.to_symbol("qualified_name"), row.name.qualified())?;
        hash.aset(ruby.to_symbol("namespace"), row.name.namespace.as_deref())?;
        let attrs = ruby.ary_new_capa(row.attributes.len());
        for attr in &row.attributes {
            let pair = ruby.ary_new_capa(2);
            pair.push(attr.name.qualified())?;
            pair.push(attr.value.as_str())?;
            attrs.push(pair)?;
        }
        hash.aset(ruby.to_symbol("attributes"), attrs)?;
        let namespaces = ruby.ary_new_capa(row.namespaces.len());
        for decl in &row.namespaces {
            let pair = ruby.ary_new_capa(2);
            pair.push(decl.prefix.as_deref())?;
            pair.push(decl.uri.as_str())?;
            namespaces.push(pair)?;
        }
        hash.aset(ruby.to_symbol("namespaces"), namespaces)?;
        let content = ruby.ary_new_capa(row.content.len());
        for item in &row.content {
            let entry = ruby.hash_new();
            match item {
                ContentRow::Text(text) => {
                    entry.aset(ruby.to_symbol("kind"), "text")?;
                    entry.aset(ruby.to_symbol("text"), text.as_str())?;
                }
                ContentRow::CData(text) => {
                    entry.aset(ruby.to_symbol("kind"), "cdata")?;
                    entry.aset(ruby.to_symbol("text"), text.as_str())?;
                }
                ContentRow::Comment(text) => {
                    entry.aset(ruby.to_symbol("kind"), "comment")?;
                    entry.aset(ruby.to_symbol("text"), text.as_str())?;
                }
                ContentRow::ProcessingInstruction { target, data } => {
                    entry.aset(ruby.to_symbol("kind"), "processing_instruction")?;
                    entry.aset(ruby.to_symbol("target"), target.as_str())?;
                    entry.aset(ruby.to_symbol("data"), data.as_str())?;
                }
                ContentRow::EntityReference(name) => {
                    entry.aset(ruby.to_symbol("kind"), "entity_reference")?;
                    entry.aset(ruby.to_symbol("name"), name.as_str())?;
                }
                ContentRow::Element(ordinal) => {
                    entry.aset(ruby.to_symbol("kind"), "element")?;
                    entry.aset(ruby.to_symbol("ordinal"), *ordinal)?;
                }
            }
            content.push(entry)?;
        }
        hash.aset(ruby.to_symbol("content"), content)?;
        match &row.span {
            Some(span) => hash.aset(ruby.to_symbol("span"), convert::range_hash(ruby, span.start, span.end))?,
            None => hash.aset(ruby.to_symbol("span"), ruby.qnil())?,
        }
        array.push(hash)?;
    }
    Ok(array)
}

pub(crate) fn document_free(ruby: &Ruby, _rb_self_value: Value) -> Result<Value, Error> {
    Ok(ruby.qnil().as_value())
}

pub(crate) fn document_xpath_from(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<Value, Error> {
    let args = scan_args::<(Value, String), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (node_value, expression): (Value, String) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let namespaces = convert::parse_namespaces(namespaces)?;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let variables = crate::xpath_variables_from_ruby(ruby, opts.get("variables"))?;
    let functions = crate::extension_functions_from_ruby(ruby, opts.get("functions"))?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let node = fast_node(ruby, node_value)?;
    let context = crate::node_arena_context(node);
    let value = {
        let state = lock_doc(&rb_self.inner);
        eval_state_xpath(&state, context, &expression, &namespaces, &variables, &functions)
    }
    .map_err(|error| moxml_error(ruby, error))?;
    xpath_value_to_ruby(ruby, &rb_self.inner, value)
}

pub(crate) fn document_xpath_elements(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<NodeSetHandle, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (expression,): (String,) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let namespaces = convert::parse_namespaces(namespaces)?;
    let rb_self = fast_document(ruby, rb_self_value)?;
    let ids = {
        let state = lock_doc(&rb_self.inner);
        state
            .doc
            .xpath_elements(&expression, &namespaces)
            .map_err(|error| moxml_error(ruby, error))?
    };
    Ok(NodeSetHandle {
        doc: Arc::clone(&rb_self.inner),
        items: NodeSetItems::Arena(ids),
    })
}

// ---- document node creation ---------------------------------------------

fn created_node(
    ruby: &Ruby,
    rb_self_value: Value,
    create: impl FnOnce(&mut Document) -> MoxmlResult<NodeId>,
) -> Result<NodeHandle, Error> {
    let rb_self = fast_document(ruby, rb_self_value)?;
    let id = {
        let mut state = lock_doc(&rb_self.inner);
        create(&mut state.doc).map_err(|error| moxml_error(ruby, error))?
    };
    Ok(arena_handle(&rb_self.inner, id))
}

pub(crate) fn document_create_text(
    ruby: &Ruby,
    rb_self_value: Value,
    content: String,
) -> Result<NodeHandle, Error> {
    created_node(ruby, rb_self_value, |doc| doc.create_text(&content))
}

pub(crate) fn document_create_cdata(
    ruby: &Ruby,
    rb_self_value: Value,
    content: String,
) -> Result<NodeHandle, Error> {
    created_node(ruby, rb_self_value, |doc| doc.create_cdata(&content))
}

pub(crate) fn document_create_comment(
    ruby: &Ruby,
    rb_self_value: Value,
    content: String,
) -> Result<NodeHandle, Error> {
    created_node(ruby, rb_self_value, |doc| doc.create_comment(&content))
}

pub(crate) fn document_create_pi(
    ruby: &Ruby,
    rb_self_value: Value,
    target: String,
    data: Option<String>,
) -> Result<NodeHandle, Error> {
    let data = data.unwrap_or_default();
    created_node(ruby, rb_self_value, |doc| {
        doc.create_processing_instruction(&target, &data)
    })
}

pub(crate) fn document_create_entity_reference(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<NodeHandle, Error> {
    created_node(ruby, rb_self_value, |doc| doc.create_entity_reference(&name))
}

// ---- capabilities / engine registry -------------------------------------

fn native_capabilities(ruby: &Ruby) -> Result<RHash, Error> {
    let hash = ruby.hash_new_capa(24);
    for (key, value) in moxml::capabilities::capabilities() {
        hash.aset(ruby.to_symbol(key), value)?;
    }
    Ok(hash)
}

fn native_engine_report_json() -> String {
    moxml::engines().to_json()
}

fn native_engine_report(ruby: &Ruby) -> Result<Value, Error> {
    let json = moxml::engines().to_json();
    let parsed: serde_json::Value = serde_json::from_str(&json).map_err(|error| {
        Error::new(
            ruby.exception_runtime_error(),
            format!("engine report JSON is malformed: {error}"),
        )
    })?;
    convert::serde_json_to_ruby(ruby, &parsed)
}

// ---- Formatter -----------------------------------------------------------

fn formatter_options(_ruby: &Ruby, opts: &Opts) -> Result<moxml::formatter::Options, Error> {
    Ok(moxml::formatter::Options {
        indent: opts.opt_usize("indent")?.unwrap_or(2),
        attribute_wrap: opts.bool("attribute_wrap", false)?,
        sort_attributes: opts.bool("sort_attributes", false)?,
        preserve_whitespace: opts.bool("preserve_whitespace", false)?,
    })
}

fn formatter_format(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (xml,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = formatter_options(ruby, &opts)?;
    moxml::formatter::format_str(&xml, &options).map_err(|error| moxml_error(ruby, error))
}

fn formatter_format_document(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (doc_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = formatter_options(ruby, &opts)?;
    let rb_self = fast_document(ruby, doc_value)?;
    let state = lock_doc(&rb_self.inner);
    moxml::formatter::format_document(&state.doc, &options)
        .map_err(|error| moxml_error(ruby, error))
}

// ---- SAX -----------------------------------------------------------------

fn sax_events(ruby: &Ruby, xml: String) -> Result<RArray, Error> {
    let events = moxml::sax::parse_events(xml.as_bytes())
        .map_err(|error| parse_error(ruby, error))?;
    let array = ruby.ary_new_capa(events.len());
    for event in events {
        let hash = ruby.hash_new();
        match event {
            moxml::sax::SaxEvent::StartDocument => {
                hash.aset(ruby.to_symbol("type"), "start_document")?;
            }
            moxml::sax::SaxEvent::EndDocument => {
                hash.aset(ruby.to_symbol("type"), "end_document")?;
            }
            moxml::sax::SaxEvent::StartElement {
                name,
                attributes,
                namespaces,
            } => {
                hash.aset(ruby.to_symbol("type"), "start_element")?;
                hash.aset(ruby.to_symbol("name"), name)?;
                let attrs = ruby.hash_new_capa(attributes.len());
                for (key, value) in attributes {
                    attrs.aset(key, value)?;
                }
                hash.aset(ruby.to_symbol("attributes"), attrs)?;
                let ns = ruby.hash_new_capa(namespaces.len());
                for binding in namespaces {
                    ns.aset(binding.prefix.as_deref().unwrap_or(""), binding.uri.as_str())?;
                }
                hash.aset(ruby.to_symbol("namespaces"), ns)?;
            }
            moxml::sax::SaxEvent::EndElement(name) => {
                hash.aset(ruby.to_symbol("type"), "end_element")?;
                hash.aset(ruby.to_symbol("name"), name)?;
            }
            moxml::sax::SaxEvent::Characters(text) => {
                hash.aset(ruby.to_symbol("type"), "characters")?;
                hash.aset(ruby.to_symbol("text"), text)?;
            }
            moxml::sax::SaxEvent::CData(text) => {
                hash.aset(ruby.to_symbol("type"), "cdata")?;
                hash.aset(ruby.to_symbol("text"), text)?;
            }
            moxml::sax::SaxEvent::Comment(text) => {
                hash.aset(ruby.to_symbol("type"), "comment")?;
                hash.aset(ruby.to_symbol("text"), text)?;
            }
            moxml::sax::SaxEvent::ProcessingInstruction { target, data } => {
                hash.aset(ruby.to_symbol("type"), "processing_instruction")?;
                hash.aset(ruby.to_symbol("target"), target)?;
                hash.aset(ruby.to_symbol("data"), data)?;
            }
            moxml::sax::SaxEvent::StartPrefixMapping { prefix, uri } => {
                hash.aset(ruby.to_symbol("type"), "start_prefix_mapping")?;
                hash.aset(ruby.to_symbol("prefix"), prefix)?;
                hash.aset(ruby.to_symbol("uri"), uri)?;
            }
            moxml::sax::SaxEvent::EndPrefixMapping(prefix) => {
                hash.aset(ruby.to_symbol("type"), "end_prefix_mapping")?;
                hash.aset(ruby.to_symbol("prefix"), prefix)?;
            }
        }
        array.push(hash)?;
    }
    Ok(array)
}

// ---- pull Reader / iterparse ---------------------------------------------

fn reader_events(ruby: &Ruby, xml: String) -> Result<RArray, Error> {
    let mut reader =
        moxml::reader::Reader::new(xml.as_bytes()).map_err(|error| parse_error(ruby, error))?;
    let array = ruby.ary_new();
    while reader.read() {
        let Some(node_type) = reader.node_type() else {
            break;
        };
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("node_type"), node_type)?;
        hash.aset(ruby.to_symbol("name"), reader.name())?;
        hash.aset(ruby.to_symbol("value"), reader.value())?;
        hash.aset(ruby.to_symbol("depth"), reader.node_depth())?;
        hash.aset(ruby.to_symbol("empty_element"), reader.empty_element())?;
        let attrs = ruby.hash_new();
        for (key, value) in reader.attribute_pairs() {
            attrs.aset(key, value)?;
        }
        hash.aset(ruby.to_symbol("attributes"), attrs)?;
        array.push(hash)?;
    }
    Ok(array)
}

fn iterparse_collect(
    ruby: &Ruby,
    args: &[Value],
) -> Result<RArray, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (xml,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let mode = match opts.string("mode", "top_level")?.as_str() {
        "top_level" | "top-level" => moxml::reader::IterparseMode::TopLevel,
        "full_document" | "full-document" => moxml::reader::IterparseMode::FullDocument,
        other => {
            return Err(Error::new(
                ruby.exception_arg_error(),
                format!("mode must be :top_level or :full_document (got {other:?})"),
            ))
        }
    };
    let items = moxml::reader::iterparse_collect(xml.as_bytes(), mode)
        .map_err(|error| parse_error(ruby, error))?;
    let array = ruby.ary_new_capa(items.len());
    for item in items {
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("name"), item.name)?;
        hash.aset(ruby.to_symbol("qname"), item.qname)?;
        hash.aset(ruby.to_symbol("depth"), item.depth)?;
        hash.aset(ruby.to_symbol("xml"), item.outer_xml)?;
        array.push(hash)?;
    }
    Ok(array)
}

// ---- Builder (ElementSpec) ------------------------------------------------

fn element_spec_from_value(
    ruby: &Ruby,
    value: Value,
    depth: usize,
    scope: &std::collections::HashMap<String, String>,
) -> Result<ElementSpec, Error> {
    if depth > 1024 {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "builder spec nesting exceeds 1024 levels",
        ));
    }
    if let Some(name) = magnus::RString::from_value(value) {
        let name: String = String::try_convert(name.as_value())?;
        let (prefix, local) = match name.split_once(':') {
            Some((p, l)) => (Some(p.to_string()), l.to_string()),
            None => (None, name.clone()),
        };
        let qname = match &prefix {
            Some(p) => match scope.get(p) {
                Some(uri) => QName::ns(Some(p), &local, uri),
                None => QName {
                    prefix: Some(p.clone()),
                    local,
                    namespace: None,
                },
            },
            None => match scope.get("").filter(|uri| !uri.is_empty()) {
                Some(uri) => QName::ns(None, &local, uri),
                None => QName::local(&local),
            },
        };
        let mut spec = ElementSpec::new(qname);
        if let Some(default) = scope.get("").filter(|uri| !uri.is_empty()) {
            if prefix.is_none() {
                spec = spec.declare(None, default);
            }
        }
        return Ok(spec);
    }
    let hash = RHash::from_value(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "element spec must be a String tag name or a Hash",
        )
    })?;

    // Namespace declarations first: `namespaces:` map and xmlns-shaped
    // `attrs:` entries both feed the local scope used to resolve the
    // element name, attribute prefixes and child specs.
    let mut local_scope = scope.clone();
    let mut declarations: Vec<(Option<String>, String)> = Vec::new();
    if let Some(ns) = convert::hash_get(ruby, hash, "namespaces") {
        if let Some(ns_hash) = RHash::from_value(ns) {
            let mut pairs = Vec::new();
            ns_hash.foreach(|k: Value, v: Value| -> Result<magnus::r_hash::ForEach, Error> {
                let key = if k.is_nil() {
                    String::new()
                } else {
                    convert::value_to_string(k)?
                };
                pairs.push((key, convert::value_to_string(v)?));
                Ok(magnus::r_hash::ForEach::Continue)
            })?;
            for (key, uri) in pairs {
                let prefix = if key.is_empty() || key == "xmlns" {
                    None
                } else {
                    Some(key.strip_prefix("xmlns:").unwrap_or(&key).to_string())
                };
                local_scope.insert(prefix.clone().unwrap_or_default(), uri.clone());
                declarations.push((prefix, uri));
            }
        }
    }
    let mut attr_pairs: Vec<(String, String)> = Vec::new();
    if let Some(attrs) = convert::hash_get(ruby, hash, "attrs") {
        if let Some(attrs_hash) = RHash::from_value(attrs) {
            attrs_hash.foreach(|k: Value, v: Value| -> Result<magnus::r_hash::ForEach, Error> {
                attr_pairs.push((convert::value_to_string(k)?, convert::value_to_string(v)?));
                Ok(magnus::r_hash::ForEach::Continue)
            })?;
        }
    }
    for (key, val) in &attr_pairs {
        if key == "xmlns" {
            local_scope.insert(String::new(), val.clone());
            declarations.push((None, val.clone()));
        } else if let Some(prefix) = key.strip_prefix("xmlns:") {
            local_scope.insert(prefix.to_string(), val.clone());
            declarations.push((Some(prefix.to_string()), val.clone()));
        }
    }

    let name: String = match convert::hash_get(ruby, hash, "name") {
        Some(v) => convert::value_to_string(v)?,
        None => match convert::hash_get(ruby, hash, "tag") {
            Some(v) => convert::value_to_string(v)?,
            None => {
                return Err(Error::new(
                    ruby.exception_arg_error(),
                    "element spec Hash requires :name (or :tag)",
                ))
            }
        },
    };
    let (prefix, local) = match name.split_once(':') {
        Some((p, l)) => (Some(p.to_string()), l.to_string()),
        None => (None, name.clone()),
    };
    let qname = match &prefix {
        Some(p) => match local_scope.get(p) {
            Some(uri) => QName::ns(Some(p), &local, uri),
            None => {
                return Err(Error::new(
                    ruby.exception_arg_error(),
                    format!("element spec uses undeclared prefix {p:?} in <{name}>"),
                ))
            }
        },
        None => match local_scope.get("").filter(|uri| !uri.is_empty()) {
            Some(uri) => QName::ns(None, &local, uri),
            None => QName::local(&local),
        },
    };
    let mut spec = ElementSpec::new(qname);
    for (decl_prefix, uri) in &declarations {
        spec = spec.declare(decl_prefix.as_deref(), uri);
    }
    for (key, val) in &attr_pairs {
        if key == "xmlns" || key.starts_with("xmlns:") {
            continue;
        }
        let attr_qname = match key.split_once(':') {
            Some((p, l)) => match local_scope.get(p) {
                Some(uri) => QName::ns(Some(p), l, uri),
                None => {
                    return Err(Error::new(
                        ruby.exception_arg_error(),
                        format!("attribute {key:?} uses undeclared prefix {p:?}"),
                    ))
                }
            },
            None => QName::local(key),
        };
        spec = spec.attr(attr_qname, val);
    }
    if let Some(text) = convert::hash_get(ruby, hash, "text") {
        spec = spec.text(&convert::value_to_string(text)?);
    }
    if let Some(cdata) = convert::hash_get(ruby, hash, "cdata") {
        spec = spec.cdata(&convert::value_to_string(cdata)?);
    }
    if let Some(comment) = convert::hash_get(ruby, hash, "comment") {
        spec = spec.comment(&convert::value_to_string(comment)?);
    }
    if let Some(children) = convert::hash_get(ruby, hash, "children") {
        if let Some(array) = RArray::from_value(children) {
            for child in array {
                spec = spec.child(element_spec_from_value(ruby, child, depth + 1, &local_scope)?);
            }
        }
    }
    Ok(spec)
}

fn builder_build(ruby: &Ruby, spec_value: Value) -> Result<crate::DocumentHandle, Error> {
    let spec = element_spec_from_value(ruby, spec_value, 0, &std::collections::HashMap::new())?;
    let doc = Document::build(spec).map_err(|error| moxml_error(ruby, error))?;
    Ok(crate::DocumentHandle::from_document(doc, None))
}

// ---- init -----------------------------------------------------------------

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    native.define_module_function("capabilities", function!(native_capabilities, 0))?;
    native.define_module_function("engine_report_json", function!(native_engine_report_json, 0))?;
    native.define_module_function("engine_report", function!(native_engine_report, 0))?;

    let formatter = native.define_module("Formatter")?;
    formatter.define_module_function("format", function!(formatter_format, -1))?;
    formatter.define_module_function(
        "format_document",
        function!(formatter_format_document, -1),
    )?;

    let sax = native.define_module("SAX")?;
    sax.define_module_function("events", function!(sax_events, 1))?;

    let reader = native.define_module("Reader")?;
    reader.define_module_function("events", function!(reader_events, 1))?;
    reader.define_module_function("iterparse", function!(iterparse_collect, -1))?;
    crate::reader::init(ruby, native, &reader)?;

    let builder = native.define_module("Builder")?;
    builder.define_module_function("build", function!(builder_build, 1))?;


    Ok(())
}
