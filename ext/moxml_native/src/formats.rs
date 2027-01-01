//! Format faces over moxml-rs: JSON (strict, tokens, JSON Lines), YAML
//! (document model, streams), TOML (document model, spans, diagnostics)
//! and CBOR (deterministic encode, diagnostic notation).

use magnus::scan_args::scan_args;
use magnus::{
    function, method, prelude::*, Error, RArray, RHash, RString, Ruby, TryConvert,
    Value,
};
use moxml::formats::{json as json_face, toml as toml_face, yaml as yaml_face};

use crate::convert::{self, Opts};
use crate::SendBox;

fn format_err(ruby: &Ruby, message: impl Into<String>) -> Error {
    convert::class_error(ruby, "Moxml::Native::FormatError", message.into())
}

fn ruby_bytes(value: Value) -> Result<Vec<u8>, Error> {
    let ruby = Ruby::get_with(value);
    if let Some(string) = RString::from_value(value) {
        return Ok(unsafe { string.as_slice().to_vec() });
    }
    let text = convert::value_to_string(value)?;
    let _ = ruby;
    Ok(text.into_bytes())
}

fn parse_opts_json(ruby: &Ruby, opts: &Opts) -> Result<json_face::ParseOptions, Error> {
    use json_face::{DuplicateKeys, NonFinitePolicy, ParseOptions};
    let strict = opts.bool("strict", true)?;
    let allow_duplicate = opts.bool("allow_duplicate_key", false)?;
    let non_finite = match opts.string("non_finite", "reject")?.as_str() {
        "reject" | "error" => NonFinitePolicy::Reject,
        "allow" => NonFinitePolicy::Allow,
        other => {
            return Err(Error::new(
                ruby.exception_arg_error(),
                format!("non_finite must be :reject or :allow (got {other:?})"),
            ))
        }
    };
    let duplicate_keys = if allow_duplicate {
        DuplicateKeys::LastWins
    } else if strict {
        DuplicateKeys::Reject
    } else {
        DuplicateKeys::LastWins
    };
    let mut out = ParseOptions::new()
        .with_duplicate_keys(if non_finite == NonFinitePolicy::Allow {
            DuplicateKeys::LastWins
        } else {
            duplicate_keys
        })
        .with_non_finite(non_finite);
    if let Some(depth) = opts.opt_usize("max_depth")? {
        out = out.with_max_depth(depth);
    }
    if opts.bool("raw_tokens", false)? {
        out = out.with_raw_tokens(true);
    }
    Ok(out)
}

fn json_error_message(error: &json_face::JsonError) -> String {
    let kind = match error.kind {
        json_face::JsonErrorKind::Parse => "parse",
        json_face::JsonErrorKind::DuplicateKey => "duplicate_key",
        json_face::JsonErrorKind::NonFinite => "non_finite",
        json_face::JsonErrorKind::DepthLimit => "depth_limit",
        _ => "other",
    };
    let mut out = format!("{kind}: {}", error.message);
    if error.line > 0 {
        out.push_str(&format!(" (line {}, column {})", error.line, error.column));
    }
    if let Some(offset) = error.offset {
        out.push_str(&format!(" at byte {offset}"));
    }
    if let Some(path) = &error.path {
        out.push_str(&format!(" path {path}"));
    }
    if let Some(duplicate) = &error.duplicate {
        out.push_str(&format!(
            " [key {:?}: lines {} and {}]",
            duplicate.key, duplicate.first.line, duplicate.second.line
        ));
    }
    out
}

fn json_span_hash(ruby: &Ruby, span: &json_face::Span) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("start"), span.start)?;
    hash.aset(ruby.to_symbol("end"), span.end)?;
    hash.aset(ruby.to_symbol("line"), span.line)?;
    hash.aset(ruby.to_symbol("column"), span.column)?;
    hash.aset(ruby.to_symbol("end_line"), span.end_line)?;
    hash.aset(ruby.to_symbol("end_column"), span.end_column)?;
    Ok(hash)
}

