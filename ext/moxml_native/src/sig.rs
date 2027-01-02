//! XML Signature face: keys, signing, verification results.

use std::collections::HashMap;

use magnus::scan_args::scan_args;
use magnus::{
    function, prelude::*, Error, RHash, RString, Ruby, TryConvert, Value,
};
use moxml::signature::{
    EcdsaCurve, Key, SignOptions, SignatureError, VerificationResult,
};

use crate::convert::{self, Opts};
use crate::{fast_document, fast_node, lock_doc, SendBox};

fn sig_err(ruby: &Ruby, error: SignatureError) -> Error {
    convert::class_error(ruby, "Moxml::Native::SignatureError", error.to_string())
}

pub(crate) fn bytes_of(value: Value) -> Result<Vec<u8>, Error> {
    if let Some(string) = RString::from_value(value) {
        return Ok(unsafe { string.as_slice().to_vec() });
    }
    Ok(convert::value_to_string(value)?.into_bytes())
}

#[magnus::wrap(class = "Moxml::Native::Key", free_immediately)]
pub(crate) struct KeyHandle {
    inner: SendBox<Key>,
}

impl KeyHandle {
    pub(crate) fn key(&self) -> &Key {
        &self.inner.0
    }
}

fn curve_of(ruby: &Ruby, value: Value) -> Result<EcdsaCurve, Error> {
    let name = convert::value_to_string(value)?;
    match name.as_str() {
        "p256" | "P-256" | "P256" | "secp256r1" => Ok(EcdsaCurve::P256),
        "p384" | "P-384" | "P384" | "secp384r1" => Ok(EcdsaCurve::P384),
        "p521" | "P-521" | "P521" | "secp521r1" => Ok(EcdsaCurve::P521),
        other => Err(Error::new(
            ruby.exception_arg_error(),
            format!("curve must be :p256, :p384 or :p521 (got {other:?})"),
        )),
    }
}

fn key_hmac(ruby: &Ruby, secret: Value) -> Result<KeyHandle, Error> {
    let bytes = bytes_of(secret)?;
    let _ = ruby;
    Ok(KeyHandle {
        inner: SendBox(Key::hmac(bytes)),
    })
}

fn key_from_pem(ruby: &Ruby, pem: String) -> Result<KeyHandle, Error> {
    let key = Key::from_pem(&pem).map_err(|error| sig_err(ruby, error))?;
    Ok(KeyHandle {
        inner: SendBox(key),
    })
}

fn key_from_spki_der(ruby: &Ruby, der: Value) -> Result<KeyHandle, Error> {
    let der = bytes_of(der)?;
    let key = Key::from_spki_der(&der).map_err(|error| sig_err(ruby, error))?;
    Ok(KeyHandle {
        inner: SendBox(key),
    })
}

fn key_rsa_public_components(ruby: &Ruby, n: Value, e: Value) -> Result<KeyHandle, Error> {
    let n = bytes_of(n)?;
    let e = bytes_of(e)?;
    let key = Key::rsa_public_components(&n, &e).map_err(|error| sig_err(ruby, error))?;
    Ok(KeyHandle {
        inner: SendBox(key),
    })
}

fn key_rsa_private_components(
    ruby: &Ruby,
    n: Value,
    e: Value,
    d: Value,
) -> Result<KeyHandle, Error> {
    let n = bytes_of(n)?;
    let e = bytes_of(e)?;
    let d = bytes_of(d)?;
    let key = Key::rsa_private_components(&n, &e, &d).map_err(|error| sig_err(ruby, error))?;
    Ok(KeyHandle {
        inner: SendBox(key),
    })
}

fn key_ecdsa_public_der(ruby: &Ruby, curve: Value, der: Value) -> Result<KeyHandle, Error> {
    let curve = curve_of(ruby, curve)?;
    let der = bytes_of(der)?;
    let key = Key::ecdsa_public_der(curve, &der).map_err(|error| sig_err(ruby, error))?;
    Ok(KeyHandle {
        inner: SendBox(key),
    })
}

