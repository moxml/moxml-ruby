//! XPath 2.0 / 3.1 lane (`moxml::xpath2`): typed result and item
//! conversion, options, versions, variables and extension functions.

use std::sync::Arc;

use magnus::scan_args::scan_args;
use magnus::{function, prelude::*, Error, RArray, Ruby, Value};
use moxml::document::NodeId;
use moxml::xpath2::{self, XPath2Item, XPath2Options, XPath2Result, XPathVersion};

use crate::convert::{self, Opts};
use crate::{fast_document, fast_node, lock_doc, SharedDoc};

fn xpath2_item_to_ruby(ruby: &Ruby, shared: &SharedDoc, item: &XPath2Item) -> Result<Value, Error> {
    Ok(match item {
        XPath2Item::Node(node) => {
            let doc_state = lock_doc(shared);
            let node_ref = crate::xpath_node_to_ref(&doc_state.doc, node);
            drop(doc_state);
            match node_ref {
                Some(inner) => ruby
                    .obj_wrap(crate::NodeHandle {
                        doc: Arc::clone(shared),
                        inner,
                    })
                    .as_value(),
                None => ruby.qnil().as_value(),
            }
        }
        XPath2Item::String(text) => ruby.into_value(text.as_str()),
        XPath2Item::Number(number) => ruby.into_value(*number),
        XPath2Item::Boolean(boolean) => ruby.into_value(*boolean),
        XPath2Item::Map(entries) => {
            let hash = ruby.hash_new_capa(entries.len());
            for (key, value) in entries {
                let converted = xpath2_item_to_ruby(ruby, shared, value)?;
                hash.aset(key.as_str(), converted)?;
            }
            hash.as_value()
        }
        XPath2Item::Array(items) => {
            let array = ruby.ary_new_capa(items.len());
            for value in items {
                array.push(xpath2_item_to_ruby(ruby, shared, value)?)?;
            }
            array.as_value()
        }
    })
}

fn xpath2_result_to_ruby(
    ruby: &Ruby,
    shared: &SharedDoc,
    result: XPath2Result,
) -> Result<Value, Error> {
    match result {
        XPath2Result::Empty => Ok(ruby.qnil().as_value()),
        XPath2Result::Item(item) => xpath2_item_to_ruby(ruby, shared, &item),
        XPath2Result::Sequence(items) => {
            let array = ruby.ary_new_capa(items.len());
            for item in &items {
                array.push(xpath2_item_to_ruby(ruby, shared, item)?)?;
            }
            Ok(array.as_value())
        }
    }
}

fn xpath2_sequence_to_ruby(
    ruby: &Ruby,
    shared: &SharedDoc,
    items: Vec<XPath2Item>,
) -> Result<RArray, Error> {
    let array = ruby.ary_new_capa(items.len());
    for item in &items {
        array.push(xpath2_item_to_ruby(ruby, shared, item)?)?;
    }
    Ok(array)
}

fn version_of(ruby: &Ruby, value: Value) -> Result<XPathVersion, Error> {
    let name = convert::value_to_string(value)?;
    XPathVersion::parse(&name).ok_or_else(|| {
        Error::new(
            ruby.exception_arg_error(),
            format!("XPath version must be 2.0, 3.0 or 3.1 (got {name:?})"),
        )
    })
}

fn document_and_context(ruby: &Ruby, value: Value) -> Result<(SharedDoc, Option<NodeId>), Error> {
    if let Ok(handle) = fast_document(ruby, value) {
        return Ok((Arc::clone(&handle.inner), None));
    }
    if let Ok(node) = fast_node(ruby, value) {
        return Ok((Arc::clone(&node.doc), crate::node_arena_context(node)));
    }
    Err(Error::new(
        ruby.exception_type_error(),
        "expected a Moxml::Native::Document or Moxml::Native::Node",
    ))
}

fn context_from_value(ruby: &Ruby, shared: &SharedDoc, value: Value) -> Result<NodeId, Error> {
    let node = fast_node(ruby, value)?;
    if !Arc::ptr_eq(shared, &node.doc) {
        return Err(convert::native_error(
            ruby,
            "context node belongs to a different document",
        ));
    }
    node.arena_id(ruby)
}

fn xpath2_options(
    ruby: &Ruby,
    shared: &SharedDoc,
    opts: &Opts,
    base_context: Option<NodeId>,
) -> Result<XPath2Options, Error> {
    let mut out = XPath2Options::new();
    if let Some(value) = opts.get("context") {
        out = out.with_context(context_from_value(ruby, shared, value)?);
    } else if let Some(node) = base_context {
        out = out.with_context(node);
    }
    if let Some(value) = opts.get("variables") {
        let variables = crate::xpath_variables_from_ruby(ruby, Some(value))?;
        if !variables.is_empty() {
            out = out.with_variables(&variables);
        }
    }
    if let Some(value) = opts.get("functions") {
        let functions = crate::extension_functions_from_ruby(ruby, Some(value))?;
        out = out.with_functions(functions);
    }
    if let Some(value) = opts.get("version") {
        out = out.with_version(version_of(ruby, value)?);
    }
    Ok(out)
}