fn json_token_hash(ruby: &Ruby, token: &json_face::RawToken) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(
        ruby.to_symbol("kind"),
        match token.kind {
            json_face::RawTokenKind::String => "string",
            json_face::RawTokenKind::Number => "number",
        },
    )?;
    hash.aset(ruby.to_symbol("raw"), token.raw.as_str())?;
    hash.aset(ruby.to_symbol("span"), json_span_hash(ruby, &token.span)?)?;
    hash.aset(ruby.to_symbol("path"), token.path.as_str())?;
    hash.aset(ruby.to_symbol("key"), token.key)?;
    Ok(hash)
}

fn json_parse(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (input,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let parse_opts = parse_opts_json(ruby, &opts)?;
    let document = json_face::parse_document(&input, &parse_opts)
        .map_err(|error| format_err(ruby, json_error_message(&error)))?;
    convert::yep_value_to_ruby(ruby, &document.value)
}

fn json_parse_document(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (input,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let parse_opts = parse_opts_json(ruby, &opts)?;
    let document = json_face::parse_document(&input, &parse_opts)
        .map_err(|error| format_err(ruby, json_error_message(&error)))?;
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("value"), convert::yep_value_to_ruby(ruby, &document.value)?)?;
    let tokens = ruby.ary_new_capa(document.tokens.len());
    for token in &document.tokens {
        tokens.push(json_token_hash(ruby, token)?)?;
    }
    hash.aset(ruby.to_symbol("tokens"), tokens)?;
    Ok(hash)
}

fn json_tokenize(ruby: &Ruby, args: &[Value]) -> Result<RArray, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (input,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let parse_opts = parse_opts_json(ruby, &opts)?.with_raw_tokens(true);
    let document = json_face::parse_document(&input, &parse_opts)
        .map_err(|error| format_err(ruby, json_error_message(&error)))?;
    let array = ruby.ary_new_capa(document.tokens.len());
    for token in &document.tokens {
        array.push(json_token_hash(ruby, token)?)?;
    }
    Ok(array)
}

fn json_parse_lines(ruby: &Ruby, args: &[Value]) -> Result<RArray, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (input,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let parse = parse_opts_json(ruby, &opts)?;
    let blank_lines = match opts.string("blank_lines", "skip")?.as_str() {
        "skip" => json_face::BlankLines::Skip,
        "reject" => json_face::BlankLines::Reject,
        other => {
            return Err(Error::new(
                ruby.exception_arg_error(),
                format!("blank_lines must be :skip or :reject (got {other:?})"),
            ))
        }
    };
    let options = json_face::JsonLinesOptions {
        parse,
        blank_lines,
        max_line_bytes: opts.opt_usize("max_line_bytes")?,
        max_documents: opts.opt_usize("max_documents")?,
    };
    let lines = json_face::parse_lines_with(&input, &options)
        .map_err(|error| format_err(ruby, error.to_string()))?;
    let array = ruby.ary_new_capa(lines.len());
    for line in &lines {
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("line"), line.line)?;
        hash.aset(ruby.to_symbol("span"), json_span_hash(ruby, &line.span)?)?;
        hash.aset(ruby.to_symbol("value"), convert::yep_value_to_ruby(ruby, &line.value)?)?;
        let tokens = ruby.ary_new_capa(line.tokens.len());
        for token in &line.tokens {
            tokens.push(json_token_hash(ruby, token)?)?;
        }
        hash.aset(ruby.to_symbol("tokens"), tokens)?;
        array.push(hash)?;
    }
    Ok(array)
}

fn json_serialize(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let non_finite = match opts.string("non_finite", "reject")?.as_str() {
        "reject" | "error" => json_face::NonFinitePolicy::Reject,
        "allow" => json_face::NonFinitePolicy::Allow,
        other => {
            return Err(Error::new(
                ruby.exception_arg_error(),
                format!("non_finite must be :reject or :allow (got {other:?})"),
            ))
        }
    };
    let value = convert::ruby_to_yep_value(value)?;
    json_face::serialize_checked(&value, &json_face::SerializeOptions::new(), non_finite)
        .map_err(|error| format_err(ruby, json_error_message(&error)))
}

