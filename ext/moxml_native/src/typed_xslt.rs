//! Typed XSLT extension functions (moxml-rs 0.1.31
//! `TypedExtensionFunctions`): Ruby callbacks receiving a call-scoped
//! `FunctionCall` view (typed arguments, node handles, focus/current()
//! nodes and namespace bindings) and returning typed values (string,
//! number, boolean, node-set or empty). Stateful registrations receive a
//! per-transform Ruby state object initialised by a Ruby factory.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use magnus::value::Opaque;
use magnus::{
    method, prelude::*, Error, RArray, RHash, Ruby, Symbol, TryConvert, Value,
};
use moxml::extension::{
    ExtensionError, FunctionArgKind, FunctionCall, FunctionNode, FunctionNodeKind, FunctionValue,
    TypedExtensionFunction, TypedExtensionFunctions,
};

use crate::convert;
use crate::SendBox;

/// Liveness token shared by one `FunctionCall` wrapper and every node
/// handle derived from it. The wrapped engine pointers are only valid
/// for the duration of the Ruby callback; any retained handle fails
/// closed once the callback returns.
struct CallState {
    live: AtomicBool,
}

impl CallState {
    fn new() -> Arc<CallState> {
        Arc::new(CallState {
            live: AtomicBool::new(true),
        })
    }

    fn is_live(&self) -> bool {
        self.live.load(Ordering::SeqCst)
    }
}

struct LiveGuard(Arc<CallState>);

impl Drop for LiveGuard {
    fn drop(&mut self) {
        self.0.live.store(false, Ordering::SeqCst);
    }
}

#[magnus::wrap(class = "Moxml::Native::FunctionCall", free_immediately)]
pub(crate) struct FunctionCallHandle {
    call: SendBox<*const FunctionCall>,
    state: Arc<CallState>,
}

#[magnus::wrap(class = "Moxml::Native::FunctionNode", free_immediately)]
pub(crate) struct FunctionNodeHandle {
    node: SendBox<FunctionNode<'static>>,
    state: Arc<CallState>,
}

fn xslt_msg(ruby: &Ruby, message: impl Into<String>) -> Error {
    convert::class_error(ruby, "Moxml::Native::XsltError", message)
}

fn stale_call_error(ruby: &Ruby) -> Error {
    xslt_msg(
        ruby,
        "typed extension function call handle is only valid during the callback",
    )
}

fn stale_node_error(ruby: &Ruby) -> Error {
    xslt_msg(
        ruby,
        "typed extension function node handle is only valid during the callback that produced it",
    )
}

fn call_self<'a>(ruby: &Ruby, value: Value) -> Result<&'a FunctionCallHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::FunctionCall",
        )
    })
}

fn node_self<'a>(ruby: &Ruby, value: Value) -> Result<&'a FunctionNodeHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::FunctionNode",
        )
    })
}

impl FunctionCallHandle {
    fn call_ref<'a>(&self, ruby: &Ruby) -> Result<&'a FunctionCall, Error> {
        if !self.state.is_live() {
            return Err(stale_call_error(ruby));
        }
        Ok(unsafe { &*self.call.0 })
    }

    fn node_value(&self, ruby: &Ruby, node: FunctionNode<'_>) -> Value {
        // The engine borrows nodes from this call; the handle keeps the
        // raw pointer plus the shared liveness token, and every method
        // rejects the handle after the callback returns.
        let node: FunctionNode<'static> = unsafe { std::mem::transmute(node) };
        ruby.obj_wrap(FunctionNodeHandle {
            node: SendBox(node),
            state: Arc::clone(&self.state),
        })
        .as_value()
    }
}

impl FunctionNodeHandle {
    fn node_ref<'a>(&self, ruby: &Ruby) -> Result<FunctionNode<'a>, Error> {
        if !self.state.is_live() {
            return Err(stale_node_error(ruby));
        }
        let node: FunctionNode<'static> = self.node.0;
        Ok(unsafe { std::mem::transmute::<FunctionNode<'static>, FunctionNode<'a>>(node) })
    }
}

fn arg_kind_name(kind: FunctionArgKind) -> &'static str {
    match kind {
        FunctionArgKind::String => "string",
        FunctionArgKind::Number => "number",
        FunctionArgKind::Boolean => "boolean",
        FunctionArgKind::NodeSet => "node_set",
        FunctionArgKind::Sequence => "sequence",
        FunctionArgKind::Other => "other",
    }
}

