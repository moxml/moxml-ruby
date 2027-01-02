//! XSLT face: compiled stylesheets, params, extension functions,
//! record-window streaming, XSLT 3.0 streaming mode, schema-aware
//! compilation/validation, capabilities.

use std::cell::RefCell;
use std::collections::HashMap;

use magnus::scan_args::scan_args;
use magnus::value::Opaque;
use magnus::{function, method, prelude::*, Error, RHash, RString, Ruby, TryConvert, Value};
use moxml::pipeline::Selector;
use moxml::xslt::{
    CompileOptions, RecordStreamer, SchemaAwareStylesheet, StreamOptions, Stylesheet,
    TransformOptions, ValidationMode,
};

use crate::convert::{self, Opts};
use crate::{fast_document, fast_node, lock_doc, SendBox};

fn xslt_err(ruby: &Ruby, error: moxml::document::Error) -> Error {
    match error {
        moxml::document::Error::Catalog(catalog) => crate::catalog::catalog_error(ruby, catalog),
        other => convert::class_error(ruby, "Moxml::Native::XsltError", other.to_string()),
    }
}

fn xslt_msg(ruby: &Ruby, message: impl Into<String>) -> Error {
    convert::class_error(ruby, "Moxml::Native::XsltError", message)
}

// ---- compiled stylesheets ------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::Stylesheet", free_immediately)]
pub(crate) struct StylesheetHandle {
    inner: SendBox<parking_lot::Mutex<Option<Stylesheet>>>,
}

#[magnus::wrap(class = "Moxml::Native::SchemaAwareStylesheet", free_immediately)]
pub(crate) struct SchemaAwareStylesheetHandle {
    inner: SendBox<SchemaAwareStylesheet>,
}

fn wrap_stylesheet(sheet: Stylesheet) -> StylesheetHandle {
    StylesheetHandle {
        inner: SendBox(parking_lot::Mutex::new(Some(sheet))),
    }
}

fn stylesheet_self<'a>(ruby: &Ruby, value: Value) -> Result<&'a StylesheetHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Stylesheet",
        )
    })
}

fn schema_aware_self<'a>(
    ruby: &Ruby,
    value: Value,
) -> Result<&'a SchemaAwareStylesheetHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::SchemaAwareStylesheet",
        )
    })
}

fn with_sheet<T>(
    ruby: &Ruby,
    rb_self_value: Value,
    f: impl FnOnce(&Stylesheet) -> Result<T, Error>,
) -> Result<T, Error> {
    let handle = stylesheet_self(ruby, rb_self_value)?;
    let guard = handle.inner.0.lock();
    let sheet = guard.as_ref().ok_or_else(|| {
        xslt_msg(
            ruby,
            "stylesheet was already converted into a SchemaAwareStylesheet",
        )
    })?;
    f(sheet)
}

fn with_schema_aware<T>(
    ruby: &Ruby,
    rb_self_value: Value,
    f: impl FnOnce(&Stylesheet) -> Result<T, Error>,
) -> Result<T, Error> {
    let handle = schema_aware_self(ruby, rb_self_value)?;
    f(handle.inner.0.as_stylesheet())
}

// ---- compile options / schema resolver bridge ----------------------------

struct ResolverBridge {
    callable: Option<Opaque<Value>>,
    failure: RefCell<Option<String>>,
}

impl ResolverBridge {
    fn new(callable: Option<Value>) -> ResolverBridge {
        ResolverBridge {
            callable: callable.filter(|value| !value.is_nil()).map(Opaque::from),
            failure: RefCell::new(None),
        }
    }

    fn active(&self) -> bool {
        self.callable.is_some()
    }

