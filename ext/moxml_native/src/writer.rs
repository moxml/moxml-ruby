//! Streaming push XML writer binding (moxml-rs#129 / moxml-rs 0.1.30
//! `document::XmlWriter`).
//!
//! `Moxml::Native::XmlWriter` exposes the engine's streaming writer to
//! Ruby: events are pushed one at a time into a byte buffer (`start_element`
//! / `ns_decl` / `attribute` / `text` / `end_element`, ...) with no DOM
//! allocation, and `#finish` returns the serialized String. Output is
//! byte-identical to `Document#to_xml` for the same options and events.

use magnus::scan_args::scan_args;
use magnus::{function, method, prelude::*, Error, RHash, RString, Ruby, TryConvert, Value};
use moxml::document::{XmlWriteError, XmlWriter, XmlWriterOptions};
use parking_lot::Mutex;

use crate::convert::{self, Opts};
use crate::{moxml_error, serialize_options_from_opts, SendBox};

#[magnus::wrap(class = "Moxml::Native::XmlWriter", free_immediately)]
pub(crate) struct XmlWriterHandle {
    inner: Mutex<Option<SendBox<XmlWriter<Vec<u8>>>>>,
    backend: &'static str,
}

fn writer_error(ruby: &Ruby, error: XmlWriteError) -> Error {
    match error {
        XmlWriteError::Xml(error) => moxml_error(ruby, error),
        XmlWriteError::Io(error) => Error::new(
            ruby.exception_io_error(),
            format!("XML writer I/O error: {error}"),
        ),
    }
}

fn split_qname(name: &str) -> (Option<&str>, &str) {
    match name.split_once(':') {
        Some((prefix, local)) => (Some(prefix), local),
        None => (None, name),
    }
}

fn optional_string(value: Option<Value>) -> Result<Option<String>, Error> {
    match value {
        Some(value) if !value.is_nil() => convert::value_to_string(value).map(Some),
        _ => Ok(None),
    }
}

impl XmlWriterHandle {
    fn with_writer<T>(
        &self,
        ruby: &Ruby,
        f: impl FnOnce(&mut XmlWriter<Vec<u8>>) -> Result<T, XmlWriteError>,
    ) -> Result<T, Error> {
        let mut guard = self.inner.lock();
        let Some(writer) = guard.as_mut() else {
            return Err(Error::new(
                ruby.exception_runtime_error(),
                "XML writer already finished",
            ));
        };
        f(&mut writer.0).map_err(|error| writer_error(ruby, error))
    }
}

fn writer_new(ruby: &Ruby, args: &[Value]) -> Result<XmlWriterHandle, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let mut options = XmlWriterOptions::new(serialize_options_from_opts(&opts)?);
    if let Some(encoding) = opts.opt_string("encoding")? {
        options.encoding = if encoding.is_empty() {
            None
        } else {
            Some(encoding)
        };
    }
    if let Some(version) = opts.opt_string("xml_version")? {
        options.xml_version = Some(version);
    }
    if let Some(standalone) = opts.opt_bool("standalone")? {
        options.standalone = Some(standalone);
    }
    if let Some(unit) = opts.opt_string("indent_unit")? {
        options.indent_unit = Some(unit);
    }
    options.bom = opts.bool("bom", false)?;
    let writer = XmlWriter::with_buffer(&options).map_err(|error| writer_error(ruby, error))?;
    let backend = writer.backend();
    Ok(XmlWriterHandle {
        inner: Mutex::new(Some(SendBox(writer))),
        backend,
    })
}

fn writer_noop(ruby: &Ruby, rb_self_value: Value, method_name: &str) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| match method_name {
        "start_document" => writer.start_document(),
        "declaration" => writer.declaration(),
        "flush" => writer.flush(),
        other => Err(moxml::document::Error::InvalidContent(format!(
            "unknown writer operation {other}"
        ))
        .into()),
    })
}

fn writer_start_document(ruby: &Ruby, rb_self_value: Value) -> Result<(), Error> {
    writer_noop(ruby, rb_self_value, "start_document")
}

fn writer_declaration(ruby: &Ruby, rb_self_value: Value) -> Result<(), Error> {
    writer_noop(ruby, rb_self_value, "declaration")
}

fn writer_flush(ruby: &Ruby, rb_self_value: Value) -> Result<(), Error> {
    writer_noop(ruby, rb_self_value, "flush")
}

fn writer_start_element(ruby: &Ruby, rb_self_value: Value, name: String) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    let (prefix, local) = split_qname(&name);
    rb_self.with_writer(ruby, |writer| writer.start_element(prefix, local))
}

fn writer_start_element_mixed(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    let (prefix, local) = split_qname(&name);
    rb_self.with_writer(ruby, |writer| writer.start_element_mixed(prefix, local))
}

fn writer_empty_element(ruby: &Ruby, rb_self_value: Value, name: String) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    let (prefix, local) = split_qname(&name);
    rb_self.with_writer(ruby, |writer| writer.empty_element(prefix, local))
}

fn writer_end_element(ruby: &Ruby, rb_self_value: Value) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.end_element())
}

fn writer_ns_decl(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<(), Error> {
    let args = scan_args::<(Option<Value>, String), (), (), (), (), ()>(args)?;
    let (prefix, uri): (Option<Value>, String) = args.required;
    let prefix = optional_string(prefix)?.filter(|prefix| !prefix.is_empty());
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.ns_decl(prefix.as_deref(), &uri))
}

fn writer_attribute(
    ruby: &Ruby,
    rb_self_value: Value,
    name: String,
    value: String,
) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.attribute(&name, &value))
}

fn writer_text(ruby: &Ruby, rb_self_value: Value, text: String) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.text(&text))
}

