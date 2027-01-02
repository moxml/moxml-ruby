//! Schema faces: XSD, RELAX NG, Schematron, DTD, JSON Schema, TOML
//! mapping and schema introspection — thin Ruby handles over moxml-rs.

use magnus::scan_args::scan_args;
use magnus::{
    function, method, prelude::*, Error, RArray, RHash, Ruby, TryConvert, Value,
};
use moxml::document::{Document, ParseConfig};
use parking_lot::Mutex;

use crate::convert::{self, Opts};
use crate::{fast_document, fast_node, lock_doc, SendBox};

// ---- input resolution ---------------------------------------------------

fn with_document<T>(
    ruby: &Ruby,
    value: Value,
    f: impl FnOnce(&Document) -> Result<T, Error>,
) -> Result<T, Error> {
    if let Ok(handle) = fast_document(ruby, value) {
        let state = lock_doc(&handle.inner);
        return f(&state.doc);
    }
    if let Ok(handle) = fast_node(ruby, value) {
        let state = lock_doc(&handle.doc);
        return f(&state.doc);
    }
    let text: String = String::try_convert(value).or_else(|_| {
        value
            .funcall::<_, _, String>("read", ())
            .or_else(|_| value.funcall::<_, _, String>("to_s", ()))
    })?;
    let config = ParseConfig {
        allow_doctype: true,
        ..ParseConfig::default()
    };
    let doc = Document::parse_with_config(text.as_bytes(), &config)
        .map_err(|error| convert::parse_error(ruby, error))?;
    f(&doc)
}

fn xml_bytes(value: Value) -> Result<String, Error> {
    String::try_convert(value).or_else(|_| {
        let ruby = Ruby::get_with(value);
        let _ = ruby;
        value.funcall::<_, _, String>("read", ())
    })
}

fn schema_version(ruby: &Ruby, name: Option<&str>) -> Result<moxml::xsd::SchemaVersion, Error> {
    use moxml::xsd::SchemaVersion;
    match name {
        None | Some("auto") | Some("") => Ok(SchemaVersion::Auto),
        Some("1.0") => Ok(SchemaVersion::Xsd10),
        Some("1.1") => Ok(SchemaVersion::Xsd11),
        Some(other) => Err(Error::new(
            ruby.exception_arg_error(),
            format!("schema version must be nil, :auto, '1.0' or '1.1' (got {other:?})"),
        )),
    }
}

fn strings_array(ruby: &Ruby, items: &[String]) -> RArray {
    let array = ruby.ary_new_capa(items.len());
    for item in items {
        let _ = array.push(item.as_str());
    }
    array
}

fn opts_from_kw(ruby: &Ruby, args: &[Value]) -> Result<Opts, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    Opts::from_ruby(ruby, args.keywords)
}

// ---- XSD -----------------------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::XsdSchema", free_immediately)]
pub(crate) struct XsdSchemaHandle {
    inner: Mutex<Option<SendBox<moxml::xsd::Schema>>>,
}

impl XsdSchemaHandle {
    fn from_schema(schema: moxml::xsd::Schema) -> Self {
        XsdSchemaHandle {
            inner: Mutex::new(Some(SendBox(schema))),
        }
    }

    fn with_schema<T>(
        &self,
        ruby: &Ruby,
        f: impl FnOnce(&moxml::xsd::Schema) -> Result<T, Error>,
    ) -> Result<T, Error> {
        let guard = self.inner.lock();
        let Some(schema) = guard.as_ref() else {
            return Err(convert::class_error(
                ruby,
                "Moxml::Native::XsdError",
                "schema was released (deterministic drop); compile a new one",
            ));
        };
        f(&schema.0)
    }
}

fn xsd_error(ruby: &Ruby, error: moxml::document::Error) -> Error {
    match error {
        moxml::document::Error::Catalog(catalog) => {
            crate::catalog::catalog_error(ruby, catalog)
        }
        other => convert::class_error(ruby, "Moxml::Native::XsdError", other.to_string()),
    }
}

fn xsd_compile(ruby: &Ruby, args: &[Value]) -> Result<XsdSchemaHandle, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (source,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let version = schema_version(ruby, opts.opt_string("version")?.as_deref())?;
    let schema = moxml::xsd::Schema::compile_with_version(&source, version)
        .map_err(|error| xsd_error(ruby, error))?;
    Ok(XsdSchemaHandle::from_schema(schema))
}

fn xsd_compile_file(ruby: &Ruby, args: &[Value]) -> Result<XsdSchemaHandle, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (path,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let version = schema_version(ruby, opts.opt_string("version")?.as_deref())?;
    let catalog = match opts.get("catalog") {
        Some(value) => crate::catalog::resolver_from_value(ruby, value)?,
        None => None,
    };
    let mut options = moxml::xsd::CompileOptions::new().schema_version(version);
    if let Some(resolver) = catalog {
        options = options.catalog(resolver);
    }
    let schema = moxml::xsd::Schema::compile_file_with_options(&path, &options)
        .map_err(|error| xsd_error(ruby, error))?;
    Ok(XsdSchemaHandle::from_schema(schema))
}

