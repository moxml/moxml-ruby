//! XPath 2.0 / 3.1 lane (`moxml::xpath2`): typed result and item
//! conversion, options, versions, variables and extension functions.

use std::sync::Arc;

use magnus::scan_args::scan_args;
use magnus::{function, method, prelude::*, Error, RArray, Ruby, TryConvert, Value};
use moxml::document::NodeId;
use moxml::xpath2::{
    self, XPath2AtomKind, XPath2FunctionKind, XPath2Item, XPath2Options, XPath2Result, XPathVersion,
};

use crate::convert::{self, Opts};
use crate::{fast_document, fast_node, lock_doc, SharedDoc};

#[magnus::wrap(class = "Moxml::Native::XPath2::TypedAtom", free_immediately)]
pub(crate) struct TypedAtomHandle {
    type_name: &'static str,
    kind: &'static str,
    lexical: String,
}

#[magnus::wrap(class = "Moxml::Native::XPath2::Function", free_immediately)]
pub(crate) struct FunctionHandle {
    kind: &'static str,
    name: Option<String>,
    arity: usize,
    params: Vec<String>,
    parameter_types: Vec<Option<String>>,
    return_type: Option<String>,
    bound_positions: Vec<usize>,
}

fn atom_kind_name(kind: XPath2AtomKind) -> &'static str {
    match kind {
        XPath2AtomKind::Date => "date",
        XPath2AtomKind::DateTime => "date_time",
        XPath2AtomKind::Time => "time",
        XPath2AtomKind::Duration => "duration",
        XPath2AtomKind::GYear => "g_year",
        XPath2AtomKind::GYearMonth => "g_year_month",
        XPath2AtomKind::GMonthDay => "g_month_day",
        XPath2AtomKind::GDay => "g_day",
        XPath2AtomKind::GMonth => "g_month",
        XPath2AtomKind::QName => "q_name",
        XPath2AtomKind::HexBinary => "hex_binary",
        XPath2AtomKind::Base64Binary => "base64_binary",
    }
}

fn function_kind_name(kind: XPath2FunctionKind) -> &'static str {
    match kind {
        XPath2FunctionKind::Named => "named",
        XPath2FunctionKind::Inline => "inline",
        XPath2FunctionKind::Partial => "partial",
        XPath2FunctionKind::Builtin => "builtin",
    }
}

fn function_display(function: &FunctionHandle) -> String {
    if let Some(name) = &function.name {
        return format!("{name}#{}", function.arity);
    }
    format!("function({})", function.params.join(", "))
}

fn typed_atom_self<'a>(ruby: &Ruby, value: Value) -> Result<&'a TypedAtomHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::XPath2::TypedAtom",
        )
    })
}

fn function_self<'a>(ruby: &Ruby, value: Value) -> Result<&'a FunctionHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::XPath2::Function",
        )
    })
}

fn option_strings_array(ruby: &Ruby, items: &[Option<String>]) -> Result<RArray, Error> {
    let array = ruby.ary_new_capa(items.len());
    for item in items {
        match item {
            Some(text) => array.push(text.as_str())?,
            None => array.push(ruby.qnil())?,
        }
    }
    Ok(array)
}

fn typed_atom_type_name(ruby: &Ruby, rb_self_value: Value) -> Result<&'static str, Error> {
    Ok(typed_atom_self(ruby, rb_self_value)?.type_name)
}

fn typed_atom_kind(ruby: &Ruby, rb_self_value: Value) -> Result<magnus::Symbol, Error> {
    let kind = typed_atom_self(ruby, rb_self_value)?.kind;
    Ok(ruby.to_symbol(kind))
}

fn typed_atom_lexical(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    Ok(typed_atom_self(ruby, rb_self_value)?.lexical.clone())
}

fn typed_atom_inspect(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let atom = typed_atom_self(ruby, rb_self_value)?;
    Ok(format!(
        "#<Moxml::Native::XPath2::TypedAtom {} {:?}>",
        atom.type_name, atom.lexical
    ))
}

fn function_kind(ruby: &Ruby, rb_self_value: Value) -> Result<magnus::Symbol, Error> {
    let kind = function_self(ruby, rb_self_value)?.kind;
    Ok(ruby.to_symbol(kind))
}

fn function_name(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    Ok(function_self(ruby, rb_self_value)?.name.clone())
}