fn key_ecdsa_private_der(ruby: &Ruby, curve: Value, der: Value) -> Result<KeyHandle, Error> {
    let curve = curve_of(ruby, curve)?;
    let der = bytes_of(der)?;
    let key = Key::ecdsa_private_der(curve, &der).map_err(|error| sig_err(ruby, error))?;
    Ok(KeyHandle {
        inner: SendBox(key),
    })
}

fn key_ecdsa_public_bytes(ruby: &Ruby, curve: Value, bytes: Value) -> Result<KeyHandle, Error> {
    let curve = curve_of(ruby, curve)?;
    let bytes = bytes_of(bytes)?;
    let key = Key::ecdsa_public_bytes(curve, &bytes).map_err(|error| sig_err(ruby, error))?;
    Ok(KeyHandle {
        inner: SendBox(key),
    })
}

fn key_ecdsa_private_bytes(ruby: &Ruby, curve: Value, bytes: Value) -> Result<KeyHandle, Error> {
    let curve = curve_of(ruby, curve)?;
    let bytes = bytes_of(bytes)?;
    let key = Key::ecdsa_private_bytes(curve, &bytes).map_err(|error| sig_err(ruby, error))?;
    Ok(KeyHandle {
        inner: SendBox(key),
    })
}

fn sign_options(ruby: &Ruby, opts: &Opts) -> Result<SignOptions, Error> {
    let mut out = SignOptions::default();
    if let Some(value) = opts.opt_string("signature_id")? {
        out.signature_id = Some(value);
    }
    if let Some(value) = opts.opt_string("reference_uri")? {
        out.reference_uri = Some(value);
    }
    if let Some(value) = opts.opt_string("canonicalization_method")? {
        out.canonicalization_method = value;
    }
    if let Some(value) = opts.opt_string("signature_method")? {
        out.signature_method = value;
    }
    if let Some(value) = opts.opt_string("digest_method")? {
        out.digest_method = value;
    }
    if let Some(value) = opts.get("transforms") {
        out.transforms = convert::array_to_strings(value)?;
    }
    if let Some(value) = opts.get("signature_context") {
        if !value.is_nil() {
            out.signature_context = Some(bytes_of(value)?);
        }
    }
    let _ = ruby;
    Ok(out)
}

fn key_of(value: Option<Value>) -> Result<Option<&'static Key>, Error> {
    let Some(value) = value else {
        return Ok(None);
    };
    if value.is_nil() {
        return Ok(None);
    }
    match magnus::TryConvert::try_convert(value) {
        Ok(handle) => {
            let handle: &KeyHandle = handle;
            Ok(Some(&handle.inner.0))
        }
        Err(_) => {
            let ruby = Ruby::get_with(value);
            Err(Error::new(
                ruby.exception_type_error(),
                "expected a Moxml::Native::Key",
            ))
        }
    }
}

pub(crate) fn signature_hash(
    ruby: &Ruby,
    signature: &moxml::signature::Signature,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("id"), signature.id.as_deref())?;
    match moxml::signature::serialize_signature(signature) {
        Ok(doc) => {
            hash.aset(ruby.to_symbol("xml"), doc.to_xml().unwrap_or_default())?;
        }
        Err(error) => {
            hash.aset(ruby.to_symbol("xml"), ruby.qnil())?;
            hash.aset(ruby.to_symbol("serialize_error"), error.to_string())?;
        }
    }
    Ok(hash)
}

fn signature_sign(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value), (), (), (), RHash, ()>(args)?;
    let (document_value, key_value): (Value, Value) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = sign_options(ruby, &opts)?;
    let key = key_of(Some(key_value))?
        .ok_or_else(|| convert::native_error(ruby, "signing requires a Key"))?;
    let doc_handle = fast_document(ruby, document_value).map_err(|_| {
        convert::native_error(ruby, "sign requires a Moxml::Native::Document")
    })?;
    let state = lock_doc(&doc_handle.inner);
    let signature = state
        .doc
        .sign(key, &options)
        .map_err(|error| sig_err(ruby, error))?;
    signature_hash(ruby, &signature)
}