fn xsd_compile_set(ruby: &Ruby, args: &[Value]) -> Result<XsdSchemaHandle, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (paths_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let paths = convert::array_to_strings(paths_value)?;
    let version = schema_version(ruby, opts.opt_string("version")?.as_deref())?;
    let catalog = match opts.get("catalog") {
        Some(value) => crate::catalog::resolver_from_value(ruby, value)?,
        None => None,
    };
    let mut options = moxml::xsd::CompileOptions::new().schema_version(version);
    if let Some(resolver) = catalog {
        options = options.catalog(resolver);
    }
    let schema = moxml::xsd::Schema::compile_set_with_options(&paths, &options)
        .map_err(|error| xsd_error(ruby, error))?;
    Ok(XsdSchemaHandle::from_schema(schema))
}

fn xsd_error_hash(ruby: &Ruby, error: &moxml::xsd::ValidationError) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("message"), error.message.as_str())?;
    hash.aset(ruby.to_symbol("line"), error.line.map(|v| v as i64))?;
    hash.aset(ruby.to_symbol("column"), error.column.map(|v| v as i64))?;
    hash.aset(ruby.to_symbol("path"), error.path.as_deref())?;
    match &error.span {
        Some(span) => hash.aset(ruby.to_symbol("span"), convert::range_hash(ruby, span.start, span.end))?,
        None => hash.aset(ruby.to_symbol("span"), ruby.qnil())?,
    }
    Ok(hash)
}

fn xsd_validate_value(
    ruby: &Ruby,
    rb_self_value: Value,
    value: Value,
) -> Result<Vec<moxml::xsd::ValidationError>, Error> {
    let handle = magnus::TryConvert::try_convert(rb_self_value)?;
    let handle: &XsdSchemaHandle = handle;
    // String inputs use validate_xml, which fills line/column from spans.
    if !is_handle(ruby, value) && String::try_convert(value).is_ok() {
        let xml: String = String::try_convert(value)?;
        return handle
            .with_schema(ruby, |schema| {
                schema.validate_xml(&xml).map_err(|error| {
                    convert::class_error(ruby, "Moxml::Native::XsdError", error.to_string())
                })
            });
    }
    with_document(ruby, value, |doc| {
        handle.with_schema(ruby, |schema| Ok(schema.validate(doc)))
    })
    .map(|errors| errors)
}

fn is_handle(ruby: &Ruby, value: Value) -> bool {
    fast_document(ruby, value).is_ok() || fast_node(ruby, value).is_ok()
}

fn xsd_validate(
    ruby: &Ruby,
    rb_self_value: Value,
    value: Value,
) -> Result<RArray, Error> {
    let errors = xsd_validate_value(ruby, rb_self_value, value)?;
    let array = ruby.ary_new_capa(errors.len());
    for error in &errors {
        array.push(xsd_error_hash(ruby, error)?)?;
    }
    Ok(array)
}

fn xsd_valid_p(ruby: &Ruby, rb_self_value: Value, value: Value) -> Result<bool, Error> {
    Ok(xsd_validate_value(ruby, rb_self_value, value)?.is_empty())
}

fn xsd_declarations(ruby: &Ruby, rb_self_value: Value) -> Result<usize, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    handle.with_schema(ruby, |schema| Ok(schema.declarations()))
}

fn xsd_schema_path(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    handle.with_schema(ruby, |schema| {
        Ok(schema.schema_path().map(|p| p.display().to_string()))
    })
}

fn xsd_version(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    handle.with_schema(ruby, |schema| Ok(schema.version().to_string()))
}

fn xsd_simple_valid(
    ruby: &Ruby,
    rb_self_value: Value,
    type_name: String,
    lexical: String,
) -> Result<bool, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    handle.with_schema(ruby, |schema| Ok(schema.simple_valid(&type_name, &lexical)))
}

fn xsd_content_valid(
    ruby: &Ruby,
    rb_self_value: Value,
    element_name: String,
    children_value: Value,
) -> Result<Value, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    let array = RArray::from_value(children_value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "children must be an Array of Moxml nodes or [local_name, namespace_uri] pairs",
        )
    })?;
    let mut pairs: Vec<(String, Option<String>)> = Vec::with_capacity(array.len());
    for item in array {
        if let Some(pair) = RArray::from_value(item) {
            if pair.len() != 2 {
                return Err(Error::new(
                    ruby.exception_arg_error(),
                    "child pair must be [local_name, namespace_uri]",
                ));
            }
            let name: String = convert::value_to_string(pair.entry::<Value>(0)?)?;
            let namespace = convert::opt_string_value(pair.entry::<Value>(1)?)?;
            pairs.push((name, namespace));
        } else {
            let name: String = item.funcall("name", ())?;
            let namespace_value: Value = item.funcall("namespace_uri", ())?;
            let namespace = convert::opt_string_value(namespace_value)?;
            pairs.push((name, namespace));
        }
    }
    let refs: Vec<(&str, Option<&str>)> = pairs
        .iter()
        .map(|(name, namespace)| (name.as_str(), namespace.as_deref()))
        .collect();
    handle.with_schema(ruby, |schema| {
        Ok(match schema.content_valid(&element_name, &refs) {
            Some(valid) => ruby.into_value(valid),
            None => ruby.qnil().as_value(),
        })
    })
}

fn xsd_root_elements(ruby: &Ruby, rb_self_value: Value) -> Result<Vec<String>, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    handle.with_schema(ruby, |schema| Ok(schema.root_elements()))
}

fn xsd_target_namespace(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    handle.with_schema(ruby, |schema| {
        Ok(schema.target_namespace().map(str::to_string))
    })
}

fn xsd_enumerations(
    ruby: &Ruby,
    rb_self_value: Value,
    type_name: String,
) -> Result<Vec<String>, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    handle.with_schema(ruby, |schema| Ok(schema.enumerations(&type_name)))
}

