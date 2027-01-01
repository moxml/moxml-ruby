//! XSLT face: compiled stylesheets, params, extension functions,
//! record-window streaming, capabilities and the schema-aware placeholder.

use std::collections::HashMap;

use magnus::scan_args::scan_args;
use magnus::{
    function, method, prelude::*, Error, RHash, Ruby, TryConvert, Value,
};
use moxml::pipeline::Selector;
use moxml::xslt::{RecordStreamer, Stylesheet, TransformOptions};

use crate::convert::{self, Opts};
use crate::{fast_document, fast_node, lock_doc, SendBox};

fn xslt_err(ruby: &Ruby, error: moxml::document::Error) -> Error {
    convert::class_error(ruby, "Moxml::Native::XsltError", error.to_string())
}

#[magnus::wrap(class = "Moxml::Native::Stylesheet", free_immediately)]
pub(crate) struct StylesheetHandle {
    inner: SendBox<Stylesheet>,
}

fn stylesheet_compile(ruby: &Ruby, source: String) -> Result<StylesheetHandle, Error> {
    let sheet = Stylesheet::compile(&source).map_err(|error| xslt_err(ruby, error))?;
    Ok(StylesheetHandle {
        inner: SendBox(sheet),
    })
}

fn stylesheet_compile_file(ruby: &Ruby, path: String) -> Result<StylesheetHandle, Error> {
    let sheet = Stylesheet::compile_file(&path).map_err(|error| xslt_err(ruby, error))?;
    Ok(StylesheetHandle {
        inner: SendBox(sheet),
    })
}

fn transform_options(ruby: &Ruby, opts: &Opts) -> Result<TransformOptions, Error> {
    let mut out = TransformOptions::new();
    if let Some(value) = opts.get("params") {
        if !value.is_nil() {
            let params: HashMap<String, String> = convert::hash_to_strings(value)?;
            out = out.with_params(&params);
        }
    }
    if let Some(value) = opts.get("functions") {
        if !value.is_nil() {
            let functions = crate::extension_functions_from_ruby(ruby, Some(value))?;
            out = out.with_functions(&functions);
        }
    }
    Ok(out)
}

fn document_input<'a>(
    ruby: &Ruby,
    value: Value,
) -> Result<Result<&'a crate::DocumentHandle, &'a crate::NodeHandle>, Error> {
    let _ = ruby;
    // Fast typed-data dispatch with a single lifetime; the caller locks
    // the matching state.
    if let Ok(handle) = fast_document(ruby, value) {
        return Ok(Ok(handle));
    }
    if let Ok(handle) = fast_node(ruby, value) {
        return Ok(Err(handle));
    }
    Err(Error::new(
        ruby.exception_type_error(),
        "expected a Moxml::Native::Document or Moxml::Native::Node",
    ))
}

fn with_doc_result<T>(
    ruby: &Ruby,
    value: Value,
    f: impl FnOnce(&moxml::document::Document) -> Result<T, Error>,
) -> Result<T, Error> {
    match document_input(ruby, value)? {
        Ok(handle) => {
            let state = lock_doc(&handle.inner);
            f(&state.doc)
        }
        Err(handle) => {
            let state = lock_doc(&handle.doc);
            f(&state.doc)
        }
    }
}