fn node_kind_name(kind: FunctionNodeKind) -> &'static str {
    match kind {
        FunctionNodeKind::Element => "element",
        FunctionNodeKind::Attribute => "attribute",
        FunctionNodeKind::Text => "text",
        FunctionNodeKind::CData => "cdata",
        FunctionNodeKind::Comment => "comment",
        FunctionNodeKind::ProcessingInstruction => "processing_instruction",
        FunctionNodeKind::Document => "document",
        FunctionNodeKind::DocType => "doctype",
        FunctionNodeKind::Other => "other",
    }
}

// ---- FunctionCall methods ------------------------------------------------

fn call_arg_count(ruby: &Ruby, rb_self: Value) -> Result<usize, Error> {
    Ok(call_self(ruby, rb_self)?.call_ref(ruby)?.arg_count())
}

fn call_arg_kind(ruby: &Ruby, rb_self: Value, index: usize) -> Result<Symbol, Error> {
    let kind = call_self(ruby, rb_self)?
        .call_ref(ruby)?
        .arg_kind(index);
    Ok(ruby.to_symbol(arg_kind_name(kind)))
}

fn call_arg_string(ruby: &Ruby, rb_self: Value, index: usize) -> Result<Option<String>, Error> {
    Ok(call_self(ruby, rb_self)?
        .call_ref(ruby)?
        .arg_string(index)
        .map(str::to_string))
}

fn call_arg_number(ruby: &Ruby, rb_self: Value, index: usize) -> Result<Option<f64>, Error> {
    Ok(call_self(ruby, rb_self)?.call_ref(ruby)?.arg_number(index))
}

fn call_arg_boolean(ruby: &Ruby, rb_self: Value, index: usize) -> Result<Option<bool>, Error> {
    Ok(call_self(ruby, rb_self)?.call_ref(ruby)?.arg_boolean(index))
}

fn call_arg_type_name(ruby: &Ruby, rb_self: Value, index: usize) -> Result<Option<String>, Error> {
    Ok(call_self(ruby, rb_self)?
        .call_ref(ruby)?
        .arg_type_name(index)
        .map(str::to_string))
}

fn call_arg_node_count(ruby: &Ruby, rb_self: Value, index: usize) -> Result<usize, Error> {
    Ok(call_self(ruby, rb_self)?
        .call_ref(ruby)?
        .arg_node_count(index))
}