fn xsd_element_info(
    ruby: &Ruby,
    rb_self_value: Value,
    local: String,
) -> Result<Value, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    handle.with_schema(ruby, |schema| match schema.element_info(&local) {
        Some(info) => {
            let hash = ruby.hash_new();
            hash.aset(ruby.to_symbol("name"), info.name.as_str())?;
            hash.aset(ruby.to_symbol("namespace"), info.namespace.as_deref())?;
            hash.aset(ruby.to_symbol("type_name"), info.type_name.as_deref())?;
            hash.aset(ruby.to_symbol("documentation"), info.documentation.as_deref())?;
            hash.aset(ruby.to_symbol("children"), strings_array(ruby, &info.children))?;
            let attrs = ruby.ary_new_capa(info.attributes.len());
            for attr in &info.attributes {
                let entry = ruby.hash_new();
                entry.aset(ruby.to_symbol("name"), attr.name.as_str())?;
                entry.aset(ruby.to_symbol("namespace"), attr.namespace.as_deref())?;
                entry.aset(ruby.to_symbol("required"), attr.required)?;
                entry.aset(ruby.to_symbol("type_name"), attr.type_name.as_deref())?;
                entry.aset(ruby.to_symbol("documentation"), attr.documentation.as_deref())?;
                entry.aset(
                    ruby.to_symbol("enumerations"),
                    strings_array(ruby, &attr.enumerations),
                )?;
                attrs.push(entry)?;
            }
            hash.aset(ruby.to_symbol("attributes"), attrs)?;
            hash.aset(
                ruby.to_symbol("enumerations"),
                strings_array(ruby, &info.enumerations),
            )?;
            Ok(hash.as_value())
        }
        None => Ok(ruby.qnil().as_value()),
    })
}

fn particle_hash(
    ruby: &Ruby,
    particle: &moxml::xsd::ParticleInfo,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("kind"), particle.kind.as_str())?;
    hash.aset(ruby.to_symbol("name"), particle.name.as_deref())?;
    hash.aset(ruby.to_symbol("namespace"), particle.namespace.as_deref())?;
    hash.aset(ruby.to_symbol("type_name"), particle.type_name.as_deref())?;
    hash.aset(ruby.to_symbol("documentation"), particle.documentation.as_deref())?;
    hash.aset(ruby.to_symbol("min_occurs"), particle.min_occurs)?;
    hash.aset(ruby.to_symbol("max_occurs"), particle.max_occurs.map(|v| v as i64))?;
    hash.aset(ruby.to_symbol("process_contents"), particle.process_contents.as_deref())?;
    let children = ruby.ary_new_capa(particle.children.len());
    for child in &particle.children {
        children.push(particle_hash(ruby, child)?)?;
    }
    hash.aset(ruby.to_symbol("children"), children)?;
    Ok(hash)
}

fn element_model_hash(
    ruby: &Ruby,
    model: &moxml::xsd::ElementModel,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    let element = ruby.hash_new();
    element.aset(ruby.to_symbol("name"), model.element.name.as_str())?;
    element.aset(ruby.to_symbol("namespace"), model.element.namespace.as_deref())?;
    element.aset(ruby.to_symbol("type_name"), model.element.type_name.as_deref())?;
    element.aset(ruby.to_symbol("documentation"), model.element.documentation.as_deref())?;
    element.aset(
        ruby.to_symbol("children"),
        strings_array(ruby, &model.element.children),
    )?;
    element.aset(
        ruby.to_symbol("enumerations"),
        strings_array(ruby, &model.element.enumerations),
    )?;
    let attrs = ruby.ary_new_capa(model.element.attributes.len());
    for attr in &model.element.attributes {
        let entry = ruby.hash_new();
        entry.aset(ruby.to_symbol("name"), attr.name.as_str())?;
        entry.aset(ruby.to_symbol("namespace"), attr.namespace.as_deref())?;
        entry.aset(ruby.to_symbol("required"), attr.required)?;
        entry.aset(ruby.to_symbol("type_name"), attr.type_name.as_deref())?;
        entry.aset(ruby.to_symbol("documentation"), attr.documentation.as_deref())?;
        entry.aset(
            ruby.to_symbol("enumerations"),
            strings_array(ruby, &attr.enumerations),
        )?;
        attrs.push(entry)?;
    }
    element.aset(ruby.to_symbol("attributes"), attrs)?;
    hash.aset(ruby.to_symbol("element"), element)?;
    match &model.content {
        Some(particle) => hash.aset(ruby.to_symbol("content"), particle_hash(ruby, particle)?)?,
        None => hash.aset(ruby.to_symbol("content"), ruby.qnil())?,
    }
    match &model.any_attribute {
        Some(wildcard) => {
            let entry = ruby.hash_new();
            entry.aset(ruby.to_symbol("process_contents"), wildcard.process_contents.as_str())?;
            hash.aset(ruby.to_symbol("any_attribute"), entry)?;
        }
        None => hash.aset(ruby.to_symbol("any_attribute"), ruby.qnil())?,
    }
    hash.aset(ruby.to_symbol("nillable"), model.nillable)?;
    hash.aset(ruby.to_symbol("abstract"), model.abstract_)?;
    Ok(hash)
}

fn xsd_element_model(
    ruby: &Ruby,
    rb_self_value: Value,
    local: String,
) -> Result<Value, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    handle.with_schema(ruby, |schema| match schema.element_model(&local) {
        Some(model) => Ok(element_model_hash(ruby, &model)?.as_value()),
        None => Ok(ruby.qnil().as_value()),
    })
}