fn stylesheet_apply_to_string(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (doc_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = transform_options(ruby, &opts)?;
    let handle: &StylesheetHandle = TryConvert::try_convert(rb_self_value)?;
    with_doc_result(ruby, doc_value, |doc| {
        handle
            .inner
            .0
            .apply_to_string_with_options(doc, &options)
            .map_err(|error| xslt_err(ruby, error))
    })
}

fn stylesheet_apply_to(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<crate::DocumentHandle, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (doc_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = transform_options(ruby, &opts)?;
    let handle: &StylesheetHandle = TryConvert::try_convert(rb_self_value)?;
    let result = with_doc_result(ruby, doc_value, |doc| {
        handle
            .inner
            .0
            .apply_to_with_options(doc, &options)
            .map_err(|error| xslt_err(ruby, error))
    })?;
    Ok(crate::DocumentHandle::from_document(result, None))
}

fn stylesheet_stream_records(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RHash, Error> {
    let args = scan_args::<(String, String), (), (), (), RHash, ()>(args)?;
    let (source, selector_text): (String, String) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let handle: &StylesheetHandle = TryConvert::try_convert(rb_self_value)?;

    let selector = Selector::parse(&selector_text).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::SelectorError", error.to_string())
    })?;
    let mut streamer = RecordStreamer::new(&handle.inner.0, selector);
    if let Some(value) = opts.get("params") {
        if !value.is_nil() {
            let params = convert::hash_to_strings(value)?;
            streamer = streamer.with_params(&params);
        }
    }
    if let Some(value) = opts.get("functions") {
        if !value.is_nil() {
            let functions = crate::extension_functions_from_ruby(ruby, Some(value))?;
            streamer = streamer.with_functions(&functions);
        }
    }
    if let Some(prolog) = opts.opt_string("prolog")? {
        streamer = streamer.with_prolog(prolog);
    }
    if let Some(epilog) = opts.opt_string("epilog")? {
        streamer = streamer.with_epilog(epilog);
    }
    if let Some(separator) = opts.opt_string("separator")? {
        streamer = streamer.with_separator(separator);
    }
    if let Some(limit) = opts.opt_usize("max_record_bytes")? {
        streamer = streamer.with_max_record_bytes(limit);
    }
    if let Some(omit) = opts.opt_bool("omit_xml_declaration")? {
        streamer = streamer.with_omit_xml_declaration(omit);
    }

    let mut output: Vec<u8> = Vec::new();
    let result = streamer.run(source.as_bytes(), &mut output).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::XsltError", error.to_string())
    })?;
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("output"), ruby.str_from_slice(&output))?;
    hash.aset(ruby.to_symbol("records"), result.records)?;
    hash.aset(ruby.to_symbol("bytes_written"), result.bytes_written)?;
    hash.aset(ruby.to_symbol("largest_record_bytes"), result.largest_record_bytes)?;
    hash.aset(ruby.to_symbol("bytes_in"), result.bytes_in)?;
    hash.aset(ruby.to_symbol("peak_buffered_bytes"), result.peak_buffered_bytes)?;
    Ok(hash)
}

fn xslt_supported() -> bool {
    moxml::xslt::supported()
}

fn xslt_capabilities(ruby: &Ruby) -> Result<RHash, Error> {
    let caps = moxml::xslt::capabilities();
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("transform"), caps.transform)?;
    hash.aset(ruby.to_symbol("params"), caps.params)?;
    hash.aset(ruby.to_symbol("extension_functions"), caps.extension_functions)?;
    hash.aset(ruby.to_symbol("result_streaming"), caps.result_streaming)?;
    hash.aset(ruby.to_symbol("record_window_streaming"), caps.record_window_streaming)?;
    hash.aset(ruby.to_symbol("schema_aware"), caps.schema_aware)?;
    Ok(hash)
}

fn schema_aware_compile(ruby: &Ruby, schema: String, stylesheet: String) -> Result<Value, Error> {
    let result = moxml::xslt::SchemaAwareStylesheet::compile(&schema, &stylesheet);
    match result {
        Ok(_) => Err(convert::native_error(
            ruby,
            "schema-aware XSLT unexpectedly compiled; this build reports schema_aware = false",
        )),
        Err(error) => Err(xslt_err(ruby, error)),
    }
}

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let stylesheet = native.define_class("Stylesheet", ruby.class_object())?;
    stylesheet.define_singleton_method("compile", function!(stylesheet_compile, 1))?;
    stylesheet.define_singleton_method("compile_file", function!(stylesheet_compile_file, 1))?;
    stylesheet.define_method("apply_to_string", method!(stylesheet_apply_to_string, -1))?;
    stylesheet.define_method("apply", method!(stylesheet_apply_to_string, -1))?;
    stylesheet.define_method("apply_to", method!(stylesheet_apply_to, -1))?;
    stylesheet.define_method("stream_records", method!(stylesheet_stream_records, -1))?;

    let schema_aware = native.define_class("SchemaAwareStylesheet", ruby.class_object())?;
    schema_aware.define_singleton_method("compile", function!(schema_aware_compile, 2))?;

    native.define_module_function("xslt_supported?", function!(xslt_supported, 0))?;
    native.define_module_function("xslt_capabilities", function!(xslt_capabilities, 0))?;

    let _ = ruby;

    Ok(())
}