fn function_arity(ruby: &Ruby, rb_self_value: Value) -> Result<usize, Error> {
    Ok(function_self(ruby, rb_self_value)?.arity)
}

fn function_params(ruby: &Ruby, rb_self_value: Value) -> Result<Vec<String>, Error> {
    Ok(function_self(ruby, rb_self_value)?.params.clone())
}

fn function_parameter_types(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let function = function_self(ruby, rb_self_value)?;
    option_strings_array(ruby, &function.parameter_types)
}

fn function_return_type(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    Ok(function_self(ruby, rb_self_value)?.return_type.clone())
}

fn function_bound_positions(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let function = function_self(ruby, rb_self_value)?;
    let array = ruby.ary_new_capa(function.bound_positions.len());
    for position in &function.bound_positions {
        array.push(*position)?;
    }
    Ok(array)
}

fn function_kind_is(ruby: &Ruby, rb_self_value: Value, expected: &str) -> Result<bool, Error> {
    Ok(function_self(ruby, rb_self_value)?.kind == expected)
}

fn function_named_p(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    function_kind_is(ruby, rb_self_value, "named")
}

fn function_inline_p(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    function_kind_is(ruby, rb_self_value, "inline")
}

fn function_partial_p(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    function_kind_is(ruby, rb_self_value, "partial")
}

fn function_builtin_p(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    function_kind_is(ruby, rb_self_value, "builtin")
}

fn function_to_s(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    Ok(function_display(function_self(ruby, rb_self_value)?))
}

fn function_inspect(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let function = function_self(ruby, rb_self_value)?;
    Ok(format!(
        "#<Moxml::Native::XPath2::Function {}>",
        function_display(function)
    ))
}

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
        XPath2Item::Sequence(items) => {
            let array = ruby.ary_new_capa(items.len());
            for value in items {
                array.push(xpath2_item_to_ruby(ruby, shared, value)?)?;
            }
            array.as_value()
        }
        XPath2Item::TypedAtom(atom) => ruby
            .obj_wrap(TypedAtomHandle {
                type_name: atom.type_name(),
                kind: atom_kind_name(atom.kind()),
                lexical: atom.lexical().to_string(),
            })
            .as_value(),
        XPath2Item::Function(function) => ruby
            .obj_wrap(FunctionHandle {
                kind: function_kind_name(function.kind()),
                name: function.name().map(str::to_string),
                arity: function.arity(),
                params: function.params().to_vec(),
                parameter_types: function.parameter_types().to_vec(),
                return_type: function.return_type().map(str::to_string),
                bound_positions: function.bound_positions().to_vec(),
            })
            .as_value(),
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

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let xpath2 = native.define_module("XPath2")?;
    let typed_atom = xpath2.define_class("TypedAtom", ruby.class_object())?;
    typed_atom.define_method("type_name", method!(typed_atom_type_name, 0))?;
    typed_atom.define_method("kind", method!(typed_atom_kind, 0))?;
    typed_atom.define_method("lexical", method!(typed_atom_lexical, 0))?;
    typed_atom.define_method("as_str", method!(typed_atom_lexical, 0))?;
    typed_atom.define_method("value", method!(typed_atom_lexical, 0))?;
    typed_atom.define_method("to_s", method!(typed_atom_lexical, 0))?;
    typed_atom.define_method("inspect", method!(typed_atom_inspect, 0))?;

    let function = xpath2.define_class("Function", ruby.class_object())?;
    function.define_method("kind", method!(function_kind, 0))?;
    function.define_method("name", method!(function_name, 0))?;
    function.define_method("arity", method!(function_arity, 0))?;
    function.define_method("params", method!(function_params, 0))?;
    function.define_method("parameter_types", method!(function_parameter_types, 0))?;
    function.define_method("return_type", method!(function_return_type, 0))?;
    function.define_method("bound_positions", method!(function_bound_positions, 0))?;
    function.define_method("named?", method!(function_named_p, 0))?;
    function.define_method("inline?", method!(function_inline_p, 0))?;
    function.define_method("partial?", method!(function_partial_p, 0))?;
    function.define_method("builtin?", method!(function_builtin_p, 0))?;
    function.define_method("to_s", method!(function_to_s, 0))?;
    function.define_method("inspect", method!(function_inspect, 0))?;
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