fn xsd_element_model_at_path(
    ruby: &Ruby,
    rb_self_value: Value,
    path_value: Value,
) -> Result<Value, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    let path = convert::array_to_strings(path_value)?;
    handle.with_schema(ruby, |schema| match schema.element_model_at_path(&path) {
        Some(model) => Ok(element_model_hash(ruby, &model)?.as_value()),
        None => Ok(ruby.qnil().as_value()),
    })
}

fn xsd_release(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    let _ = ruby;
    let mut guard = handle.inner.lock();
    Ok(guard.take().is_some())
}

fn xsd_released_p(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    let handle: &XsdSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    let _ = ruby;
    Ok(handle.inner.lock().is_none())
}

// ---- RELAX NG -------------------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::RelaxNgSchema", free_immediately)]
pub(crate) struct RelaxNgHandle {
    inner: SendBox<moxml::relaxng::Schema>,
}

fn relay_error(ruby: &Ruby, error: moxml::document::Error) -> Error {
    convert::class_error(ruby, "Moxml::Native::RelaxNgError", error.to_string())
}

fn relaxng_compile(ruby: &Ruby, source: String) -> Result<RelaxNgHandle, Error> {
    let schema = moxml::relaxng::Schema::compile(&source).map_err(|e| relay_error(ruby, e))?;
    Ok(RelaxNgHandle {
        inner: SendBox(schema),
    })
}

fn relaxng_compile_file(ruby: &Ruby, path: String) -> Result<RelaxNgHandle, Error> {
    let schema = moxml::relaxng::Schema::compile_file(&path).map_err(|e| relay_error(ruby, e))?;
    Ok(RelaxNgHandle {
        inner: SendBox(schema),
    })
}

fn relaxng_errors(
    ruby: &Ruby,
    rb_self_value: Value,
    value: Value,
) -> Result<Vec<moxml::relaxng::RelaxNgError>, Error> {
    let handle: &RelaxNgHandle = TryConvert::try_convert(rb_self_value)?;
    if !is_handle(ruby, value) && String::try_convert(value).is_ok() {
        let xml: String = String::try_convert(value)?;
        return handle
            .inner
            .0
            .validate_xml(xml.as_bytes())
            .map_err(|e| relay_error(ruby, e));
    }
    with_document(ruby, value, |doc| {
        handle.inner.0.validate_errors(doc).map_err(|e| relay_error(ruby, e))
    })
}

fn relaxng_validate_errors(
    ruby: &Ruby,
    rb_self_value: Value,
    value: Value,
) -> Result<RArray, Error> {
    let errors = relaxng_errors(ruby, rb_self_value, value)?;
    let array = ruby.ary_new_capa(errors.len());
    for error in errors {
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("line"), error.line)?;
        hash.aset(ruby.to_symbol("column"), error.column)?;
        hash.aset(ruby.to_symbol("message"), error.message.as_str())?;
        hash.aset(ruby.to_symbol("formatted"), error.formatted())?;
        array.push(hash)?;
    }
    Ok(array)
}

fn relaxng_validate(
    ruby: &Ruby,
    rb_self_value: Value,
    value: Value,
) -> Result<Vec<String>, Error> {
    let errors = relaxng_errors(ruby, rb_self_value, value)?;
    Ok(errors.into_iter().map(|e| e.formatted()).collect())
}

fn relaxng_valid_p(ruby: &Ruby, rb_self_value: Value, value: Value) -> Result<bool, Error> {
    Ok(relaxng_errors(ruby, rb_self_value, value)?.is_empty())
}

// ---- Schematron -----------------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::SchematronSchema", free_immediately)]
pub(crate) struct SchematronHandle {
    inner: SendBox<moxml::schematron::SchematronSchema>,
}

fn schema_error(ruby: &Ruby, error: moxml::document::Error) -> Error {
    convert::class_error(ruby, "Moxml::Native::SchematronError", error.to_string())
}

fn schematron_parse(ruby: &Ruby, source: String) -> Result<SchematronHandle, Error> {
    let schema =
        moxml::schematron::SchematronSchema::parse_str(&source).map_err(|e| schema_error(ruby, e))?;
    Ok(SchematronHandle {
        inner: SendBox(schema),
    })
}

fn schematron_parse_file(ruby: &Ruby, path: String) -> Result<SchematronHandle, Error> {
    let schema = moxml::schematron::SchematronSchema::parse_file(&path)
        .map_err(|e| schema_error(ruby, e))?;
    Ok(SchematronHandle {
        inner: SendBox(schema),
    })
}

fn schematron_options(phase: Option<String>) -> moxml::schematron::ValidateOptions {
    let mut options = moxml::schematron::ValidateOptions::new();
    if let Some(phase) = phase {
        options = moxml::schematron::ValidateOptions::with_phase(phase);
    }
    options
}

fn schematron_findings(
    ruby: &Ruby,
    rb_self_value: Value,
    value: Value,
    phase: Option<String>,
) -> Result<Vec<moxml::schematron::Finding>, Error> {
    let handle: &SchematronHandle = TryConvert::try_convert(rb_self_value)?;
    let options = schematron_options(phase);
    if !is_handle(ruby, value) && String::try_convert(value).is_ok() {
        let xml: String = String::try_convert(value)?;
        return handle
            .inner
            .0
            .validate_xml_with_options(xml.as_bytes(), &options)
            .map_err(|e| schema_error(ruby, e));
    }
    with_document(ruby, value, |doc| {
        handle
            .inner
            .0
            .validate_with_options(doc, &options)
            .map_err(|e| schema_error(ruby, e))
    })
}