fn writer_raw(ruby: &Ruby, rb_self_value: Value, raw: RString) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    let bytes = unsafe { raw.as_slice() };
    rb_self.with_writer(ruby, |writer| writer.raw(bytes))
}

fn writer_cdata(ruby: &Ruby, rb_self_value: Value, data: String) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.cdata(&data))
}

fn writer_comment(ruby: &Ruby, rb_self_value: Value, data: String) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.comment(&data))
}

fn writer_pi(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<(), Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (target,): (String,) = args.required;
    let (data,): (Option<Value>,) = args.optional;
    let data = optional_string(data)?;
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.pi(&target, data.as_deref()))
}

fn writer_processing_instruction(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<(), Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (target,): (String,) = args.required;
    let (data,): (Option<Value>,) = args.optional;
    let data = optional_string(data)?;
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| {
        writer.processing_instruction(&target, data.as_deref().unwrap_or(""))
    })
}

fn writer_entity_reference(ruby: &Ruby, rb_self_value: Value, name: String) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.entity_reference(&name))
}

fn writer_doctype(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<(), Error> {
    let args = scan_args::<(String,), (Option<Value>, Option<Value>, Option<Value>), (), (), (), ()>(
        args,
    )?;
    let (name,): (String,) = args.required;
    let (public_id, system_id, internal_subset): (Option<Value>, Option<Value>, Option<Value>) =
        args.optional;
    let public_id = optional_string(public_id)?;
    let system_id = optional_string(system_id)?;
    let internal_subset = optional_string(internal_subset)?;
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| {
        writer.doctype(
            &name,
            public_id.as_deref(),
            system_id.as_deref(),
            internal_subset.as_deref(),
        )
    })
}

fn writer_doctype_raw(ruby: &Ruby, rb_self_value: Value, raw: String) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.doctype_raw(&raw))
}

fn writer_prolog_comment(ruby: &Ruby, rb_self_value: Value, text: String) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.prolog_comment(&text))
}

fn writer_prolog_pi(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<(), Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (target,): (String,) = args.required;
    let (data,): (Option<Value>,) = args.optional;
    let data = optional_string(data)?;
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| {
        writer.prolog_processing_instruction(&target, data.as_deref().unwrap_or(""))
    })
}

fn writer_epilog_comment(ruby: &Ruby, rb_self_value: Value, text: String) -> Result<(), Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| writer.epilog_comment(&text))
}

fn writer_epilog_pi(ruby: &Ruby, rb_self_value: Value, args: &[Value]) -> Result<(), Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (target,): (String,) = args.required;
    let (data,): (Option<Value>,) = args.optional;
    let data = optional_string(data)?;
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| {
        writer.epilog_processing_instruction(&target, data.as_deref().unwrap_or(""))
    })
}

fn writer_finish(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    let mut guard = rb_self.inner.lock();
    let Some(writer) = guard.take() else {
        return Err(Error::new(
            ruby.exception_runtime_error(),
            "XML writer already finished",
        ));
    };
    let SendBox(writer) = writer;
    writer
        .into_string()
        .map_err(|error| writer_error(ruby, error))
}

fn writer_backend(_ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    Ok(rb_self.backend.to_string())
}

fn writer_is_open_p(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| Ok(writer.is_open()))
}

fn writer_depth(ruby: &Ruby, rb_self_value: Value) -> Result<usize, Error> {
    let rb_self: &XmlWriterHandle = TryConvert::try_convert(rb_self_value)?;
    rb_self.with_writer(ruby, |writer| Ok(writer.depth()))
}

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let writer = native.define_class("XmlWriter", ruby.class_object())?;
    writer.define_singleton_method("new", function!(writer_new, -1))?;
    writer.define_method("start_document", method!(writer_start_document, 0))?;
    writer.define_method("declaration", method!(writer_declaration, 0))?;
    writer.define_method("doctype", method!(writer_doctype, -1))?;
    writer.define_method("doctype_raw", method!(writer_doctype_raw, 1))?;
    writer.define_method("prolog_comment", method!(writer_prolog_comment, 1))?;
    writer.define_method(
        "prolog_processing_instruction",
        method!(writer_prolog_pi, -1),
    )?;
    writer.define_method("epilog_comment", method!(writer_epilog_comment, 1))?;
    writer.define_method(
        "epilog_processing_instruction",
        method!(writer_epilog_pi, -1),
    )?;
    writer.define_method("start_element", method!(writer_start_element, 1))?;
    writer.define_method(
        "start_element_mixed",
        method!(writer_start_element_mixed, 1),
    )?;
    writer.define_method("empty_element", method!(writer_empty_element, 1))?;
    writer.define_method("end_element", method!(writer_end_element, 0))?;
    writer.define_method("ns_decl", method!(writer_ns_decl, -1))?;
    writer.define_method("namespace_decl", method!(writer_ns_decl, -1))?;
    writer.define_method("attribute", method!(writer_attribute, 2))?;
    writer.define_method("text", method!(writer_text, 1))?;
    writer.define_method("raw", method!(writer_raw, 1))?;
    writer.define_method("cdata", method!(writer_cdata, 1))?;
    writer.define_method("comment", method!(writer_comment, 1))?;
    writer.define_method("pi", method!(writer_pi, -1))?;
    writer.define_method(
        "processing_instruction",
        method!(writer_processing_instruction, -1),
    )?;
    writer.define_method("entity_reference", method!(writer_entity_reference, 1))?;
    writer.define_method("flush", method!(writer_flush, 0))?;
    writer.define_method("finish", method!(writer_finish, 0))?;
    writer.define_method("backend", method!(writer_backend, 0))?;
    writer.define_method("is_open?", method!(writer_is_open_p, 0))?;
    writer.define_method("depth", method!(writer_depth, 0))?;
    Ok(())
}