    fn resolve(&self, location: &str, base: Option<&str>) -> Option<Vec<u8>> {
        let opaque = self.callable?;
        let ruby = match Ruby::get() {
            Ok(ruby) => ruby,
            Err(_) => {
                *self.failure.borrow_mut() =
                    Some("schema resolver called off the Ruby thread".to_string());
                return None;
            }
        };
        let target = ruby.get_inner(opaque);
        let location_value = ruby.str_new(location).as_value();
        let base_value = match base {
            Some(base) => ruby.str_new(base).as_value(),
            None => ruby.qnil().as_value(),
        };
        match target.funcall::<_, _, Value>("call", (location_value, base_value)) {
            Ok(result) => {
                if result.is_nil() {
                    None
                } else if let Some(string) = RString::from_value(result) {
                    Some(unsafe { string.as_slice().to_vec() })
                } else {
                    match String::try_convert(result) {
                        Ok(text) => Some(text.into_bytes()),
                        Err(error) => {
                            *self.failure.borrow_mut() =
                                Some(format!("returned a non-string value: {error}"));
                            None
                        }
                    }
                }
            }
            Err(error) => {
                *self.failure.borrow_mut() = Some(format!("raised during resolution: {error}"));
                None
            }
        }
    }

    fn error(&self, ruby: &Ruby) -> Option<Error> {
        self.failure
            .borrow()
            .as_ref()
            .map(|message| xslt_msg(ruby, format!("schema resolver {message}")))
    }
}

fn apply_compile_options<'a>(
    compile_opts: CompileOptions<'a>,
    ruby: &Ruby,
    opts: &Opts,
    base_uri: &'a Option<String>,
    catalog: &'a Option<moxml::catalog::Resolver>,
    bridge: &'a ResolverBridge,
    closure: &'a moxml::xslt::SchemaResolver<'a>,
) -> Result<CompileOptions<'a>, Error> {
    let mut out = compile_opts;
    if let Some(base) = base_uri.as_deref() {
        out = out.base_uri(base);
    }
    if opts.bool("xsd11", false)? {
        out = out.xsd11(true);
    }
    if let Some(resolver) = catalog.as_ref() {
        out = out.catalog(resolver);
    }
    if bridge.active() {
        out = out.schema_resolver(closure);
    }
    let _ = ruby;
    Ok(out)
}

fn catalog_option(ruby: &Ruby, opts: &Opts) -> Result<Option<moxml::catalog::Resolver>, Error> {
    match opts.get("catalog") {
        Some(value) => crate::catalog::resolver_from_value(ruby, value),
        None => Ok(None),
    }
}

fn compile_plain(ruby: &Ruby, args: &[Value], from_file: bool) -> Result<StylesheetHandle, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (source,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let base_uri = opts.opt_string("base_uri")?;
    let catalog = catalog_option(ruby, &opts)?;
    let bridge = ResolverBridge::new(opts.get("resolver"));
    let closure =
        |location: &str, base: Option<&str>| -> Option<Vec<u8>> { bridge.resolve(location, base) };
    let compile_opts = apply_compile_options(
        CompileOptions::new(),
        ruby,
        &opts,
        &base_uri,
        &catalog,
        &bridge,
        &closure,
    )?;
    let result = if from_file {
        Stylesheet::compile_file_with_options(&source, &compile_opts)
    } else {
        Stylesheet::compile_with_options(&source, &compile_opts)
    };
    if let Some(error) = bridge.error(ruby) {
        return Err(error);
    }
    let sheet = result.map_err(|error| xslt_err(ruby, error))?;
    Ok(wrap_stylesheet(sheet))
}

fn stylesheet_compile(ruby: &Ruby, source: String) -> Result<StylesheetHandle, Error> {
    let sheet = Stylesheet::compile(&source).map_err(|error| xslt_err(ruby, error))?;
    Ok(wrap_stylesheet(sheet))
}

fn stylesheet_compile_file(ruby: &Ruby, path: String) -> Result<StylesheetHandle, Error> {
    let sheet = Stylesheet::compile_file(&path).map_err(|error| xslt_err(ruby, error))?;
    Ok(wrap_stylesheet(sheet))
}

fn stylesheet_compile_with_options(ruby: &Ruby, args: &[Value]) -> Result<StylesheetHandle, Error> {
    compile_plain(ruby, args, false)
}