fn finding_hash(ruby: &Ruby, finding: &moxml::schematron::Finding) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(
        ruby.to_symbol("kind"),
        match finding.kind {
            moxml::schematron::FindingKind::Assert => "assert",
            moxml::schematron::FindingKind::Report => "report",
        },
    )?;
    hash.aset(ruby.to_symbol("pattern_id"), finding.pattern_id.as_deref())?;
    hash.aset(ruby.to_symbol("pattern_title"), finding.pattern_title.as_deref())?;
    hash.aset(ruby.to_symbol("rule_id"), finding.rule_id.as_deref())?;
    hash.aset(ruby.to_symbol("rule_context"), finding.rule_context.as_str())?;
    hash.aset(ruby.to_symbol("assertion_id"), finding.assertion_id.as_deref())?;
    hash.aset(ruby.to_symbol("role"), finding.role.as_deref())?;
    hash.aset(ruby.to_symbol("flag"), finding.flag.as_deref())?;
    hash.aset(ruby.to_symbol("test"), finding.test.as_str())?;
    hash.aset(ruby.to_symbol("message"), finding.message.as_str())?;
    hash.aset(ruby.to_symbol("path"), finding.location.path.as_str())?;
    hash.aset(ruby.to_symbol("line"), finding.location.line.map(|v| v as i64))?;
    hash.aset(ruby.to_symbol("column"), finding.location.column.map(|v| v as i64))?;
    match &finding.location.span {
        Some(span) => hash.aset(ruby.to_symbol("span"), convert::range_hash(ruby, span.start, span.end))?,
        None => hash.aset(ruby.to_symbol("span"), ruby.qnil())?,
    }
    Ok(hash)
}

fn schematron_validate(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RArray, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let findings = schematron_findings(ruby, rb_self_value, value, opts.opt_string("phase")?)?;
    let array = ruby.ary_new_capa(findings.len());
    for finding in &findings {
        array.push(finding_hash(ruby, finding)?)?;
    }
    Ok(array)
}

fn schematron_check(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<RHash, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let findings = schematron_findings(ruby, rb_self_value, value, opts.opt_string("phase")?)?;
    let summary = moxml::schematron::ValidationSummary::from_findings(&findings);
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("valid"), summary.valid)?;
    hash.aset(ruby.to_symbol("failed_assertions"), summary.failed_assertions)?;
    hash.aset(ruby.to_symbol("reports"), summary.reports)?;
    hash.aset(ruby.to_symbol("total"), summary.total)?;
    Ok(hash)
}

fn schematron_valid_p(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<bool, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let findings = schematron_findings(ruby, rb_self_value, value, opts.opt_string("phase")?)?;
    let summary = moxml::schematron::ValidationSummary::from_findings(&findings);
    Ok(summary.valid)
}

fn schematron_query_binding(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let handle: &SchematronHandle = TryConvert::try_convert(rb_self_value)?;
    let _ = ruby;
    Ok(handle.inner.0.query_binding().to_string())
}

fn schematron_title(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let handle: &SchematronHandle = TryConvert::try_convert(rb_self_value)?;
    let _ = ruby;
    Ok(handle.inner.0.title().map(str::to_string))
}

fn schematron_schema_id(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let handle: &SchematronHandle = TryConvert::try_convert(rb_self_value)?;
    let _ = ruby;
    Ok(handle.inner.0.schema_id().map(str::to_string))
}

fn schematron_default_phase(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let handle: &SchematronHandle = TryConvert::try_convert(rb_self_value)?;
    let _ = ruby;
    Ok(handle.inner.0.default_phase().map(str::to_string))
}

fn schematron_namespaces(ruby: &Ruby, rb_self_value: Value) -> Result<RHash, Error> {
    let handle: &SchematronHandle = TryConvert::try_convert(rb_self_value)?;
    let hash = ruby.hash_new_capa(handle.inner.0.namespaces().len());
    for (prefix, uri) in handle.inner.0.namespaces() {
        hash.aset(prefix.as_str(), uri.as_str())?;
    }
    Ok(hash)
}

fn schematron_patterns(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let handle: &SchematronHandle = TryConvert::try_convert(rb_self_value)?;
    let array = ruby.ary_new_capa(handle.inner.0.patterns().len());
    for pattern in handle.inner.0.patterns() {
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("id"), pattern.id.as_deref())?;
        hash.aset(ruby.to_symbol("title"), pattern.title.as_deref())?;
        hash.aset(ruby.to_symbol("documents"), pattern.documents.as_deref())?;
        hash.aset(ruby.to_symbol("active"), pattern.active)?;
        hash.aset(ruby.to_symbol("is_a"), pattern.is_a.as_deref())?;
        hash.aset(ruby.to_symbol("rule_count"), pattern.rule_count)?;
        array.push(hash)?;
    }
    Ok(array)
}

fn schematron_phases(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let handle: &SchematronHandle = TryConvert::try_convert(rb_self_value)?;
    let array = ruby.ary_new_capa(handle.inner.0.phases().len());
    for phase in handle.inner.0.phases() {
        let hash = ruby.hash_new();
        hash.aset(ruby.to_symbol("id"), phase.id.as_str())?;
        hash.aset(
            ruby.to_symbol("active_patterns"),
            strings_array(ruby, &phase.active_patterns),
        )?;
        hash.aset(ruby.to_symbol("let_count"), phase.let_count)?;
        array.push(hash)?;
    }
    Ok(array)
}