fn call_arg_node(
    ruby: &Ruby,
    rb_self: Value,
    index: usize,
    node_index: usize,
) -> Result<Value, Error> {
    let handle = call_self(ruby, rb_self)?;
    let call = handle.call_ref(ruby)?;
    match call.arg_node(index, node_index) {
        Some(node) => Ok(handle.node_value(ruby, node)),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn call_arg_nodes(ruby: &Ruby, rb_self: Value, index: usize) -> Result<RArray, Error> {
    let handle = call_self(ruby, rb_self)?;
    let call = handle.call_ref(ruby)?;
    let nodes = call.arg_nodes(index);
    let array = ruby.ary_new_capa(nodes.len());
    for node in nodes {
        array.push(handle.node_value(ruby, node))?;
    }
    Ok(array)
}

fn call_arg_item_count(ruby: &Ruby, rb_self: Value, index: usize) -> Result<usize, Error> {
    Ok(call_self(ruby, rb_self)?
        .call_ref(ruby)?
        .arg_item_count(index))
}

fn call_arg_item_string(
    ruby: &Ruby,
    rb_self: Value,
    index: usize,
    item_index: usize,
) -> Result<Option<String>, Error> {
    Ok(call_self(ruby, rb_self)?
        .call_ref(ruby)?
        .arg_item_string(index, item_index)
        .map(str::to_string))
}

fn call_context_node(ruby: &Ruby, rb_self: Value) -> Result<Value, Error> {
    let handle = call_self(ruby, rb_self)?;
    let call = handle.call_ref(ruby)?;
    match call.context_node() {
        Some(node) => Ok(handle.node_value(ruby, node)),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn call_current_node(ruby: &Ruby, rb_self: Value) -> Result<Value, Error> {
    let handle = call_self(ruby, rb_self)?;
    let call = handle.call_ref(ruby)?;
    match call.current_node() {
        Some(node) => Ok(handle.node_value(ruby, node)),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn call_context_position(ruby: &Ruby, rb_self: Value) -> Result<f64, Error> {
    Ok(call_self(ruby, rb_self)?
        .call_ref(ruby)?
        .context_position())
}

fn call_context_size(ruby: &Ruby, rb_self: Value) -> Result<f64, Error> {
    Ok(call_self(ruby, rb_self)?.call_ref(ruby)?.context_size())
}

fn call_namespace_uri(ruby: &Ruby, rb_self: Value, prefix: Value) -> Result<Option<String>, Error> {
    let handle = call_self(ruby, rb_self)?;
    let call = handle.call_ref(ruby)?;
    let prefix = if prefix.is_nil() {
        String::new()
    } else {
        convert::value_to_string(prefix)?
    };
    Ok(call.namespace_uri(&prefix).map(str::to_string))
}

fn call_inspect(ruby: &Ruby, rb_self: Value) -> Result<String, Error> {
    let handle = call_self(ruby, rb_self)?;
    if !handle.state.is_live() {
        return Ok("#<Moxml::Native::FunctionCall (expired)>".to_string());
    }
    let count = handle.call_ref(ruby)?.arg_count();
    Ok(format!("#<Moxml::Native::FunctionCall args={count}>"))
}

// ---- FunctionNode methods ------------------------------------------------

fn node_kind(ruby: &Ruby, rb_self: Value) -> Result<Symbol, Error> {
    let node = node_self(ruby, rb_self)?.node_ref(ruby)?;
    Ok(ruby.to_symbol(node_kind_name(node.kind())))
}

fn node_name(ruby: &Ruby, rb_self: Value) -> Result<Option<String>, Error> {
    Ok(node_self(ruby, rb_self)?.node_ref(ruby)?.name())
}

fn node_text(ruby: &Ruby, rb_self: Value) -> Result<Option<String>, Error> {
    Ok(node_self(ruby, rb_self)?.node_ref(ruby)?.text())
}

fn node_eq(ruby: &Ruby, rb_self: Value, other: Value) -> Result<bool, Error> {
    let one = node_self(ruby, rb_self)?;
    if !one.state.is_live() {
        return Err(stale_node_error(ruby));
    }
    let converted: Result<&FunctionNodeHandle, Error> = TryConvert::try_convert(other);
    let Ok(two) = converted else {
        return Ok(false);
    };
    if !two.state.is_live() || !Arc::ptr_eq(&one.state, &two.state) {
        return Ok(false);
    }
    Ok(one.node.0 == two.node.0)
}

fn node_inspect(ruby: &Ruby, rb_self: Value) -> Result<String, Error> {
    let handle = node_self(ruby, rb_self)?;
    if !handle.state.is_live() {
        return Ok("#<Moxml::Native::FunctionNode (expired)>".to_string());
    }
    let node = handle.node_ref(ruby)?;
    let kind = node_kind_name(node.kind());
    match node.name() {
        Some(name) => Ok(format!("#<Moxml::Native::FunctionNode {kind} {name:?}>")),
        None => Ok(format!("#<Moxml::Native::FunctionNode {kind}>")),
    }
}

// ---- Ruby state rooting --------------------------------------------------

/// Per-transform state for a stateful typed extension function. The
/// Ruby object lives in a stable heap slot registered with Ruby's GC for
/// the lifetime of one transform.
struct RubyState {
    value: Option<Box<Opaque<Value>>>,
    init_error: Option<String>,
}

impl RubyState {
    fn init(opaque: Opaque<Value>) -> RubyState {
        let Ok(ruby) = Ruby::get() else {
            return RubyState {
                value: None,
                init_error: Some(
                    "extension function state factory called off the Ruby thread".to_string(),
                ),
            };
        };
        let factory = ruby.get_inner(opaque);
        match factory.funcall::<_, _, Value>("call", ()) {
            Ok(value) => {
                let boxed = Box::new(Opaque::from(value));
                ruby.gc_register_address(&*boxed);
                RubyState {
                    value: Some(boxed),
                    init_error: None,
                }
            }
            Err(error) => RubyState {
                value: None,
                init_error: Some(ruby_error_message(&ruby, error)),
            },
        }
    }

    fn ruby_value(&self) -> Option<Opaque<Value>> {
        self.value.as_ref().map(|boxed| **boxed)
    }
}

impl Drop for RubyState {
    fn drop(&mut self) {
        if let Some(boxed) = self.value.take() {
            match Ruby::get() {
                Ok(ruby) => ruby.gc_unregister_address(&*boxed),
                Err(_) => {
                    // Never free a slot Ruby still has registered.
                    std::mem::forget(boxed);
                }
            }
        }
    }
}

// ---- Ruby callback invocation and value conversion -----------------------

fn ruby_error_message(ruby: &Ruby, error: Error) -> String {
    if let Some(value) = error.value() {
        if let Ok(message) = value.funcall::<_, _, String>("message", ()) {
            return message;
        }
    }
    let _ = ruby;
    error.to_string()
}

fn ruby_callback_error(ruby: &Ruby, error: Error) -> ExtensionError {
    let exception = error.value();
    let message = exception
        .and_then(|value| value.funcall::<_, _, String>("message", ()).ok())
        .unwrap_or_else(|| ruby_error_message(ruby, error));
    let code = exception.and_then(|value| {
        let responds = value.respond_to("code", false).unwrap_or(false);
        if !responds {
            return None;
        }
        value
            .funcall::<_, _, Value>("code", ())
            .ok()
            .filter(|code| !code.is_nil())
            .and_then(|code| convert::value_to_string(code).ok())
    });
    match code {
        Some(code) if !code.is_empty() => ExtensionError::with_code(code, message),
        _ => ExtensionError::new(message),
    }
}

fn extract_returned_node<'a>(
    _ruby: &Ruby,
    value: Value,
    state: &Arc<CallState>,
) -> Result<FunctionNode<'a>, ExtensionError> {
    let handle: &FunctionNodeHandle = TryConvert::try_convert(value).map_err(|_| {
        ExtensionError::new(format!(
            "typed extension function returned {} where a Moxml::Native::FunctionNode was expected",
            value.class()
        ))
    })?;
    if !state.is_live() || !Arc::ptr_eq(&handle.state, state) {
        return Err(ExtensionError::new(
            "typed extension function returned a node handle from a different or expired call",
        ));
    }
    let node: FunctionNode<'static> = handle.node.0;
    Ok(unsafe { std::mem::transmute::<FunctionNode<'static>, FunctionNode<'a>>(node) })
}

fn ruby_value_to_function_value<'a>(
    ruby: &Ruby,
    value: Value,
    state: &Arc<CallState>,
) -> Result<FunctionValue<'a>, ExtensionError> {
    if value.is_nil() {
        return Ok(FunctionValue::Empty);
    }
    if convert::is_true(value) {
        return Ok(FunctionValue::Boolean(true));
    }
    if convert::is_false(value) {
        return Ok(FunctionValue::Boolean(false));
    }
    if let Ok(text) = String::try_convert(value) {
        return Ok(FunctionValue::String(text));
    }
    let as_node: Result<&FunctionNodeHandle, Error> = TryConvert::try_convert(value);
    if as_node.is_ok() {
        return Ok(FunctionValue::Nodes(vec![extract_returned_node(
            ruby, value, state,
        )?]));
    }
    if let Some(array) = RArray::from_value(value) {
        let mut nodes = Vec::with_capacity(array.len());
        for item in array {
            if item.is_nil() {
                return Err(ExtensionError::new(
                    "typed extension function node-set result contains nil",
                ));
            }
            nodes.push(extract_returned_node(ruby, item, state)?);
        }
        return Ok(FunctionValue::Nodes(nodes));
    }
    if value.is_kind_of(ruby.class_numeric()) {
        if let Ok(number) = f64::try_convert(value) {
            return Ok(FunctionValue::Number(number));
        }
    }
    Err(ExtensionError::new(format!(
        "typed extension function must return nil, String, Numeric, true/false, a FunctionNode, or an Array of FunctionNode (got {})",
        value.class()
    )))
}

fn invoke_ruby_callback<'a>(
    ruby: &Ruby,
    callback: Opaque<Value>,
    state_value: Option<Opaque<Value>>,
    call: &'a FunctionCall,
) -> Result<FunctionValue<'a>, ExtensionError> {
    let target = ruby.get_inner(callback);
    let call_state = CallState::new();
    let _guard = LiveGuard(Arc::clone(&call_state));
    let rb_call = ruby
        .obj_wrap(FunctionCallHandle {
            call: SendBox(call as *const FunctionCall),
            state: Arc::clone(&call_state),
        })
        .as_value();
    let outcome = match state_value {
        None => target.funcall::<_, _, Value>("call", (rb_call,)),
        Some(ruby_state) => {
            let state = ruby.get_inner(ruby_state);
            target.funcall::<_, _, Value>("call", (rb_call, state))
        }
    };
    match outcome {
        Ok(value) => ruby_value_to_function_value(ruby, value, &call_state),
        Err(error) => Err(ruby_callback_error(ruby, error)),
    }
}