fn stylesheet_compile_file_with_options(
    ruby: &Ruby,
    args: &[Value],
) -> Result<StylesheetHandle, Error> {
    compile_plain(ruby, args, true)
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
            if crate::typed_xslt::looks_like_typed_functions(ruby, value)? {
                let functions =
                    crate::typed_xslt::typed_functions_from_ruby(ruby, Some(value))?;
                out = out.with_typed_functions(&functions);
            } else {
                let functions = crate::extension_functions_from_ruby(ruby, Some(value))?;
                out = out.with_functions(&functions);
            }
        }
    }
    if let Some(value) = opts.get("typed_functions") {
        if !value.is_nil() {
            let functions = crate::typed_xslt::typed_functions_from_ruby(ruby, Some(value))?;
            out = out.with_typed_functions(&functions);
        }
    }
    Ok(out)
}

fn stream_options(ruby: &Ruby, opts: &Opts) -> Result<StreamOptions, Error> {
    let mut out = StreamOptions::new();
    if let Some(value) = opts.opt_bool("require_streamable")? {
        out = out.with_require_streamable(value);
    }
    if let Some(value) = opts.opt_usize("output_chunk")? {
        out = out.with_output_chunk(value);
    }
    if let Some(value) = opts.opt_usize("capture_limit")? {
        out = out.with_capture_limit(value);
    }
    let _ = ruby;
    Ok(out)
}

fn validation_mode(ruby: &Ruby, value: Option<Value>) -> Result<ValidationMode, Error> {
    let Some(value) = value else {
        return Ok(ValidationMode::Strict);
    };
    let name = convert::value_to_string(value)?;
    match name.as_str() {
        "strict" => Ok(ValidationMode::Strict),
        "lax" => Ok(ValidationMode::Lax),
        other => Err(Error::new(
            ruby.exception_arg_error(),
            format!("validation mode must be :strict or :lax (got {other:?})"),
        )),
    }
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

fn transform_with_documents(
    ruby: &Ruby,
    sheet: &Stylesheet,
    doc_value: Value,
    options: &TransformOptions,
) -> Result<(String, HashMap<String, String>), Error> {
    let mut documents: HashMap<String, String> = HashMap::new();
    let output = with_doc_result(ruby, doc_value, |doc| {
        sheet
            .apply_to_string_with_options_and_documents(doc, options, &mut documents)
            .map_err(|error| xslt_err(ruby, error))
    })?;
    Ok((output, documents))
}

fn fill_documents_hash(
    ruby: &Ruby,
    target: Value,
    documents: &HashMap<String, String>,
) -> Result<(), Error> {
    let hash = RHash::from_value(target).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "documents must be a Hash (href => serialized string)",
        )
    })?;
    for (href, content) in documents {
        hash.aset(href.as_str(), content.as_str())?;
    }
    Ok(())
}