// ---- DTD -------------------------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::DtdDocument", free_immediately)]
pub(crate) struct DtdHandle {
    inner: SendBox<moxml::dtd::Dtd>,
}

fn dtd_error(ruby: &Ruby, error: moxml::dtd::DtdError) -> Error {
    convert::class_error(ruby, "Moxml::Native::DtdError", error.to_string())
}

fn dtd_parse(ruby: &Ruby, content: String) -> Result<DtdHandle, Error> {
    let dtd = moxml::dtd::Dtd::parse(&content).map_err(|e| dtd_error(ruby, e))?;
    Ok(DtdHandle {
        inner: SendBox(dtd),
    })
}

fn dtd_validate(ruby: &Ruby, rb_self_value: Value, value: Value) -> Result<bool, Error> {
    let handle: &DtdHandle = TryConvert::try_convert(rb_self_value)?;
    if !is_handle(ruby, value) && String::try_convert(value).is_ok() {
        let xml: String = String::try_convert(value)?;
        handle
            .inner
            .0
            .validate_xml(&xml)
            .map_err(|e| dtd_error(ruby, e))?;
        return Ok(true);
    }
    with_document(ruby, value, |doc| {
        handle.inner.0.validate(doc).map_err(|e| dtd_error(ruby, e))
    })?;
    Ok(true)
}

fn dtd_valid_p(ruby: &Ruby, rb_self_value: Value, value: Value) -> Result<bool, Error> {
    let handle: &DtdHandle = TryConvert::try_convert(rb_self_value)?;
    if !is_handle(ruby, value) && String::try_convert(value).is_ok() {
        let xml: String = String::try_convert(value)?;
        return Ok(handle.inner.0.validate_xml(&xml).is_ok());
    }
    let mut valid = true;
    with_document(ruby, value, |doc| {
        if handle.inner.0.validate(doc).is_err() {
            valid = false;
        }
        Ok(())
    })?;
    Ok(valid)
}

fn dtd_validate_internal_subset(ruby: &Ruby, xml: String) -> Result<bool, Error> {
    moxml::dtd::validate_internal_subset(&xml).map_err(|e| dtd_error(ruby, e))?;
    Ok(true)
}

fn dtd_introspect(ruby: &Ruby, content: String) -> Result<Value, Error> {
    let description =
        moxml::dtd::introspect_dtd(&content).map_err(|e| dtd_error(ruby, e))?;
    let json = description.to_json();
    let parsed: serde_json::Value = serde_json::from_str(&json).map_err(|error| {
        Error::new(
            ruby.exception_runtime_error(),
            format!("introspection JSON is malformed: {error}"),
        )
    })?;
    convert::serde_json_to_ruby(ruby, &parsed)
}

fn dtd_introspect_json(ruby: &Ruby, content: String) -> Result<String, Error> {
    let description =
        moxml::dtd::introspect_dtd(&content).map_err(|e| dtd_error(ruby, e))?;
    let _ = ruby;
    Ok(description.to_json_pretty())
}

fn dtd_introspect_inventory(ruby: &Ruby, content: String) -> Result<RHash, Error> {
    let inventory =
        moxml::dtd::introspect_inventory(&content).map_err(|e| dtd_error(ruby, e))?;
    let hash = ruby.hash_new();
    hash.aset(
        ruby.to_symbol("entities"),
        strings_array(ruby, &inventory.entities),
    )?;
    hash.aset(
        ruby.to_symbol("notations"),
        strings_array(ruby, &inventory.notations),
    )?;
    Ok(hash)
}

// ---- JSON Schema -----------------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::JsonSchemaHandle", free_immediately)]
pub(crate) struct JsonSchemaHandle {
    inner: SendBox<moxml::jsonschema::Schema>,
}

fn json_schema_error(ruby: &Ruby, message: impl Into<String>) -> Error {
    convert::class_error(ruby, "Moxml::Native::SchemaError", message.into())
}

fn json_schema_compile(ruby: &Ruby, schema_json: String) -> Result<JsonSchemaHandle, Error> {
    let schema = moxml::jsonschema::compile(&schema_json)
        .map_err(|error| json_schema_error(ruby, error.to_string()))?;
    Ok(JsonSchemaHandle {
        inner: SendBox(schema),
    })
}

fn violation_hash(ruby: &Ruby, violation: &moxml::jsonschema::Violation) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("code"), violation.code)?;
    hash.aset(ruby.to_symbol("keyword"), violation.keyword)?;
    hash.aset(ruby.to_symbol("path"), violation.path.as_str())?;
    hash.aset(ruby.to_symbol("schema_path"), violation.schema_path.as_str())?;
    hash.aset(ruby.to_symbol("message"), violation.message.as_str())?;
    hash.aset(ruby.to_symbol("line"), violation.line)?;
    hash.aset(ruby.to_symbol("col"), violation.col)?;
    hash.aset(ruby.to_symbol("offset"), violation.offset)?;
    Ok(hash)
}

fn violations_to_ruby(
    ruby: &Ruby,
    violations: Vec<moxml::jsonschema::Violation>,
) -> Result<RArray, Error> {
    let array = ruby.ary_new_capa(violations.len());
    for violation in &violations {
        array.push(violation_hash(ruby, violation)?)?;
    }
    Ok(array)
}