fn signature_sign_and_attach(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value), (), (), (), RHash, ()>(args)?;
    let (document_value, key_value): (Value, Value) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = sign_options(ruby, &opts)?;
    let key = key_of(Some(key_value))?
        .ok_or_else(|| convert::native_error(ruby, "signing requires a Key"))?;
    let doc_handle = if let Ok(handle) = fast_document(ruby, document_value) {
        handle
    } else if let Ok(node) = fast_node(ruby, document_value) {
        &crate::DocumentHandle::from_shared(std::sync::Arc::clone(&node.doc))
    } else {
        return Err(convert::native_error(
            ruby,
            "sign_and_attach requires a Moxml::Native::Document (or Node)",
        ));
    };
    let mut state = lock_doc(&doc_handle.inner);
    let signature = state
        .doc
        .sign_and_attach(key, &options)
        .map_err(|error| sig_err(ruby, error))?;
    signature_hash(ruby, &signature)
}

fn single_result_hash(
    ruby: &Ruby,
    result: &moxml::signature::SingleVerificationResult,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("signature_id"), result.signature_id.as_deref())?;
    hash.aset(ruby.to_symbol("signature_valid"), result.signature_valid)?;
    hash.aset(ruby.to_symbol("code"), result.code.as_str())?;
    hash.aset(ruby.to_symbol("error"), result.error.as_ref().map(|e| e.to_string()))?;
    hash.aset(ruby.to_symbol("valid"), result.is_valid())?;
    hash.aset(ruby.to_symbol("covers_root"), result.coverage.covers_root)?;
    hash.aset(ruby.to_symbol("unsigned_elements"), result.coverage.unsigned_elements)?;
    let references = ruby.ary_new_capa(result.references.len());
    for reference in &result.references {
        let entry = ruby.hash_new();
        entry.aset(ruby.to_symbol("uri"), reference.uri.as_deref())?;
        entry.aset(ruby.to_symbol("digest_method"), reference.digest_method.as_str())?;
        entry.aset(ruby.to_symbol("expected"), reference.expected.as_str())?;
        entry.aset(ruby.to_symbol("computed"), reference.computed.as_str())?;
        entry.aset(ruby.to_symbol("valid"), reference.is_valid())?;
        references.push(entry)?;
    }
    hash.aset(ruby.to_symbol("references"), references)?;
    Ok(hash)
}

fn verification_result_hash(
    ruby: &Ruby,
    result: &VerificationResult,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("valid"), result.is_valid())?;
    hash.aset(ruby.to_symbol("signature_count"), result.signature_count())?;
    let results = ruby.ary_new_capa(result.results.len());
    for entry in &result.results {
        results.push(single_result_hash(ruby, entry)?)?;
    }
    hash.aset(ruby.to_symbol("results"), results)?;
    Ok(hash)
}