fn invoke_stateful_callback<'a>(
    ruby: &Ruby,
    callback: Opaque<Value>,
    state: &mut RubyState,
    call: &'a FunctionCall,
) -> Result<FunctionValue<'a>, ExtensionError> {
    if let Some(message) = &state.init_error {
        return Err(ExtensionError::new(format!(
            "extension function state initializer failed: {message}"
        )));
    }
    let Some(ruby_state) = state.ruby_value() else {
        return Err(ExtensionError::new(
            "extension function state unavailable",
        ));
    };
    invoke_ruby_callback(ruby, callback, Some(ruby_state), call)
}

fn invoke_stateless_callback<'a>(
    ruby: &Ruby,
    callback: Opaque<Value>,
    call: &'a FunctionCall,
) -> Result<FunctionValue<'a>, ExtensionError> {
    invoke_ruby_callback(ruby, callback, None, call)
}

// ---- Ruby declaration parsing --------------------------------------------

fn parse_expanded_name(name: &str) -> (String, String) {
    if let Some(rest) = name.strip_prefix('{') {
        if let Some((namespace, local)) = rest.split_once('}') {
            return (namespace.to_string(), local.to_string());
        }
    }
    (String::new(), name.to_string())
}

fn spec_looks_typed(ruby: &Ruby, hash: RHash) -> bool {
    let typed_keys = [
        "local_name",
        "local",
        "namespace",
        "namespace_uri",
        "namespace_url",
        "ns",
        "init",
        "state_init",
    ];
    typed_keys.iter().any(|key| convert::hash_get(ruby, hash, key).is_some())
}