fn apply_to_string_on(ruby: &Ruby, sheet: &Stylesheet, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (doc_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = transform_options(ruby, &opts)?;
    if let Some(target) = opts.get("documents") {
        let (output, documents) = transform_with_documents(ruby, sheet, doc_value, &options)?;
        fill_documents_hash(ruby, target, &documents)?;
        return Ok(output);
    }
    with_doc_result(ruby, doc_value, |doc| {
        sheet
            .apply_to_string_with_options(doc, &options)
            .map_err(|error| xslt_err(ruby, error))
    })
}

fn apply_to_string_with_documents_on(
    ruby: &Ruby,
    sheet: &Stylesheet,
    args: &[Value],
) -> Result<RHash, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (doc_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = transform_options(ruby, &opts)?;
    let (output, documents) = transform_with_documents(ruby, sheet, doc_value, &options)?;
    let result = ruby.hash_new();
    result.aset(ruby.to_symbol("output"), output.as_str())?;
    let collected = ruby.hash_new_capa(documents.len());
    for (href, content) in &documents {
        collected.aset(href.as_str(), content.as_str())?;
    }
    result.aset(ruby.to_symbol("documents"), collected)?;
    Ok(result)
}

fn apply_to_on(
    ruby: &Ruby,
    sheet: &Stylesheet,
    args: &[Value],
) -> Result<crate::DocumentHandle, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (doc_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = transform_options(ruby, &opts)?;
    let result = with_doc_result(ruby, doc_value, |doc| {
        sheet
            .apply_to_with_options(doc, &options)
            .map_err(|error| xslt_err(ruby, error))
    })?;
    Ok(crate::DocumentHandle::from_document(result, None))
}

fn stream_records_on(ruby: &Ruby, sheet: &Stylesheet, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(String, String), (), (), (), RHash, ()>(args)?;
    let (source, selector_text): (String, String) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;

    let selector = Selector::parse(&selector_text).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::SelectorError", error.to_string())
    })?;
    let mut streamer = RecordStreamer::new(sheet, selector);
    if let Some(value) = opts.get("params") {
        if !value.is_nil() {
            let params = convert::hash_to_strings(value)?;
            streamer = streamer.with_params(&params);
        }
    }
    if let Some(value) = opts.get("functions") {
        if !value.is_nil() {
            if crate::typed_xslt::looks_like_typed_functions(ruby, value)? {
                let functions =
                    crate::typed_xslt::typed_functions_from_ruby(ruby, Some(value))?;
                streamer = streamer.with_typed_functions(&functions);
            } else {
                let functions = crate::extension_functions_from_ruby(ruby, Some(value))?;
                streamer = streamer.with_functions(&functions);
            }
        }
    }
    if let Some(value) = opts.get("typed_functions") {
        if !value.is_nil() {
            let functions = crate::typed_xslt::typed_functions_from_ruby(ruby, Some(value))?;
            streamer = streamer.with_typed_functions(&functions);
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
    let result = streamer
        .run(source.as_bytes(), &mut output)
        .map_err(|error| {
            convert::class_error(ruby, "Moxml::Native::XsltError", error.to_string())
        })?;
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("output"), ruby.str_from_slice(&output))?;
    hash.aset(ruby.to_symbol("records"), result.records)?;
    hash.aset(ruby.to_symbol("bytes_written"), result.bytes_written)?;
    hash.aset(
        ruby.to_symbol("largest_record_bytes"),
        result.largest_record_bytes,
    )?;
    hash.aset(ruby.to_symbol("bytes_in"), result.bytes_in)?;
    hash.aset(
        ruby.to_symbol("peak_buffered_bytes"),
        result.peak_buffered_bytes,
    )?;
    Ok(hash)
}

fn validate_source_on(ruby: &Ruby, sheet: &Stylesheet, args: &[Value]) -> Result<bool, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (doc_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let mode = validation_mode(ruby, opts.get("mode"))?;
    with_doc_result(ruby, doc_value, |doc| {
        sheet
            .validate_source_with_mode(doc, mode)
            .map_err(|error| xslt_err(ruby, error))
    })?;
    Ok(true)
}

fn apply_stream_on(
    ruby: &Ruby,
    sheet: &Stylesheet,
    source: String,
    opts: &Opts,
) -> Result<RString, Error> {
    let options = stream_options(ruby, opts)?;
    let mut output: Vec<u8> = Vec::new();
    sheet
        .apply_stream(&source, &mut output, &options)
        .map_err(|error| xslt_err(ruby, error))?;
    Ok(ruby.str_from_slice(&output))
}

fn apply_stream_file_on(
    ruby: &Ruby,
    sheet: &Stylesheet,
    path: String,
    opts: &Opts,
) -> Result<RString, Error> {
    let options = stream_options(ruby, opts)?;
    let mut output: Vec<u8> = Vec::new();
    sheet
        .apply_stream_file(&path, &mut output, &options)
        .map_err(|error| xslt_err(ruby, error))?;
    Ok(ruby.str_from_slice(&output))
}

fn apply_to_writer_on(ruby: &Ruby, sheet: &Stylesheet, args: &[Value]) -> Result<RString, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (doc_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = stream_options(ruby, &opts)?;
    let mut output: Vec<u8> = Vec::new();
    with_doc_result(ruby, doc_value, |doc| {
        sheet
            .apply_to_writer(doc, &mut output, &options)
            .map_err(|error| xslt_err(ruby, error))
    })?;
    Ok(ruby.str_from_slice(&output))
}

// ---- Stylesheet instance methods -----------------------------------------