fn json_format_number(ruby: &Ruby, number: f64) -> Result<String, Error> {
    json_face::format_number(number).map_err(|error| format_err(ruby, json_error_message(&error)))
}

fn json_escape_string(ruby: &Ruby, text: String) -> Result<String, Error> {
    json_face::escape_string(&text).map_err(|error| format_err(ruby, json_error_message(&error)))
}

// ---- YAML -----------------------------------------------------------------

fn yaml_span_hash(ruby: &Ruby, span: &yaml_face::Span) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("start_line"), span.start_line)?;
    hash.aset(ruby.to_symbol("start_column"), span.start_column)?;
    hash.aset(ruby.to_symbol("end_line"), span.end_line)?;
    hash.aset(ruby.to_symbol("end_column"), span.end_column)?;
    Ok(hash)
}

fn yaml_node_hash(ruby: &Ruby, node: &yaml_face::YamlNode) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(
        ruby.to_symbol("kind"),
        match &node.kind {
            yaml_face::YamlNodeKind::Scalar(_) => "scalar",
            yaml_face::YamlNodeKind::Sequence(_) => "sequence",
            yaml_face::YamlNodeKind::Mapping(_) => "mapping",
            yaml_face::YamlNodeKind::Alias(_) => "alias",
        },
    )?;
    hash.aset(ruby.to_symbol("scalar"), node.scalar())?;
    hash.aset(ruby.to_symbol("alias"), node.alias())?;
    hash.aset(ruby.to_symbol("tag"), node.tag.as_deref())?;
    hash.aset(ruby.to_symbol("tag_id"), node.tag_id.map(|t| format!("{t:?}")))?;
    hash.aset(ruby.to_symbol("anchor"), node.anchor.as_deref())?;
    hash.aset(ruby.to_symbol("style"), format!("{:?}", node.style).to_lowercase())?;
    hash.aset(ruby.to_symbol("flow"), node.flow)?;
    hash.aset(ruby.to_symbol("merge_key"), node.is_merge_key())?;
    hash.aset(ruby.to_symbol("span"), yaml_span_hash(ruby, &node.span)?)?;
    match &node.kind {
        yaml_face::YamlNodeKind::Sequence(items) => {
            let array = ruby.ary_new_capa(items.len());
            for item in items {
                array.push(yaml_node_hash(ruby, item)?)?;
            }
            hash.aset(ruby.to_symbol("sequence"), array)?;
        }
        yaml_face::YamlNodeKind::Mapping(pairs) => {
            let array = ruby.ary_new_capa(pairs.len());
            for (key, val) in pairs {
                let pair = ruby.ary_new_capa(2);
                pair.push(yaml_node_hash(ruby, key)?)?;
                pair.push(yaml_node_hash(ruby, val)?)?;
                array.push(pair)?;
            }
            hash.aset(ruby.to_symbol("mapping"), array)?;
        }
        _ => {}
    }
    Ok(hash)
}

fn yaml_parse(ruby: &Ruby, input: String) -> Result<Value, Error> {
    let value = yaml_face::parse(&input)
        .map_err(|error| format_err(ruby, format!("yaml: {error}")))?;
    convert::yep_value_to_ruby(ruby, &value)
}

fn yaml_parse_stream(ruby: &Ruby, input: String) -> Result<RArray, Error> {
    let values = yaml_face::parse_stream(&input)
        .map_err(|error| format_err(ruby, format!("yaml: {error}")))?;
    let array = ruby.ary_new_capa(values.len());
    for value in &values {
        array.push(convert::yep_value_to_ruby(ruby, value)?)?;
    }
    Ok(array)
}

fn yaml_serialize(ruby: &Ruby, value: Value) -> Result<String, Error> {
    let value = convert::ruby_to_yep_value(value)?;
    yaml_face::serialize(&value).map_err(|error| format_err(ruby, format!("yaml: {error}")))
}