fn to_hash_value(ruby: &Ruby, value: Value, location: &str) -> Result<Option<RHash>, Error> {
    if let Some(hash) = RHash::from_value(value) {
        return Ok(Some(hash));
    }
    if value.respond_to("to_h", false)? {
        let converted: Value = value.funcall("to_h", ()).map_err(|error| {
            Error::new(
                ruby.exception_arg_error(),
                format!("{location}: to_h failed: {error}"),
            )
        })?;
        if let Some(hash) = RHash::from_value(converted) {
            return Ok(Some(hash));
        }
    }
    Ok(None)
}

fn required_callable(ruby: &Ruby, value: Value, what: &str) -> Result<Value, Error> {
    if value.is_nil() || !value.respond_to("call", false)? {
        return Err(Error::new(
            ruby.exception_arg_error(),
            format!("{what} must be callable"),
        ));
    }
    Ok(value)
}

fn typed_function_from_value(
    ruby: &Ruby,
    value: Value,
    key_hint: Option<&str>,
) -> Result<TypedExtensionFunction, Error> {
    let Some(hash) = to_hash_value(ruby, value, "typed extension function")? else {
        // A bare callable is an unqualified function only when the
        // mapping key supplies the local name.
        let Some(key) = key_hint else {
            return Err(Error::new(
                ruby.exception_arg_error(),
                "typed extension function spec must be a Hash (or an object with #to_h)",
            ));
        };
        let callable = required_callable(ruby, value, "typed extension function callback")?;
        let (namespace, local) = parse_expanded_name(key);
        return build_typed_function(ruby, namespace, local, callable, None, None);
    };

    let hint = key_hint.map(parse_expanded_name);
    let namespace_value = ["namespace_uri", "namespace", "namespace_url", "ns"]
        .iter()
        .find_map(|key| convert::hash_get(ruby, hash, key));
    let mut namespace = match namespace_value {
        Some(value) if !value.is_nil() => convert::value_to_string(value)?,
        _ => hint.as_ref().map(|(ns, _)| ns.clone()).unwrap_or_default(),
    };
    let local_value = ["local_name", "local", "name"]
        .iter()
        .find_map(|key| convert::hash_get(ruby, hash, key));
    let mut local = match local_value {
        Some(value) if !value.is_nil() => convert::value_to_string(value)?,
        _ => match &hint {
            Some((_, local)) => local.clone(),
            None => {
                return Err(Error::new(
                    ruby.exception_arg_error(),
                    "typed extension function spec has no local_name",
                ))
            }
        },
    };
    if let Some(rest) = local.strip_prefix('{') {
        if let Some((uri, name)) = rest.split_once('}') {
            namespace = uri.to_string();
            local = name.to_string();
        }
    }
    let callable = ["callback", "callable", "call", "proc", "fn"]
        .iter()
        .find_map(|key| convert::hash_get(ruby, hash, key))
        .ok_or_else(|| {
            Error::new(
                ruby.exception_arg_error(),
                format!(
                    "typed extension function `{local}` spec has no callback"
                ),
            )
        })?;
    let callable = required_callable(
        ruby,
        callable,
        &format!("typed extension function `{local}` callback"),
    )?;
    let arity = convert::hash_get(ruby, hash, "arity");
    let init = ["init", "state_init"]
        .iter()
        .find_map(|key| convert::hash_get(ruby, hash, key));
    let init = match init {
        Some(value) if !value.is_nil() => Some(required_callable(
            ruby,
            value,
            &format!("typed extension function `{local}` state initializer"),
        )?),
        _ => None,
    };
    build_typed_function(ruby, namespace, local, callable, arity, init)
}