fn json_schema_validate(
    ruby: &Ruby,
    rb_self_value: Value,
    instance: String,
) -> Result<RArray, Error> {
    let handle: &JsonSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    let violations = moxml::jsonschema::validate_str(&handle.inner.0, &instance)
        .map_err(|error| json_schema_error(ruby, error.to_string()))?;
    violations_to_ruby(ruby, violations)
}

fn json_schema_validate_yaml(
    ruby: &Ruby,
    rb_self_value: Value,
    instance: String,
) -> Result<RArray, Error> {
    let handle: &JsonSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    let violations = moxml::jsonschema::validate_yaml(&handle.inner.0, &instance)
        .map_err(|error| json_schema_error(ruby, error.to_string()))?;
    violations_to_ruby(ruby, violations)
}

fn json_schema_valid_p(
    ruby: &Ruby,
    rb_self_value: Value,
    instance: String,
) -> Result<bool, Error> {
    let handle: &JsonSchemaHandle = TryConvert::try_convert(rb_self_value)?;
    let _ = ruby;
    Ok(moxml::jsonschema::is_valid(&handle.inner.0, &instance))
}

fn json_schema_module_validate(
    ruby: &Ruby,
    schema_json: String,
    instance: String,
) -> Result<RArray, Error> {
    let schema = moxml::jsonschema::compile(&schema_json)
        .map_err(|error| json_schema_error(ruby, error.to_string()))?;
    let violations = moxml::jsonschema::validate_str(&schema, &instance)
        .map_err(|error| json_schema_error(ruby, error.to_string()))?;
    violations_to_ruby(ruby, violations)
}

fn json_schema_module_valid_p(
    ruby: &Ruby,
    schema_json: String,
    instance: String,
) -> Result<bool, Error> {
    let schema = moxml::jsonschema::compile(&schema_json)
        .map_err(|error| json_schema_error(ruby, error.to_string()))?;
    let _ = ruby;
    Ok(moxml::jsonschema::is_valid(&schema, &instance))
}

// ---- Introspection ----------------------------------------------------------

fn parse_description_to_ruby(ruby: &Ruby, description: moxml::introspection::SchemaDescription) -> Result<Value, Error> {
    let json = description.to_json();
    let parsed: serde_json::Value = serde_json::from_str(&json).map_err(|error| {
        Error::new(
            ruby.exception_runtime_error(),
            format!("introspection JSON is malformed: {error}"),
        )
    })?;
    convert::serde_json_to_ruby(ruby, &parsed)
}

fn introspect_xsd(ruby: &Ruby, source: String) -> Result<Value, Error> {
    let description = moxml::introspection::introspect_xsd(&source).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::SchemaError", error.to_string())
    })?;
    parse_description_to_ruby(ruby, description)
}

fn introspect_json_schema(ruby: &Ruby, source: String) -> Result<Value, Error> {
    let description = moxml::introspection::introspect_json_schema(&source).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::SchemaError", error.to_string())
    })?;
    parse_description_to_ruby(ruby, description)
}

fn introspect_toml(ruby: &Ruby, source: String) -> Result<Value, Error> {
    let description = moxml::introspection::introspect_toml(&source).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::SchemaError", error.to_string())
    })?;
    parse_description_to_ruby(ruby, description)
}

fn introspect_schematron(ruby: &Ruby, source: String) -> Result<Value, Error> {
    let description = moxml::introspection::introspect_schematron(&source).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::SchemaError", error.to_string())
    })?;
    parse_description_to_ruby(ruby, description)
}

fn introspection_schema_version() -> &'static str {
    moxml::introspection::INTROSPECTION_SCHEMA
}

fn introspection_json_schema() -> &'static str {
    moxml::introspection::introspection_json_schema()
}

// ---- TOML mapping -----------------------------------------------------------

fn toml_mapping_infer(ruby: &Ruby, source: String) -> Result<Value, Error> {
    let value = moxml::toml_schema::infer_schema_from_text(&source).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::FormatError", error.to_string())
    })?;
    convert::serde_json_to_ruby(ruby, &value)
}

fn toml_mapping_to_json(ruby: &Ruby, source: String) -> Result<String, Error> {
    let doc = moxml::formats::toml::document(&source).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::FormatError", error.to_string())
    })?;
    moxml::toml_schema::toml_to_json(&doc).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::FormatError", error.to_string())
    })
}

fn toml_mapping_validate(
    ruby: &Ruby,
    schema_json: String,
    text: String,
) -> Result<RArray, Error> {
    let schema = moxml::jsonschema::compile(&schema_json)
        .map_err(|error| json_schema_error(ruby, error.to_string()))?;
    let violations = moxml::toml_schema::validate_text(&schema, &text).map_err(|error| {
        convert::class_error(ruby, "Moxml::Native::FormatError", error.to_string())
    })?;
    violations_to_ruby(ruby, violations)
}