fn stylesheet_apply_to_string(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    with_sheet(ruby, rb_self_value, |sheet| {
        apply_to_string_on(ruby, sheet, args)
    })
}

fn stylesheet_apply_to_string_with_documents(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RHash, Error> {
    with_sheet(ruby, rb_self_value, |sheet| {
        apply_to_string_with_documents_on(ruby, sheet, args)
    })
}

fn stylesheet_apply_to(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<crate::DocumentHandle, Error> {
    with_sheet(ruby, rb_self_value, |sheet| apply_to_on(ruby, sheet, args))
}

fn stylesheet_stream_records(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RHash, Error> {
    with_sheet(ruby, rb_self_value, |sheet| {
        stream_records_on(ruby, sheet, args)
    })
}

fn stylesheet_is_schema_aware(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    with_sheet(ruby, rb_self_value, |sheet| Ok(sheet.is_schema_aware()))
}

fn stylesheet_validate_source(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<bool, Error> {
    with_sheet(ruby, rb_self_value, |sheet| {
        validate_source_on(ruby, sheet, args)
    })
}

fn stylesheet_check_streamable(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    with_sheet(ruby, rb_self_value, |sheet| {
        sheet
            .check_streamable()
            .map_err(|error| xslt_err(ruby, error))?;
        Ok(true)
    })
}

fn stylesheet_into_schema_aware(
    ruby: &Ruby,
    rb_self_value: Value,
) -> Result<SchemaAwareStylesheetHandle, Error> {
    let handle = stylesheet_self(ruby, rb_self_value)?;
    let mut guard = handle.inner.0.lock();
    let is_aware = guard
        .as_ref()
        .ok_or_else(|| xslt_msg(ruby, "stylesheet was already converted"))?
        .is_schema_aware();
    if !is_aware {
        return Err(xslt_msg(
            ruby,
            "stylesheet is not schema-aware (no xsl:import-schema or xsl:mode typed=\"yes\")",
        ));
    }
    let sheet = guard.take().expect("checked above");
    drop(guard);
    let aware = sheet
        .into_schema_aware()
        .map_err(|error| xslt_err(ruby, error))?;
    Ok(SchemaAwareStylesheetHandle {
        inner: SendBox(aware),
    })
}

fn stylesheet_apply_stream(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RString, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (source,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    with_sheet(ruby, rb_self_value, |sheet| {
        apply_stream_on(ruby, sheet, source.clone(), &opts)
    })
}

fn stylesheet_apply_stream_file(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RString, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (path,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    with_sheet(ruby, rb_self_value, |sheet| {
        apply_stream_file_on(ruby, sheet, path.clone(), &opts)
    })
}

fn stylesheet_apply_to_writer(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RString, Error> {
    with_sheet(ruby, rb_self_value, |sheet| {
        apply_to_writer_on(ruby, sheet, args)
    })
}

// ---- SchemaAwareStylesheet ------------------------------------------------

fn schema_aware_compile(
    ruby: &Ruby,
    schema: String,
    stylesheet: String,
) -> Result<SchemaAwareStylesheetHandle, Error> {
    let sheet = SchemaAwareStylesheet::compile(&schema, &stylesheet)
        .map_err(|error| xslt_err(ruby, error))?;
    Ok(SchemaAwareStylesheetHandle {
        inner: SendBox(sheet),
    })
}

fn schema_aware_compile_with_options(
    ruby: &Ruby,
    args: &[Value],
) -> Result<SchemaAwareStylesheetHandle, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (stylesheet,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let base_uri = opts.opt_string("base_uri")?;
    let catalog = catalog_option(ruby, &opts)?;
    let bridge = ResolverBridge::new(opts.get("resolver"));
    let closure =
        |location: &str, base: Option<&str>| -> Option<Vec<u8>> { bridge.resolve(location, base) };
    let compile_opts = apply_compile_options(
        CompileOptions::new(),
        ruby,
        &opts,
        &base_uri,
        &catalog,
        &bridge,
        &closure,
    )?;
    let result = SchemaAwareStylesheet::compile_with_options(&stylesheet, &compile_opts);
    if let Some(error) = bridge.error(ruby) {
        return Err(error);
    }
    let sheet = result.map_err(|error| xslt_err(ruby, error))?;
    Ok(SchemaAwareStylesheetHandle {
        inner: SendBox(sheet),
    })
}

fn schema_aware_is_schema_aware(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    with_schema_aware(ruby, rb_self_value, |sheet| Ok(sheet.is_schema_aware()))
}

fn schema_aware_validate_source(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<bool, Error> {
    with_schema_aware(ruby, rb_self_value, |sheet| {
        validate_source_on(ruby, sheet, args)
    })
}

fn schema_aware_apply_to_string(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    with_schema_aware(ruby, rb_self_value, |sheet| {
        apply_to_string_on(ruby, sheet, args)
    })
}

fn schema_aware_apply_to_string_with_documents(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RHash, Error> {
    with_schema_aware(ruby, rb_self_value, |sheet| {
        apply_to_string_with_documents_on(ruby, sheet, args)
    })
}

fn schema_aware_apply_to(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<crate::DocumentHandle, Error> {
    with_schema_aware(ruby, rb_self_value, |sheet| apply_to_on(ruby, sheet, args))
}

fn schema_aware_stream_records(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RHash, Error> {
    with_schema_aware(ruby, rb_self_value, |sheet| {
        stream_records_on(ruby, sheet, args)
    })
}

fn schema_aware_check_streamable(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    with_schema_aware(ruby, rb_self_value, |sheet| {
        sheet
            .check_streamable()
            .map_err(|error| xslt_err(ruby, error))?;
        Ok(true)
    })
}

fn schema_aware_apply_stream(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RString, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (source,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    with_schema_aware(ruby, rb_self_value, |sheet| {
        apply_stream_on(ruby, sheet, source.clone(), &opts)
    })
}

fn schema_aware_apply_stream_file(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RString, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (path,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    with_schema_aware(ruby, rb_self_value, |sheet| {
        apply_stream_file_on(ruby, sheet, path.clone(), &opts)
    })
}

fn schema_aware_apply_to_writer(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RString, Error> {
    with_schema_aware(ruby, rb_self_value, |sheet| {
        apply_to_writer_on(ruby, sheet, args)
    })
}

// ---- capabilities --------------------------------------------------------

fn xslt_supported() -> bool {
    moxml::xslt::supported()
}

fn xslt_schema_aware_supported() -> bool {
    moxml::xslt::schema_aware_supported()
}

fn xslt_capabilities(ruby: &Ruby) -> Result<RHash, Error> {
    let caps = moxml::xslt::capabilities();
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("transform"), caps.transform)?;
    hash.aset(ruby.to_symbol("params"), caps.params)?;
    hash.aset(
        ruby.to_symbol("extension_functions"),
        caps.extension_functions,
    )?;
    hash.aset(
        ruby.to_symbol("typed_extension_functions"),
        caps.typed_extension_functions,
    )?;
    hash.aset(ruby.to_symbol("result_documents"), caps.result_documents)?;
    hash.aset(ruby.to_symbol("result_streaming"), caps.result_streaming)?;
    hash.aset(
        ruby.to_symbol("record_window_streaming"),
        caps.record_window_streaming,
    )?;
    hash.aset(ruby.to_symbol("schema_aware"), caps.schema_aware)?;
    hash.aset(ruby.to_symbol("streaming_mode"), caps.streaming_mode)?;
    Ok(hash)
}

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let stylesheet = native.define_class("Stylesheet", ruby.class_object())?;
    stylesheet.define_singleton_method("compile", function!(stylesheet_compile, 1))?;
    stylesheet.define_singleton_method("compile_file", function!(stylesheet_compile_file, 1))?;
    stylesheet.define_singleton_method(
        "compile_with_options",
        function!(stylesheet_compile_with_options, -1),
    )?;
    stylesheet.define_singleton_method(
        "compile_file_with_options",
        function!(stylesheet_compile_file_with_options, -1),
    )?;
    stylesheet.define_method("apply_to_string", method!(stylesheet_apply_to_string, -1))?;
    stylesheet.define_method(
        "apply_to_string_with_documents",
        method!(stylesheet_apply_to_string_with_documents, -1),
    )?;
    stylesheet.define_method("apply", method!(stylesheet_apply_to, -1))?;
    stylesheet.define_method("apply_to", method!(stylesheet_apply_to, -1))?;
    stylesheet.define_method(
        "apply_to_string_with_functions",
        method!(stylesheet_apply_to_string, -1),
    )?;
    stylesheet.define_method(
        "apply_to_string_with_typed_functions",
        method!(stylesheet_apply_to_string, -1),
    )?;
    stylesheet.define_method(
        "apply_with_functions",
        method!(stylesheet_apply_to, -1),
    )?;
    stylesheet.define_method(
        "apply_with_typed_functions",
        method!(stylesheet_apply_to, -1),
    )?;
    stylesheet.define_method("stream_records", method!(stylesheet_stream_records, -1))?;
    stylesheet.define_method("is_schema_aware?", method!(stylesheet_is_schema_aware, 0))?;
    stylesheet.define_method("schema_aware?", method!(stylesheet_is_schema_aware, 0))?;
    stylesheet.define_method("validate_source", method!(stylesheet_validate_source, -1))?;
    stylesheet.define_method("check_streamable", method!(stylesheet_check_streamable, 0))?;
    stylesheet.define_method(
        "into_schema_aware",
        method!(stylesheet_into_schema_aware, 0),
    )?;
    stylesheet.define_method("apply_stream", method!(stylesheet_apply_stream, -1))?;
    stylesheet.define_method(
        "apply_stream_file",
        method!(stylesheet_apply_stream_file, -1),
    )?;
    stylesheet.define_method("apply_to_writer", method!(stylesheet_apply_to_writer, -1))?;

    let schema_aware = native.define_class("SchemaAwareStylesheet", ruby.class_object())?;
    schema_aware.define_singleton_method("compile", function!(schema_aware_compile, 2))?;
    schema_aware.define_singleton_method(
        "compile_with_options",
        function!(schema_aware_compile_with_options, -1),
    )?;
    schema_aware.define_method("is_schema_aware?", method!(schema_aware_is_schema_aware, 0))?;
    schema_aware.define_method("schema_aware?", method!(schema_aware_is_schema_aware, 0))?;
    schema_aware.define_method("validate_source", method!(schema_aware_validate_source, -1))?;
    schema_aware.define_method("apply_to_string", method!(schema_aware_apply_to_string, -1))?;
    schema_aware.define_method(
        "apply_to_string_with_documents",
        method!(schema_aware_apply_to_string_with_documents, -1),
    )?;
    schema_aware.define_method("apply", method!(schema_aware_apply_to, -1))?;
    schema_aware.define_method("apply_to", method!(schema_aware_apply_to, -1))?;
    schema_aware.define_method(
        "apply_to_string_with_functions",
        method!(schema_aware_apply_to_string, -1),
    )?;
    schema_aware.define_method(
        "apply_to_string_with_typed_functions",
        method!(schema_aware_apply_to_string, -1),
    )?;
    schema_aware.define_method(
        "apply_with_functions",
        method!(schema_aware_apply_to, -1),
    )?;
    schema_aware.define_method(
        "apply_with_typed_functions",
        method!(schema_aware_apply_to, -1),
    )?;
    schema_aware.define_method("stream_records", method!(schema_aware_stream_records, -1))?;
    schema_aware.define_method(
        "check_streamable",
        method!(schema_aware_check_streamable, 0),
    )?;
    schema_aware.define_method("apply_stream", method!(schema_aware_apply_stream, -1))?;
    schema_aware.define_method(
        "apply_stream_file",
        method!(schema_aware_apply_stream_file, -1),
    )?;
    schema_aware.define_method("apply_to_writer", method!(schema_aware_apply_to_writer, -1))?;

    native.define_module_function("xslt_supported?", function!(xslt_supported, 0))?;
    native.define_module_function(
        "xslt_schema_aware_supported?",
        function!(xslt_schema_aware_supported, 0),
    )?;
    native.define_module_function("xslt_capabilities", function!(xslt_capabilities, 0))?;

    let _ = ruby;

    Ok(())
}