fn build_typed_function(
    ruby: &Ruby,
    namespace: String,
    local: String,
    callable: Value,
    arity: Option<Value>,
    init: Option<Value>,
) -> Result<TypedExtensionFunction, Error> {
    if local.is_empty() {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "typed extension function local_name must not be empty",
        ));
    }
    let callback_opaque = Opaque::from(callable);
    let mut function = if let Some(init_value) = init {
        let init_opaque = Opaque::from(init_value);
        TypedExtensionFunction::with_state(
            namespace,
            local,
            move || RubyState::init(init_opaque),
            move |call: &FunctionCall, state: &mut RubyState| {
                let ruby = Ruby::get().map_err(|_| {
                    ExtensionError::new(
                        "typed extension function called off the Ruby thread",
                    )
                })?;
                invoke_stateful_callback(&ruby, callback_opaque, state, call)
            },
        )
    } else {
        TypedExtensionFunction::new(
            namespace,
            local,
            move |call: &FunctionCall| {
                let ruby = Ruby::get().map_err(|_| {
                    ExtensionError::new(
                        "typed extension function called off the Ruby thread",
                    )
                })?;
                invoke_stateless_callback(&ruby, callback_opaque, call)
            },
        )
    };
    if let Some(arity_value) = arity {
        if !arity_value.is_nil() {
            let arity = crate::parse_arity(ruby, arity_value)?;
            function = function.with_arity(arity);
        }
    }
    Ok(function)
}

/// Converts Ruby typed-function declarations (Hash, Array, single spec,
/// or object with #to_h) into moxml-rs `TypedExtensionFunctions`.
pub(crate) fn typed_functions_from_ruby(
    ruby: &Ruby,
    value: Option<Value>,
) -> Result<TypedExtensionFunctions, Error> {
    let mut out = TypedExtensionFunctions::new();
    let Some(value) = value else {
        return Ok(out);
    };
    if value.is_nil() {
        return Ok(out);
    }
    if let Some(array) = RArray::from_value(value) {
        for item in array {
            out.insert(typed_function_from_value(ruby, item, None)?);
        }
        return Ok(out);
    }
    if let Some(hash) = RHash::from_value(value) {
        if spec_looks_typed(ruby, hash) {
            out.insert(typed_function_from_value(ruby, value, None)?);
            return Ok(out);
        }
        let mut entries: Vec<(String, Value)> = Vec::with_capacity(hash.len());
        hash.foreach(|key: Value, val: Value| -> Result<magnus::r_hash::ForEach, Error> {
            entries.push((convert::value_to_string(key)?, val));
            Ok(magnus::r_hash::ForEach::Continue)
        })?;
        for (key, val) in entries {
            out.insert(typed_function_from_value(ruby, val, Some(&key))?);
        }
        return Ok(out);
    }
    if value.respond_to("to_h", false)? {
        out.insert(typed_function_from_value(ruby, value, None)?);
        return Ok(out);
    }
    // A single spec object was already handled by #to_h. A bare callable
    // cannot carry a local name.
    if value.respond_to("call", false)? {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "typed extension functions need a namespace/local name: pass a Hash, an Array of specs, or an object with #to_h",
        ));
    }
    Err(Error::new(
        ruby.exception_arg_error(),
        "typed_functions must be a Hash, an Array of specs, a single spec, or nil",
    ))
}