// ---- init -----------------------------------------------------------------

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let xsd = native.define_module("Xsd")?;
    xsd.define_module_function("compile", function!(xsd_compile, -1))?;
    xsd.define_module_function("compile_file", function!(xsd_compile_file, -1))?;
    xsd.define_module_function("compile_set", function!(xsd_compile_set, -1))?;

    let xsd_schema = native.define_class("XsdSchema", ruby.class_object())?;
    xsd_schema.define_method("validate", method!(xsd_validate, 1))?;
    xsd_schema.define_method("valid?", method!(xsd_valid_p, 1))?;
    xsd_schema.define_method("structured_errors", method!(xsd_validate, 1))?;
    xsd_schema.define_method("declarations", method!(xsd_declarations, 0))?;
    xsd_schema.define_method("schema_path", method!(xsd_schema_path, 0))?;
    xsd_schema.define_method("version", method!(xsd_version, 0))?;
    xsd_schema.define_method("simple_valid?", method!(xsd_simple_valid, 2))?;
    xsd_schema.define_method("content_valid", method!(xsd_content_valid, 2))?;
    xsd_schema.define_method("root_elements", method!(xsd_root_elements, 0))?;
    xsd_schema.define_method("target_namespace", method!(xsd_target_namespace, 0))?;
    xsd_schema.define_method("enumerations", method!(xsd_enumerations, 1))?;
    xsd_schema.define_method("element_info", method!(xsd_element_info, 1))?;
    xsd_schema.define_method("element_model", method!(xsd_element_model, 1))?;
    xsd_schema.define_method(
        "element_model_at_path",
        method!(xsd_element_model_at_path, 1),
    )?;
    xsd_schema.define_method("release", method!(xsd_release, 0))?;
    xsd_schema.define_method("released?", method!(xsd_released_p, 0))?;

    let relaxng = native.define_module("RelaxNg")?;
    relaxng.define_module_function("compile", function!(relaxng_compile, 1))?;
    relaxng.define_module_function("compile_file", function!(relaxng_compile_file, 1))?;
    let rng_schema = native.define_class("RelaxNgSchema", ruby.class_object())?;
    rng_schema.define_method("validate_errors", method!(relaxng_validate_errors, 1))?;
    rng_schema.define_method("validate", method!(relaxng_validate, 1))?;
    rng_schema.define_method("valid?", method!(relaxng_valid_p, 1))?;

    let schematron = native.define_module("Schematron")?;
    schematron.define_module_function("parse", function!(schematron_parse, 1))?;
    schematron.define_module_function("parse_file", function!(schematron_parse_file, 1))?;
    let sch_schema = native.define_class("SchematronSchema", ruby.class_object())?;
    sch_schema.define_method("validate", method!(schematron_validate, -1))?;
    sch_schema.define_method("check", method!(schematron_check, -1))?;
    sch_schema.define_method("valid?", method!(schematron_valid_p, -1))?;
    sch_schema.define_method("query_binding", method!(schematron_query_binding, 0))?;
    sch_schema.define_method("title", method!(schematron_title, 0))?;
    sch_schema.define_method("schema_id", method!(schematron_schema_id, 0))?;
    sch_schema.define_method("default_phase", method!(schematron_default_phase, 0))?;
    sch_schema.define_method("namespaces", method!(schematron_namespaces, 0))?;
    sch_schema.define_method("patterns", method!(schematron_patterns, 0))?;
    sch_schema.define_method("phases", method!(schematron_phases, 0))?;

    let dtd = native.define_module("Dtd")?;
    dtd.define_module_function("parse", function!(dtd_parse, 1))?;
    dtd.define_module_function(
        "validate_internal_subset",
        function!(dtd_validate_internal_subset, 1),
    )?;
    dtd.define_module_function("introspect", function!(dtd_introspect, 1))?;
    dtd.define_module_function("introspect_json", function!(dtd_introspect_json, 1))?;
    dtd.define_module_function(
        "introspect_inventory",
        function!(dtd_introspect_inventory, 1),
    )?;
    let dtd_class = native.define_class("DtdDocument", ruby.class_object())?;
    dtd_class.define_method("validate", method!(dtd_validate, 1))?;
    dtd_class.define_method("valid?", method!(dtd_valid_p, 1))?;

    let json_schema = native.define_module("JsonSchema")?;
    json_schema.define_module_function("compile", function!(json_schema_compile, 1))?;
    json_schema.define_module_function(
        "validate",
        function!(json_schema_module_validate, 2),
    )?;
    json_schema.define_module_function(
        "valid?",
        function!(json_schema_module_valid_p, 2),
    )?;
    let js_class = native.define_class("JsonSchemaHandle", ruby.class_object())?;
    js_class.define_method("validate", method!(json_schema_validate, 1))?;
    js_class.define_method("validate_yaml", method!(json_schema_validate_yaml, 1))?;
    js_class.define_method("valid?", method!(json_schema_valid_p, 1))?;

    let introspection = native.define_module("Introspection")?;
    introspection.define_module_function("introspect_xsd", function!(introspect_xsd, 1))?;
    introspection.define_module_function(
        "introspect_json_schema",
        function!(introspect_json_schema, 1),
    )?;
    introspection.define_module_function("introspect_toml", function!(introspect_toml, 1))?;
    introspection.define_module_function(
        "introspect_schematron",
        function!(introspect_schematron, 1),
    )?;
    introspection.define_module_function(
        "schema_version",
        function!(introspection_schema_version, 0),
    )?;
    introspection.define_module_function(
        "schema_definition",
        function!(introspection_json_schema, 0),
    )?;

    let toml_mapping = native.define_module("TomlMapping")?;
    toml_mapping.define_module_function("infer_schema", function!(toml_mapping_infer, 1))?;
    toml_mapping.define_module_function("to_json", function!(toml_mapping_to_json, 1))?;
    toml_mapping.define_module_function("validate", function!(toml_mapping_validate, 2))?;

    let _ = (xml_bytes, opts_from_kw);

    Ok(())
}