fn signature_verify(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value,), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (document_value,): (Value,) = args.required;
    let (key_value,): (Option<Value>,) = args.optional;
    let opts = Opts::from_ruby(ruby, args.keywords)?;

    let doc_handle = fast_document(ruby, document_value).map_err(|_| {
        convert::native_error(ruby, "verify requires a Moxml::Native::Document")
    })?;

    let mut key_map: HashMap<String, Key> = HashMap::new();
    if let Some(value) = opts.get("key_map") {
        if !value.is_nil() {
            let hash = RHash::from_value(value).ok_or_else(|| {
                Error::new(
                    ruby.exception_type_error(),
                    "key_map must be a Hash of name => Key",
                )
            })?;
            hash.foreach(|name: Value, key_value: Value| -> Result<magnus::r_hash::ForEach, Error> {
                let name = convert::value_to_string(name)?;
                let handle: &KeyHandle = TryConvert::try_convert(key_value).map_err(|_| {
                    let ruby = Ruby::get_with(key_value);
                    Error::new(
                        ruby.exception_type_error(),
                        "key_map values must be Moxml::Native::Key",
                    )
                })?;
                key_map.insert(name, clone_key(ruby, &handle.inner.0)?);
                Ok(magnus::r_hash::ForEach::Continue)
            })?;
        }
    }

    let context = match opts.get("context") {
        Some(value) if !value.is_nil() => Some(bytes_of(value)?),
        _ => None,
    };

    let key = key_of(key_value)?;
    let state = lock_doc(&doc_handle.inner);
    let result = moxml::signature::verify_with_key_map_and_context(
        &state.doc,
        key,
        &key_map,
        context.as_deref(),
    )
    .map_err(|error| sig_err(ruby, error))?;
    verification_result_hash(ruby, &result)
}

/// Clones a Key through its PEM or component-free face: the Key enum is
/// not Clone, so a key-map entry is rebuilt from an HMAC secret only
/// when possible; otherwise the entry is skipped with a typed error.
fn clone_key(ruby: &Ruby, key: &Key) -> Result<Key, Error> {
    match key {
        Key::Hmac(secret) => Ok(Key::hmac(secret.clone())),
        _ => Err(Error::new(
            ruby.exception_not_imp_error(),
            "key_map entries currently support HMAC keys only (RSA/ECDSA keys are single-use)",
        )),
    }
}

fn signature_parse(ruby: &Ruby, document_value: Value, node_value: Value) -> Result<RHash, Error> {
    let doc_handle = fast_document(ruby, document_value).map_err(|_| {
        convert::native_error(ruby, "parse_signature requires a Moxml::Native::Document")
    })?;
    let node = fast_node(ruby, node_value)?;
    let id = match &node.inner {
        crate::NodeRef::Arena(id) => *id,
        _ => {
            return Err(convert::native_error(
                ruby,
                "parse_signature requires a document node",
            ))
        }
    };
    let state = lock_doc(&doc_handle.inner);
    let signature = moxml::signature::parse_signature(&state.doc, id)
        .map_err(|error| sig_err(ruby, error))?;
    signature_hash(ruby, &signature)
}

// ---- init -----------------------------------------------------------------

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let key = native.define_class("Key", ruby.class_object())?;
    key.define_singleton_method("hmac", function!(key_hmac, 1))?;
    key.define_singleton_method("from_pem", function!(key_from_pem, 1))?;
    key.define_singleton_method("from_spki_der", function!(key_from_spki_der, 1))?;
    key.define_singleton_method(
        "rsa_public_components",
        function!(key_rsa_public_components, 2),
    )?;
    key.define_singleton_method(
        "rsa_private_components",
        function!(key_rsa_private_components, 3),
    )?;
    key.define_singleton_method(
        "ecdsa_public_der",
        function!(key_ecdsa_public_der, 2),
    )?;
    key.define_singleton_method(
        "ecdsa_private_der",
        function!(key_ecdsa_private_der, 2),
    )?;
    key.define_singleton_method(
        "ecdsa_public_bytes",
        function!(key_ecdsa_public_bytes, 2),
    )?;
    key.define_singleton_method(
        "ecdsa_private_bytes",
        function!(key_ecdsa_private_bytes, 2),
    )?;

    let signature = native.define_module("Signature")?;
    signature.define_module_function("sign", function!(signature_sign, -1))?;
    signature.define_module_function(
        "sign_and_attach",
        function!(signature_sign_and_attach, -1),
    )?;
    signature.define_module_function("verify", function!(signature_verify, -1))?;
    signature.define_module_function("parse_signature", function!(signature_parse, 2))?;

    let _ = ruby;

    Ok(())
}