fn yaml_parse_documents(ruby: &Ruby, args: &[Value]) -> Result<RArray, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (input,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let schema = match opts.string("schema", "core12")?.as_str() {
        "core12" | "core_12" => yaml_face::YamlSchema::Core12,
        "compat11" | "compat_11" | "yaml11" => yaml_face::YamlSchema::Compat11,
        other => {
            return Err(Error::new(
                ruby.exception_arg_error(),
                format!("schema must be :core12 or :compat11 (got {other:?})"),
            ))
        }
    };
    let options = yaml_face::YamlStreamOptions {
        schema,
        max_documents: opts.opt_usize("max_documents")?,
        max_depth: opts.opt_usize("max_depth")?,
    };
    let documents = yaml_face::parse_documents_with(&input, &options)
        .map_err(|error| format_err(ruby, error.to_string()))?;
    let array = ruby.ary_new_capa(documents.len());
    for document in &documents {
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("index"), document.index)?;
        hash.aset(ruby.to_symbol("explicit_start"), document.explicit_start)?;
        hash.aset(ruby.to_symbol("explicit_end"), document.explicit_end)?;
        hash.aset(ruby.to_symbol("span"), yaml_span_hash(ruby, &document.span)?)?;
        match &document.root {
            Some(root) => hash.aset(ruby.to_symbol("root"), yaml_node_hash(ruby, root)?)?,
            None => hash.aset(ruby.to_symbol("root"), ruby.qnil())?,
        }
        array.push(hash)?;
    }
    Ok(array)
}

fn yaml_write_documents(ruby: &Ruby, values: Value) -> Result<String, Error> {
    let array = RArray::from_value(values).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "write_documents expects an Array of values",
        )
    })?;
    let mut parsed = Vec::with_capacity(array.len());
    for item in array {
        parsed.push(convert::ruby_to_yep_value(item)?);
    }
    let options = yeptris::EmitOptions::new().explicit_document_start(true);
    yaml_face::write_documents(&parsed, &options)
        .map_err(|error| format_err(ruby, format!("yaml: {error}")))
}

// ---- TOML -----------------------------------------------------------------

fn toml_load_options(opts: &Opts) -> Result<teptris::LoadOptions, Error> {
    let strict = match opts.opt_string("strict")? {
        Some(value) => value == "toml_1_0" || value == "1.0" || value == "true",
        None => opts.bool("strict_10", false)?,
    };
    Ok(teptris::LoadOptions::strict_toml_1_0(strict))
}

fn toml_parse(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (input,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let load = toml_load_options(&opts)?;
    let value = toml_face::parse_with(&input, &load)
        .map_err(|error| format_err(ruby, format!("toml: {error}")))?;
    convert::toml_value_to_ruby(ruby, &value)
}

fn toml_serialize(ruby: &Ruby, value: Value) -> Result<String, Error> {
    let value = convert::ruby_to_toml_value(value)?;
    toml_face::serialize(&value).map_err(|error| format_err(ruby, format!("toml: {error}")))
}

fn toml_serialize_json(ruby: &Ruby, value: Value) -> Result<String, Error> {
    let value = convert::ruby_to_toml_value(value)?;
    toml_face::serialize_json(&value).map_err(|error| format_err(ruby, format!("toml: {error}")))
}

#[magnus::wrap(class = "Moxml::Native::TomlDocument", free_immediately)]
pub(crate) struct TomlDocumentHandle {
    inner: SendBox<teptris::Document>,
}

fn toml_parse_document(ruby: &Ruby, args: &[Value]) -> Result<TomlDocumentHandle, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (input,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let load = toml_load_options(&opts)?;
    let document = toml_face::parse_document_with(&input, &load)
        .map_err(|error| format_err(ruby, format!("toml: {error}")))?;
    Ok(TomlDocumentHandle {
        inner: SendBox(document),
    })
}

fn toml_doc_to_string(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let handle: &TomlDocumentHandle = TryConvert::try_convert(rb_self_value)?;
    handle
        .inner
        .0
        .to_toml_string()
        .map_err(|error| format_err(ruby, format!("toml: {error}")))
}

fn toml_doc_to_json(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let handle: &TomlDocumentHandle = TryConvert::try_convert(rb_self_value)?;
    handle
        .inner
        .0
        .to_json_string()
        .map_err(|error| format_err(ruby, format!("toml: {error}")))
}

fn toml_doc_to_json_natural(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let handle: &TomlDocumentHandle = TryConvert::try_convert(rb_self_value)?;
    handle
        .inner
        .0
        .to_json_natural_string()
        .map_err(|error| format_err(ruby, format!("toml: {error}")))
}

fn toml_doc_serialize_preserving(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let handle: &TomlDocumentHandle = TryConvert::try_convert(rb_self_value)?;
    toml_face::serialize_preserving(&handle.inner.0)
        .map_err(|error| format_err(ruby, format!("toml: {error}")))
}

fn toml_doc_to_value(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let handle: &TomlDocumentHandle = TryConvert::try_convert(rb_self_value)?;
    let value = handle
        .inner
        .0
        .to_value()
        .map_err(|error| format_err(ruby, format!("toml: {error}")))?;
    convert::toml_value_to_ruby(ruby, &value)
}

fn toml_span_hash(ruby: &Ruby, span: &teptris::Span) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(
        ruby.to_symbol("kind"),
        match span.kind {
            teptris::SpanKind::KeyValue => "key_value",
            teptris::SpanKind::Table => "table",
            teptris::SpanKind::TableArray => "table_array",
            teptris::SpanKind::Comment => "comment",
        },
    )?;
    hash.aset(ruby.to_symbol("start"), span.start)?;
    hash.aset(ruby.to_symbol("end"), span.end)?;
    hash.aset(ruby.to_symbol("line"), span.line)?;
    hash.aset(ruby.to_symbol("column"), span.column)?;
    hash.aset(ruby.to_symbol("key"), span.key.as_deref())?;
    hash.aset(ruby.to_symbol("key_start"), span.key_start)?;
    hash.aset(ruby.to_symbol("key_end"), span.key_end)?;
    hash.aset(ruby.to_symbol("value_start"), span.value_start)?;
    hash.aset(ruby.to_symbol("value_end"), span.value_end)?;
    Ok(hash)
}