fn eval_xpath2(
    ruby: &Ruby,
    document_value: Value,
    expression: &str,
    namespaces_value: Option<Value>,
    opts: &Opts,
) -> Result<(SharedDoc, XPath2Result), Error> {
    let namespaces = convert::parse_namespaces(namespaces_value)?;
    let (shared, base_context) = document_and_context(ruby, document_value)?;
    let options = xpath2_options(ruby, &shared, opts, base_context)?;
    let result = {
        let state = lock_doc(&shared);
        xpath2::evaluate_with_options(&state.doc, expression, &namespaces, &options)
            .map_err(|error| crate::moxml_error(ruby, error))?
    };
    Ok((shared, result))
}

fn xpath2_evaluate(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(Value, String), (Option<Value>,), (), (), magnus::RHash, ()>(args)?;
    let (document_value, expression): (Value, String) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let (shared, result) = eval_xpath2(ruby, document_value, &expression, namespaces, &opts)?;
    xpath2_result_to_ruby(ruby, &shared, result)
}

fn xpath2_evaluate_sequence(ruby: &Ruby, args: &[Value]) -> Result<RArray, Error> {
    let args = scan_args::<(Value, String), (Option<Value>,), (), (), magnus::RHash, ()>(args)?;
    let (document_value, expression): (Value, String) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let (shared, result) = eval_xpath2(ruby, document_value, &expression, namespaces, &opts)?;
    xpath2_sequence_to_ruby(ruby, &shared, result.into_sequence())
}

fn xpath2_evaluate_from(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args =
        scan_args::<(Value, Value, String), (Option<Value>,), (), (), magnus::RHash, ()>(args)?;
    let (document_value, node_value, expression): (Value, Value, String) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let namespaces = convert::parse_namespaces(namespaces)?;
    let (shared, _) = document_and_context(ruby, document_value)?;
    let node = fast_node(ruby, node_value)?;
    if !Arc::ptr_eq(&shared, &node.doc) {
        return Err(convert::native_error(
            ruby,
            "context node belongs to a different document",
        ));
    }
    let context = node.arena_id(ruby)?;
    let options = xpath2_options(ruby, &shared, &opts, Some(context))?;
    let result = {
        let state = lock_doc(&shared);
        xpath2::evaluate_with_options(&state.doc, &expression, &namespaces, &options)
            .map_err(|error| crate::moxml_error(ruby, error))?
    };
    xpath2_result_to_ruby(ruby, &shared, result)
}

fn xpath2_evaluate_from_sequence(ruby: &Ruby, args: &[Value]) -> Result<RArray, Error> {
    let args =
        scan_args::<(Value, Value, String), (Option<Value>,), (), (), magnus::RHash, ()>(args)?;
    let (document_value, node_value, expression): (Value, Value, String) = args.required;
    let (namespaces,): (Option<Value>,) = args.optional;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let namespaces = convert::parse_namespaces(namespaces)?;
    let (shared, _) = document_and_context(ruby, document_value)?;
    let node = fast_node(ruby, node_value)?;
    if !Arc::ptr_eq(&shared, &node.doc) {
        return Err(convert::native_error(
            ruby,
            "context node belongs to a different document",
        ));
    }
    let context = node.arena_id(ruby)?;
    let options = xpath2_options(ruby, &shared, &opts, Some(context))?;
    let result = {
        let state = lock_doc(&shared);
        xpath2::evaluate_with_options(&state.doc, &expression, &namespaces, &options)
            .map_err(|error| crate::moxml_error(ruby, error))?
    };
    xpath2_sequence_to_ruby(ruby, &shared, result.into_sequence())
}

fn xpath2_version() -> &'static str {
    xpath2::DEFAULT_VERSION.as_str()
}

fn xpath2_supported() -> bool {
    true
}

pub(crate) fn init(_ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let xpath2 = native.define_module("XPath2")?;
    xpath2.define_module_function("evaluate", function!(xpath2_evaluate, -1))?;
    xpath2.define_module_function("evaluate_sequence", function!(xpath2_evaluate_sequence, -1))?;
    xpath2.define_module_function("evaluate_from", function!(xpath2_evaluate_from, -1))?;
    xpath2.define_module_function(
        "evaluate_from_sequence",
        function!(xpath2_evaluate_from_sequence, -1),
    )?;
    xpath2.define_module_function("default_version", function!(xpath2_version, 0))?;
    xpath2.define_module_function("supported?", function!(xpath2_supported, 0))?;
    native.define_module_function("xpath2_supported?", function!(xpath2_supported, 0))?;

    Ok(())
}