fn value_is_typed_declaration(ruby: &Ruby, value: Value, key: Option<&str>) -> bool {
    if value.is_nil() {
        return false;
    }
    if let Some(hash) = RHash::from_value(value) {
        return spec_looks_typed(ruby, hash);
    }
    if let Ok(Some(hash)) = to_hash_value(ruby, value, "typed extension function") {
        return spec_looks_typed(ruby, hash);
    }
    key.is_some_and(|name| name.starts_with('{'))
}

pub(crate) fn looks_like_typed_functions(
    ruby: &Ruby,
    value: Value,
) -> Result<bool, Error> {
    if value.is_nil() {
        return Ok(false);
    }
    if RArray::from_value(value).is_some() {
        return Ok(true);
    }
    if let Some(hash) = RHash::from_value(value) {
        if spec_looks_typed(ruby, hash) {
            return Ok(true);
        }
        let mut any = false;
        hash.foreach(|key: Value, val: Value| -> Result<magnus::r_hash::ForEach, Error> {
            let name = convert::value_to_string(key)?;
            if value_is_typed_declaration(ruby, val, Some(&name)) {
                any = true;
            }
            Ok(magnus::r_hash::ForEach::Continue)
        })?;
        return Ok(any);
    }
    if value.respond_to("to_h", false)? {
        return Ok(value_is_typed_declaration(ruby, value, None));
    }
    Ok(false)
}

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let call_class = native.define_class("FunctionCall", ruby.class_object())?;
    call_class.define_method("arg_count", method!(call_arg_count, 0))?;
    call_class.define_method("arg_kind", method!(call_arg_kind, 1))?;
    call_class.define_method("arg_string", method!(call_arg_string, 1))?;
    call_class.define_method("arg_number", method!(call_arg_number, 1))?;
    call_class.define_method("arg_boolean", method!(call_arg_boolean, 1))?;
    call_class.define_method("arg_type_name", method!(call_arg_type_name, 1))?;
    call_class.define_method("arg_node_count", method!(call_arg_node_count, 1))?;
    call_class.define_method("arg_node", method!(call_arg_node, 2))?;
    call_class.define_method("arg_nodes", method!(call_arg_nodes, 1))?;
    call_class.define_method("arg_item_count", method!(call_arg_item_count, 1))?;
    call_class.define_method("arg_item_string", method!(call_arg_item_string, 2))?;
    call_class.define_method("context_node", method!(call_context_node, 0))?;
    call_class.define_method("current_node", method!(call_current_node, 0))?;
    call_class.define_method("context_position", method!(call_context_position, 0))?;
    call_class.define_method("context_size", method!(call_context_size, 0))?;
    call_class.define_method("namespace_uri", method!(call_namespace_uri, 1))?;
    call_class.define_method("inspect", method!(call_inspect, 0))?;
    call_class.define_method("to_s", method!(call_inspect, 0))?;

    let node_class = native.define_class("FunctionNode", ruby.class_object())?;
    node_class.define_method("kind", method!(node_kind, 0))?;
    node_class.define_method("name", method!(node_name, 0))?;
    node_class.define_method("text", method!(node_text, 0))?;
    node_class.define_method("value", method!(node_text, 0))?;
    node_class.define_method("==", method!(node_eq, 1))?;
    node_class.define_method("eql?", method!(node_eq, 1))?;
    node_class.define_method("inspect", method!(node_inspect, 0))?;
    node_class.define_method("to_s", method!(node_inspect, 0))?;

    Ok(())
}