fn toml_doc_sourcemap(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let handle: &TomlDocumentHandle = TryConvert::try_convert(rb_self_value)?;
    match toml_face::sourcemap(&handle.inner.0) {
        Some(spans) => {
            let array = ruby.ary_new_capa(spans.len());
            for span in &spans {
                array.push(toml_span_hash(ruby, span)?)?;
            }
            Ok(array.as_value())
        }
        None => Ok(ruby.qnil().as_value()),
    }
}

fn toml_doc_span(ruby: &Ruby, rb_self_value: Value, path: String) -> Result<Value, Error> {
    let handle: &TomlDocumentHandle = TryConvert::try_convert(rb_self_value)?;
    match toml_face::span(&handle.inner.0, &path) {
        Some((start, end)) => Ok(convert::range_hash(ruby, start, end).as_value()),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn toml_diagnostics(ruby: &Ruby, args: &[Value]) -> Result<RArray, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (input,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let load = toml_load_options(&opts)?;
    let diagnostics = toml_face::diagnostics_with(input.as_bytes(), &load);
    let array = ruby.ary_new_capa(diagnostics.len());
    for diag in &diagnostics {
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("status"), diag.status)?;
        hash.aset(ruby.to_symbol("line"), diag.line)?;
        hash.aset(ruby.to_symbol("column"), diag.column)?;
        hash.aset(ruby.to_symbol("message"), diag.message.as_str())?;
        hash.aset(ruby.to_symbol("start"), diag.span.0)?;
        hash.aset(ruby.to_symbol("end"), diag.span.1)?;
        array.push(hash)?;
    }
    Ok(array)
}

// ---- CBOR -----------------------------------------------------------------

fn cbor_decode(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (input,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let bytes = ruby_bytes(input)?;
    let options = moxml::cbor::DecodeOptions::new().strict(opts.bool("strict", false)?);
    let value = moxml::cbor::decode_with(&bytes, &options)
        .map_err(|error| format_err(ruby, format!("cbor: {error}")))?;
    convert::yep_value_to_ruby(ruby, &value)
}

fn cbor_encode(ruby: &Ruby, args: &[Value]) -> Result<RString, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let value = convert::ruby_to_yep_value(value)?;
    let options = moxml::cbor::EncodeOptions::new().canonical(opts.bool("canonical", true)?);
    let bytes = moxml::cbor::encode_with(&value, &options)
        .map_err(|error| format_err(ruby, format!("cbor: {error}")))?;
    let string = ruby.str_from_slice(&bytes);
    Ok(string)
}

fn cbor_diagnostic(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (input,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let bytes = ruby_bytes(input)?;
    moxml::cbor::diagnostic_with(&bytes, opts.bool("ascii_only", false)?)
        .map_err(|error| format_err(ruby, format!("cbor: {error}")))
}

fn cbor_from_diagnostic(ruby: &Ruby, text: String) -> Result<RString, Error> {
    let bytes = moxml::cbor::from_diagnostic(&text)
        .map_err(|error| format_err(ruby, format!("cbor: {error}")))?;
    Ok(ruby.str_from_slice(&bytes))
}

fn cbor_round_trip_yaml(ruby: &Ruby, value: Value) -> Result<Value, Error> {
    let value = convert::ruby_to_yep_value(value)?;
    let out = moxml::cbor::round_trip_yaml(&value)
        .map_err(|error| format_err(ruby, format!("cbor: {error}")))?;
    convert::yep_value_to_ruby(ruby, &out)
}

// ---- init -----------------------------------------------------------------

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let json = native.define_module("JSON")?;
    json.define_module_function("parse", function!(json_parse, -1))?;
    json.define_module_function("parse_document", function!(json_parse_document, -1))?;
    json.define_module_function("tokenize", function!(json_tokenize, -1))?;
    json.define_module_function("parse_lines", function!(json_parse_lines, -1))?;
    json.define_module_function("serialize", function!(json_serialize, -1))?;
    json.define_module_function("format_number", function!(json_format_number, 1))?;
    json.define_module_function("escape_string", function!(json_escape_string, 1))?;

    let yaml = native.define_module("YAML")?;
    yaml.define_module_function("parse", function!(yaml_parse, 1))?;
    yaml.define_module_function("parse_stream", function!(yaml_parse_stream, 1))?;
    yaml.define_module_function("serialize", function!(yaml_serialize, 1))?;
    yaml.define_module_function("parse_documents", function!(yaml_parse_documents, -1))?;
    yaml.define_module_function("write_documents", function!(yaml_write_documents, 1))?;

    let toml = native.define_module("TOML")?;
    toml.define_module_function("parse", function!(toml_parse, -1))?;
    toml.define_module_function("serialize", function!(toml_serialize, 1))?;
    toml.define_module_function("serialize_json", function!(toml_serialize_json, 1))?;
    toml.define_module_function("parse_document", function!(toml_parse_document, -1))?;
    toml.define_module_function("diagnostics", function!(toml_diagnostics, -1))?;
    let toml_document = native.define_class("TomlDocument", ruby.class_object())?;
    toml_document.define_method("to_string", method!(toml_doc_to_string, 0))?;
    toml_document.define_method("to_toml", method!(toml_doc_to_string, 0))?;
    toml_document.define_method("to_json", method!(toml_doc_to_json, 0))?;
    toml_document.define_method("to_json_natural", method!(toml_doc_to_json_natural, 0))?;
    toml_document.define_method(
        "serialize_preserving",
        method!(toml_doc_serialize_preserving, 0),
    )?;
    toml_document.define_method("to_value", method!(toml_doc_to_value, 0))?;
    toml_document.define_method("sourcemap", method!(toml_doc_sourcemap, 0))?;
    toml_document.define_method("span", method!(toml_doc_span, 1))?;

    let cbor = native.define_module("CBOR")?;
    cbor.define_module_function("decode", function!(cbor_decode, -1))?;
    cbor.define_module_function("encode", function!(cbor_encode, -1))?;
    cbor.define_module_function("diagnostic", function!(cbor_diagnostic, -1))?;
    cbor.define_module_function("from_diagnostic", function!(cbor_from_diagnostic, 1))?;
    cbor.define_module_function("round_trip_yaml", function!(cbor_round_trip_yaml, 1))?;

    Ok(())
}
