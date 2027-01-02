//! XAdES baseline profiles (moxml-rs 0.1.31 `signature::xades`):
//! profile normalization, signing, verification, archive digest renewal
//! and RFC 3161 timestamp token parsing.

use std::collections::HashMap;

use magnus::scan_args::scan_args;
use magnus::value::Opaque;
use magnus::{
    function, method, prelude::*, Error, RArray, RHash, RString, Ruby, Symbol, TryConvert, Value,
};
use moxml::signature::xades::{
    self, DetachedResolver, Profile, ProfileSatisfaction, QualifyingProperties, RenewOptions,
    RenewVerifyOptions, RenewalEntryResult, RenewedDigestsVerification, RenewedDigestsV2,
    SignOptions, TimestampProvider, TimestampToken, TimestampVerification,
    UnsignedSignatureProperties, VerificationChecks, VerificationResult, VerifyOptions,
    X509Certificate, XadesError,
};
use moxml::signature::{
    DsaKeyValue, EcKeyValue, Key, KeyInfo, KeyValue, RsaKeyValue, X509Data, X509Digest,
    X509IssuerSerial,
};

use crate::convert::{self, Opts};
use crate::sig::{self, bytes_of, KeyHandle};
use crate::{arena_handle, fast_document, lock_doc, SendBox};

// ---- error mapping -------------------------------------------------------

fn facade_or_native_error(ruby: &Ruby, path: &str, message: String, fallback: &str) -> Error {
    let mut current = ruby.class_object().as_value();
    for segment in path.split("::") {
        if segment.is_empty() {
            continue;
        }
        match current.funcall::<_, _, Value>("const_get", (segment,)) {
            Ok(value) => current = value,
            Err(_) => {
                return convert::class_error(ruby, fallback, message);
            }
        }
    }
    match magnus::exception::ExceptionClass::try_convert(current) {
        Ok(class) => Error::new(class, message),
        Err(_) => convert::class_error(ruby, fallback, message),
    }
}

fn xades_err(ruby: &Ruby, error: XadesError) -> Error {
    match error {
        XadesError::UnknownProfile(_) => facade_or_native_error(
            ruby,
            "Moxml::Signature::XAdES::ProfileError",
            error.to_string(),
            "Moxml::Native::XadesError",
        ),
        XadesError::MissingCertificate
        | XadesError::MissingTimestampProvider(_)
        | XadesError::MissingValidationData(_)
        | XadesError::MissingValidationCertificates(_)
        | XadesError::MissingArchiveTimestampProvider => {
            Error::new(ruby.exception_arg_error(), error.to_string())
        }
        XadesError::Timestamp(message) => facade_or_native_error(
            ruby,
            "Moxml::Signature::XAdES::TimestampError",
            message,
            "Moxml::Native::XadesError",
        ),
        XadesError::Malformed(_) => facade_or_native_error(
            ruby,
            "Moxml::Signature::MalformedSignatureError",
            error.to_string(),
            "Moxml::Native::XadesError",
        ),
        XadesError::Signature(_) => facade_or_native_error(
            ruby,
            "Moxml::Signature::SignatureError",
            error.to_string(),
            "Moxml::Native::XadesError",
        ),
    }
}

fn key_error(ruby: &Ruby, message: impl Into<String>) -> Error {
    convert::class_error(ruby, "Moxml::Native::SignatureError", message.into())
}

// ---- profiles ------------------------------------------------------------

fn profile_of(ruby: &Ruby, value: Value) -> Result<Profile, Error> {
    let name = convert::value_to_string(value)?;
    Profile::normalize(&name).map_err(|error| xades_err(ruby, error))
}

fn profile_symbol(ruby: &Ruby, profile: Profile) -> Symbol {
    let name = match profile {
        Profile::BB => "xades_b_b",
        Profile::BT => "xades_b_t",
        Profile::BLT => "xades_b_lt",
        Profile::BLTA => "xades_b_lta",
    };
    ruby.to_symbol(name)
}

fn profile_from_value_or_nil(ruby: &Ruby, value: Option<Value>) -> Result<Option<Profile>, Error> {
    match value {
        Some(value) if !value.is_nil() => Ok(Some(profile_of(ruby, value)?)),
        _ => Ok(None),
    }
}

fn profile_normalize(ruby: &Ruby, value: Value) -> Result<Symbol, Error> {
    Ok(profile_symbol(ruby, profile_of(ruby, value)?))
}

fn profile_label(ruby: &Ruby, value: Value) -> Result<String, Error> {
    Ok(profile_of(ruby, value)?.label().to_string())
}

fn profile_level(ruby: &Ruby, value: Value) -> Result<u8, Error> {
    Ok(profile_of(ruby, value)?.level())
}

fn profile_at_least(ruby: &Ruby, actual: Value, required: Value) -> Result<bool, Error> {
    Ok(profile_of(ruby, actual)?.at_least(profile_of(ruby, required)?))
}

fn profile_detect(ruby: &Ruby, value: Value) -> Result<Value, Error> {
    let hash = RHash::from_value(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "profile detection expects a Hash of b_b/b_t/b_lt/b_lta booleans",
        )
    })?;
    let flag = |name: &str| -> bool {
        convert::hash_get(ruby, hash, name)
            .map(convert::is_true)
            .unwrap_or(false)
    };
    let satisfied = ProfileSatisfaction {
        b_b: flag("b_b"),
        b_t: flag("b_t"),
        b_lt: flag("b_lt"),
        b_lta: flag("b_lta"),
    };
    match Profile::detect(&satisfied) {
        Some(profile) => Ok(profile_symbol(ruby, profile).as_value()),
        None => Ok(ruby.qnil().as_value()),
    }
}

// ---- value helpers -------------------------------------------------------

fn der_bytes(ruby: &Ruby, value: Value) -> Result<Vec<u8>, Error> {
    if RString::from_value(value).is_some() {
        return bytes_of(value);
    }
    if value.respond_to("to_der", false)? {
        let der: Value = value.funcall("to_der", ()).map_err(|error| {
            key_error(ruby, format!("to_der failed: {error}"))
        })?;
        return bytes_of(der);
    }
    bytes_of(value)
}

fn der_bytes_list(ruby: &Ruby, value: Option<Value>) -> Result<Vec<Vec<u8>>, Error> {
    let Some(value) = value else {
        return Ok(Vec::new());
    };
    if value.is_nil() {
        return Ok(Vec::new());
    }
    if let Some(array) = RArray::from_value(value) {
        let mut out = Vec::with_capacity(array.len());
        for item in array {
            out.push(der_bytes(ruby, item)?);
        }
        return Ok(out);
    }
    Ok(vec![der_bytes(ruby, value)?])
}

fn string_list_from_value(_ruby: &Ruby, value: Option<Value>) -> Result<Vec<String>, Error> {
    let Some(value) = value else {
        return Ok(Vec::new());
    };
    if value.is_nil() {
        return Ok(Vec::new());
    }
    if let Some(array) = RArray::from_value(value) {
        let mut out = Vec::with_capacity(array.len());
        for item in array {
            out.push(convert::value_to_string(item)?);
        }
        return Ok(out);
    }
    Ok(vec![convert::value_to_string(value)?])
}

fn opt_string_from_hash(ruby: &Ruby, hash: RHash, names: &[&str]) -> Result<Option<String>, Error> {
    for name in names {
        if let Some(value) = convert::hash_get(ruby, hash, name) {
            if !value.is_nil() {
                return Ok(Some(convert::value_to_string(value)?));
            }
        }
    }
    Ok(None)
}

// ---- certificates --------------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::XAdES::Certificate", free_immediately)]
pub(crate) struct CertificateHandle {
    inner: SendBox<X509Certificate>,
}

fn certificate_self<'a>(ruby: &Ruby, value: Value) -> Result<&'a CertificateHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::XAdES::Certificate",
        )
    })
}

fn certificate_of(ruby: &Ruby, value: Value) -> Result<X509Certificate, Error> {
    let handle: Result<&CertificateHandle, Error> = TryConvert::try_convert(value);
    if let Ok(handle) = handle {
        return Ok(handle.inner.0.clone());
    }
    let bytes = der_bytes(ruby, value)?;
    X509Certificate::from_bytes(&bytes).map_err(|error| xades_err(ruby, error))
}

fn certificates_of(ruby: &Ruby, value: Option<Value>) -> Result<Vec<X509Certificate>, Error> {
    let Some(value) = value else {
        return Ok(Vec::new());
    };
    if value.is_nil() {
        return Ok(Vec::new());
    }
    if let Some(array) = RArray::from_value(value) {
        let mut out = Vec::with_capacity(array.len());
        for item in array {
            out.push(certificate_of(ruby, item)?);
        }
        return Ok(out);
    }
    Ok(vec![certificate_of(ruby, value)?])
}

fn certificate_der(ruby: &Ruby, rb_self: Value) -> Result<RString, Error> {
    let cert = certificate_self(ruby, rb_self)?;
    Ok(ruby.str_from_slice(cert.inner.0.der()))
}

fn certificate_serial_number(ruby: &Ruby, rb_self: Value) -> Result<RString, Error> {
    let cert = certificate_self(ruby, rb_self)?;
    Ok(ruby.str_from_slice(cert.inner.0.serial_number()))
}

fn certificate_issuer_der(ruby: &Ruby, rb_self: Value) -> Result<RString, Error> {
    let cert = certificate_self(ruby, rb_self)?;
    Ok(ruby.str_from_slice(cert.inner.0.issuer_der()))
}

fn certificate_subject_der(ruby: &Ruby, rb_self: Value) -> Result<RString, Error> {
    let cert = certificate_self(ruby, rb_self)?;
    Ok(ruby.str_from_slice(cert.inner.0.subject_der()))
}

fn certificate_spki_der(ruby: &Ruby, rb_self: Value) -> Result<RString, Error> {
    let cert = certificate_self(ruby, rb_self)?;
    Ok(ruby.str_from_slice(cert.inner.0.subject_public_key_info()))
}

fn certificate_ski(ruby: &Ruby, rb_self: Value) -> Result<Value, Error> {
    let cert = certificate_self(ruby, rb_self)?;
    match cert.inner.0.subject_key_identifier() {
        Some(bytes) => Ok(ruby.str_from_slice(bytes).as_value()),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn certificate_issuer_and_serial_der(ruby: &Ruby, rb_self: Value) -> Result<RString, Error> {
    let cert = certificate_self(ruby, rb_self)?;
    Ok(ruby.str_from_slice(&cert.inner.0.issuer_and_serial_der()))
}

fn certificate_inspect(ruby: &Ruby, rb_self: Value) -> Result<String, Error> {
    let cert = certificate_self(ruby, rb_self)?;
    let _ = ruby;
    Ok(format!(
        "#<Moxml::Native::XAdES::Certificate der_bytes={}>",
        cert.inner.0.der().len()
    ))
}

// ---- keys ----------------------------------------------------------------

enum KeyInput<'a> {
    Borrowed(&'a Key),
    Owned(Key),
}

impl KeyInput<'_> {
    fn as_ref(&self) -> &Key {
        match self {
            KeyInput::Borrowed(key) => key,
            KeyInput::Owned(key) => key,
        }
    }
}

fn parse_key_pem(ruby: &Ruby, pem: &str) -> Result<Key, Error> {
    Key::from_pem(pem).map_err(|error| key_error(ruby, error.to_string()))
}

fn key_input<'a>(ruby: &Ruby, value: Value) -> Result<KeyInput<'a>, Error> {
    let converted: Result<&'a KeyHandle, Error> = TryConvert::try_convert(value);
    if let Ok(handle) = converted {
        return Ok(KeyInput::Borrowed(handle.key()));
    }
    if let Ok(text) = String::try_convert(value) {
        if let Ok(key) = Key::from_pem(&text) {
            return Ok(KeyInput::Owned(key));
        }
        let bytes = bytes_of(value)?;
        if let Ok(key) = Key::from_spki_der(&bytes) {
            return Ok(KeyInput::Owned(key));
        }
        return Err(key_error(
            ruby,
            "unsupported XAdES key: expected a PEM or SubjectPublicKeyInfo DER key",
        ));
    }
    if value.respond_to("private_to_pem", false)? {
        let pem: String = value.funcall("private_to_pem", ()).map_err(|error| {
            key_error(ruby, format!("cannot export private key: {error}"))
        })?;
        return Ok(KeyInput::Owned(parse_key_pem(ruby, &pem)?));
    }
    if value.respond_to("public_to_pem", false)? {
        let pem: String = value.funcall("public_to_pem", ()).map_err(|error| {
            key_error(ruby, format!("cannot export public key: {error}"))
        })?;
        return Ok(KeyInput::Owned(parse_key_pem(ruby, &pem)?));
    }
    if value.respond_to("to_pem", false)? {
        let pem: String = value.funcall("to_pem", ()).map_err(|error| {
            key_error(ruby, format!("cannot export key: {error}"))
        })?;
        return Ok(KeyInput::Owned(parse_key_pem(ruby, &pem)?));
    }
    if value.respond_to("to_der", false)? {
        let der: Value = value.funcall("to_der", ()).map_err(|error| {
            key_error(ruby, format!("cannot export key DER: {error}"))
        })?;
        let bytes = bytes_of(der)?;
        if let Ok(key) = Key::from_spki_der(&bytes) {
            return Ok(KeyInput::Owned(key));
        }
    }
    Err(key_error(
        ruby,
        "unsupported XAdES key: pass a Moxml::Native::Key, an OpenSSL key, or PEM string",
    ))
}

// ---- timestamp providers -------------------------------------------------

fn timestamp_provider(ruby: &Ruby, value: Value) -> Result<TimestampProvider, Error> {
    if !value.respond_to("call", false)? {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "timestamp provider must be callable",
        ));
    }
    let opaque = Opaque::from(value);
    Ok(TimestampProvider::new(move |data: &[u8]| {
        let ruby = Ruby::get().map_err(|_| {
            XadesError::Timestamp("timestamp provider called off the Ruby thread".into())
        })?;
        let target = ruby.get_inner(opaque);
        let input = ruby.str_from_slice(data);
        let result: Value = target.funcall("call", (input,)).map_err(|error| {
            XadesError::Timestamp(format!("timestamp provider failed: {error}"))
        })?;
        let Some(string) = RString::from_value(result) else {
            return Err(XadesError::Timestamp(
                "timestamp provider must return the DER bytes of an RFC 3161 TimeStampToken"
                    .into(),
            ));
        };
        let bytes = unsafe { string.as_slice().to_vec() };
        if bytes.is_empty() {
            return Err(XadesError::Timestamp(
                "timestamp provider must return the DER bytes of an RFC 3161 TimeStampToken"
                    .into(),
            ));
        }
        Ok(bytes)
    }))
}

// ---- KeyInfo conversion --------------------------------------------------

fn key_info_from_hash(ruby: &Ruby, hash: RHash) -> Result<KeyInfo, Error> {
    let mut key_info = KeyInfo::default();
    key_info.id = opt_string_from_hash(ruby, hash, &["id"])?;
    key_info.key_name = opt_string_from_hash(ruby, hash, &["key_name", "keyName"])?;
    if let Some(value) = convert::hash_get(ruby, hash, "x509_data")
        .or_else(|| convert::hash_get(ruby, hash, "x509Data"))
    {
        if !value.is_nil() {
            let data_hash = RHash::from_value(value).ok_or_else(|| {
                Error::new(
                    ruby.exception_type_error(),
                    "key_info x509_data must be a Hash",
                )
            })?;
            let mut data = X509Data::default();
            data.certificates = string_list_from_value(
                ruby,
                convert::hash_get(ruby, data_hash, "certificates"),
            )?;
            data.crls = string_list_from_value(ruby, convert::hash_get(ruby, data_hash, "crls"))?;
            data.subject_name =
                opt_string_from_hash(ruby, data_hash, &["subject_name", "subjectName"])?;
            data.subject_key_id = opt_string_from_hash(
                ruby,
                data_hash,
                &["subject_key_id", "subjectKeyId"],
            )?;
            if let Some(issuer_value) = convert::hash_get(ruby, data_hash, "issuer_serial")
                .or_else(|| convert::hash_get(ruby, data_hash, "issuerSerial"))
            {
                if !issuer_value.is_nil() {
                    let issuer_hash = RHash::from_value(issuer_value).ok_or_else(|| {
                        Error::new(
                            ruby.exception_type_error(),
                            "key_info x509_data issuer_serial must be a Hash",
                        )
                    })?;
                    let issuer_name = opt_string_from_hash(
                        ruby,
                        issuer_hash,
                        &["issuer_name", "issuerName"],
                    )?
                    .unwrap_or_default();
                    let serial_number = opt_string_from_hash(
                        ruby,
                        issuer_hash,
                        &["serial_number", "serialNumber"],
                    )?
                    .unwrap_or_default();
                    data.issuer_serial = Some(X509IssuerSerial {
                        issuer_name,
                        serial_number,
                    });
                }
            }
            if let Some(digests_value) = convert::hash_get(ruby, data_hash, "digests") {
                if !digests_value.is_nil() {
                    if let Some(array) = RArray::from_value(digests_value) {
                        for item in array {
                            let dh = RHash::from_value(item).ok_or_else(|| {
                                Error::new(
                                    ruby.exception_type_error(),
                                    "key_info x509_data digests entries must be Hashes",
                                )
                            })?;
                            data.digests.push(X509Digest {
                                algorithm: opt_string_from_hash(ruby, dh, &["algorithm"])?,
                                digest: opt_string_from_hash(ruby, dh, &["digest"])?,
                            });
                        }
                    }
                }
            }
            key_info.x509_data = Some(data);
        }
    }
    if let Some(value) = convert::hash_get(ruby, hash, "key_value")
        .or_else(|| convert::hash_get(ruby, hash, "keyValue"))
    {
        if !value.is_nil() {
            let kv_hash = RHash::from_value(value).ok_or_else(|| {
                Error::new(
                    ruby.exception_type_error(),
                    "key_info key_value must be a Hash",
                )
            })?;
            let mut key_value = KeyValue::default();
            if let Some(rsa_value) = convert::hash_get(ruby, kv_hash, "rsa_key_value")
                .or_else(|| convert::hash_get(ruby, kv_hash, "rsaKeyValue"))
            {
                if !rsa_value.is_nil() {
                    let rh = RHash::from_value(rsa_value).ok_or_else(|| {
                        Error::new(
                            ruby.exception_type_error(),
                            "key_info rsa_key_value must be a Hash",
                        )
                    })?;
                    key_value.rsa_key_value = Some(RsaKeyValue {
                        modulus: opt_string_from_hash(ruby, rh, &["modulus"])?,
                        exponent: opt_string_from_hash(ruby, rh, &["exponent"])?,
                    });
                }
            }
            if let Some(dsa_value) = convert::hash_get(ruby, kv_hash, "dsa_key_value")
                .or_else(|| convert::hash_get(ruby, kv_hash, "dsaKeyValue"))
            {
                if !dsa_value.is_nil() {
                    let dh = RHash::from_value(dsa_value).ok_or_else(|| {
                        Error::new(
                            ruby.exception_type_error(),
                            "key_info dsa_key_value must be a Hash",
                        )
                    })?;
                    key_value.dsa_key_value = Some(DsaKeyValue {
                        p: opt_string_from_hash(ruby, dh, &["p"])?,
                        q: opt_string_from_hash(ruby, dh, &["q"])?,
                        g: opt_string_from_hash(ruby, dh, &["g"])?,
                        y: opt_string_from_hash(ruby, dh, &["y"])?,
                        j: opt_string_from_hash(ruby, dh, &["j"])?,
                        seed: opt_string_from_hash(ruby, dh, &["seed"])?,
                        pgen_counter: opt_string_from_hash(
                            ruby,
                            dh,
                            &["pgen_counter", "pgenCounter"],
                        )?,
                    });
                }
            }
            if let Some(ec_value) = convert::hash_get(ruby, kv_hash, "ec_key_value")
                .or_else(|| convert::hash_get(ruby, kv_hash, "ecKeyValue"))
            {
                if !ec_value.is_nil() {
                    let eh = RHash::from_value(ec_value).ok_or_else(|| {
                        Error::new(
                            ruby.exception_type_error(),
                            "key_info ec_key_value must be a Hash",
                        )
                    })?;
                    key_value.ec_key_value = Some(EcKeyValue {
                        named_curve_uri: opt_string_from_hash(
                            ruby,
                            eh,
                            &["named_curve_uri", "namedCurveUri"],
                        )?,
                        public_key: opt_string_from_hash(ruby, eh, &["public_key", "publicKey"])?,
                    });
                }
            }
            key_info.key_value = Some(key_value);
        }
    }
    Ok(key_info)
}

fn key_info_from_value(ruby: &Ruby, value: Value) -> Result<KeyInfo, Error> {
    let hash = RHash::from_value(value).ok_or_else(|| {
        Error::new(
            ruby.exception_type_error(),
            "key_info must be a Hash of KeyInfo fields",
        )
    })?;
    key_info_from_hash(ruby, hash)
}

// ---- model -> Ruby Hash --------------------------------------------------

fn set_opt_string(ruby: &Ruby, hash: RHash, key: &str, value: Option<&str>) -> Result<(), Error> {
    match value {
        Some(text) => hash.aset(ruby.to_symbol(key), text)?,
        None => hash.aset(ruby.to_symbol(key), ruby.qnil())?,
    }
    Ok(())
}

fn set_opt_bytes(
    ruby: &Ruby,
    hash: RHash,
    key: &str,
    value: Option<&[u8]>,
) -> Result<(), Error> {
    match value {
        Some(bytes) => hash.aset(ruby.to_symbol(key), ruby.str_from_slice(bytes))?,
        None => hash.aset(ruby.to_symbol(key), ruby.qnil())?,
    }
    Ok(())
}

fn set_opt_bool(ruby: &Ruby, hash: RHash, key: &str, value: Option<bool>) -> Result<(), Error> {
    match value {
        Some(v) => hash.aset(ruby.to_symbol(key), v)?,
        None => hash.aset(ruby.to_symbol(key), ruby.qnil())?,
    }
    Ok(())
}

fn timestamp_model_hash(
    ruby: &Ruby,
    id: Option<&str>,
    canonicalization_method: Option<&str>,
    encapsulated_time_stamp: Option<&[u8]>,
    namespace: Option<&str>,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    set_opt_string(ruby, hash, "id", id)?;
    set_opt_string(
        ruby,
        hash,
        "canonicalization_method",
        canonicalization_method,
    )?;
    set_opt_bytes(
        ruby,
        hash,
        "encapsulated_time_stamp",
        encapsulated_time_stamp,
    )?;
    set_opt_string(ruby, hash, "namespace", namespace)?;
    Ok(hash)
}

macro_rules! timestamp_list {
    ($ruby:expr, $stamps:expr) => {{
        let array = $ruby.ary_new_capa($stamps.len());
        for stamp in $stamps {
            array.push(timestamp_model_hash(
                $ruby,
                stamp.id.as_deref(),
                stamp.canonicalization_method.as_deref(),
                stamp.encapsulated_time_stamp.as_deref(),
                stamp.namespace.as_deref(),
            )?)?;
        }
        array
    }};
}

fn renewed_digests_hash(ruby: &Ruby, model: &RenewedDigestsV2) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    set_opt_string(ruby, hash, "id", model.id.as_deref())?;
    hash.aset(
        ruby.to_symbol("canonicalization_method"),
        model.canonicalization_method.as_str(),
    )?;
    hash.aset(ruby.to_symbol("digest_method"), model.digest_method.as_str())?;
    let values = ruby.ary_new_capa(model.values.len());
    for value in &model.values {
        let entry = ruby.hash_new();
        entry.aset(
            ruby.to_symbol("new_sd_digest_value"),
            value.new_sd_digest_value.as_str(),
        )?;
        entry.aset(
            ruby.to_symbol("original_ref_digest"),
            value.original_ref_digest.as_str(),
        )?;
        values.push(entry)?;
    }
    hash.aset(ruby.to_symbol("values"), values)?;
    Ok(hash)
}

fn qualifying_properties_hash(
    ruby: &Ruby,
    qp: &QualifyingProperties,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    set_opt_string(ruby, hash, "target", qp.target.as_deref())?;
    set_opt_string(ruby, hash, "id", qp.id.as_deref())?;
    match &qp.signed_properties {
        Some(signed) => {
            let signed_hash = ruby.hash_new();
            set_opt_string(ruby, signed_hash, "id", signed.id.as_deref())?;
            match &signed.signed_signature_properties {
                Some(props) => {
                    let props_hash = ruby.hash_new();
                    set_opt_string(ruby, props_hash, "id", props.id.as_deref())?;
                    set_opt_string(
                        ruby,
                        props_hash,
                        "signing_time",
                        props.signing_time.as_deref(),
                    )?;
                    match &props.signing_certificate_v2 {
                        Some(cert_list) => {
                            let cert_list_hash = ruby.hash_new();
                            let certs = ruby.ary_new_capa(cert_list.certs.len());
                            for cert in &cert_list.certs {
                                let cert_hash = ruby.hash_new();
                                match &cert.cert_digest {
                                    Some(digest) => {
                                        let digest_hash = ruby.hash_new();
                                        set_opt_string(
                                            ruby,
                                            digest_hash,
                                            "digest_method",
                                            digest.digest_method.as_deref(),
                                        )?;
                                        set_opt_string(
                                            ruby,
                                            digest_hash,
                                            "digest_value",
                                            digest.digest_value.as_deref(),
                                        )?;
                                        cert_hash
                                            .aset(ruby.to_symbol("cert_digest"), digest_hash)?;
                                    }
                                    None => {
                                        cert_hash
                                            .aset(ruby.to_symbol("cert_digest"), ruby.qnil())?;
                                    }
                                }
                                set_opt_string(
                                    ruby,
                                    cert_hash,
                                    "issuer_serial_v2",
                                    cert.issuer_serial_v2.as_deref(),
                                )?;
                                set_opt_string(ruby, cert_hash, "uri", cert.uri.as_deref())?;
                                certs.push(cert_hash)?;
                            }
                            cert_list_hash.aset(ruby.to_symbol("certs"), certs)?;
                            props_hash.aset(
                                ruby.to_symbol("signing_certificate_v2"),
                                cert_list_hash,
                            )?;
                        }
                        None => {
                            props_hash.aset(
                                ruby.to_symbol("signing_certificate_v2"),
                                ruby.qnil(),
                            )?;
                        }
                    }
                    signed_hash
                        .aset(ruby.to_symbol("signed_signature_properties"), props_hash)?;
                }
                None => {
                    signed_hash.aset(
                        ruby.to_symbol("signed_signature_properties"),
                        ruby.qnil(),
                    )?;
                }
            }
            hash.aset(ruby.to_symbol("signed_properties"), signed_hash)?;
        }
        None => {
            hash.aset(ruby.to_symbol("signed_properties"), ruby.qnil())?;
        }
    }
    match &qp.unsigned_properties {
        Some(unsigned) => {
            let unsigned_hash = ruby.hash_new();
            set_opt_string(ruby, unsigned_hash, "id", unsigned.id.as_deref())?;
            match &unsigned.unsigned_signature_properties {
                Some(usp) => {
                    unsigned_hash.aset(
                        ruby.to_symbol("unsigned_signature_properties"),
                        unsigned_signature_properties_hash(ruby, usp)?,
                    )?;
                }
                None => {
                    unsigned_hash.aset(
                        ruby.to_symbol("unsigned_signature_properties"),
                        ruby.qnil(),
                    )?;
                }
            }
            hash.aset(ruby.to_symbol("unsigned_properties"), unsigned_hash)?;
        }
        None => {
            hash.aset(ruby.to_symbol("unsigned_properties"), ruby.qnil())?;
        }
    }
    Ok(hash)
}

fn unsigned_signature_properties_hash(
    ruby: &Ruby,
    usp: &UnsignedSignatureProperties,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    set_opt_string(ruby, hash, "id", usp.id.as_deref())?;
    hash.aset(
        ruby.to_symbol("signature_time_stamps"),
        timestamp_list!(ruby, &usp.signature_time_stamps),
    )?;
    hash.aset(
        ruby.to_symbol("sig_and_refs_time_stamps"),
        timestamp_list!(ruby, &usp.sig_and_refs_time_stamps),
    )?;
    hash.aset(
        ruby.to_symbol("refs_only_time_stamps"),
        timestamp_list!(ruby, &usp.refs_only_time_stamps),
    )?;
    match &usp.certificate_values {
        Some(values) => {
            let vh = ruby.hash_new();
            set_opt_string(ruby, vh, "id", values.id.as_deref())?;
            let certs = ruby.ary_new_capa(values.certificates.len());
            for cert in &values.certificates {
                certs.push(ruby.str_from_slice(cert))?;
            }
            vh.aset(ruby.to_symbol("certificates"), certs)?;
            hash.aset(ruby.to_symbol("certificate_values"), vh)?;
        }
        None => {
            hash.aset(ruby.to_symbol("certificate_values"), ruby.qnil())?;
        }
    }
    match &usp.revocation_values {
        Some(values) => {
            let vh = ruby.hash_new();
            set_opt_string(ruby, vh, "id", values.id.as_deref())?;
            let crls = ruby.ary_new_capa(values.crl_values.len());
            for crl in &values.crl_values {
                crls.push(ruby.str_from_slice(crl))?;
            }
            let ocsps = ruby.ary_new_capa(values.ocsp_values.len());
            for ocsp in &values.ocsp_values {
                ocsps.push(ruby.str_from_slice(ocsp))?;
            }
            vh.aset(ruby.to_symbol("crl_values"), crls)?;
            vh.aset(ruby.to_symbol("ocsp_values"), ocsps)?;
            hash.aset(ruby.to_symbol("revocation_values"), vh)?;
        }
        None => {
            hash.aset(ruby.to_symbol("revocation_values"), ruby.qnil())?;
        }
    }
    hash.aset(
        ruby.to_symbol("archive_time_stamps"),
        timestamp_list!(ruby, &usp.archive_time_stamps),
    )?;
    let renewals = ruby.ary_new_capa(usp.renewed_digests_v2.len());
    for model in &usp.renewed_digests_v2 {
        renewals.push(renewed_digests_hash(ruby, model)?)?;
    }
    hash.aset(ruby.to_symbol("renewed_digests_v2"), renewals)?;
    Ok(hash)
}

fn core_result_hash(
    ruby: &Ruby,
    result: &moxml::signature::SingleVerificationResult,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    set_opt_string(ruby, hash, "signature_id", result.signature_id.as_deref())?;
    hash.aset(ruby.to_symbol("signature_valid"), result.signature_valid)?;
    hash.aset(ruby.to_symbol("code"), result.code.as_str())?;
    set_opt_string(
        ruby,
        hash,
        "error",
        result.error.as_ref().map(|e| e.to_string()).as_deref(),
    )?;
    hash.aset(ruby.to_symbol("valid"), result.is_valid())?;
    hash.aset(ruby.to_symbol("covers_root"), result.coverage.covers_root)?;
    hash.aset(
        ruby.to_symbol("unsigned_elements"),
        result.coverage.unsigned_elements,
    )?;
    let references = ruby.ary_new_capa(result.references.len());
    for reference in &result.references {
        let entry = ruby.hash_new();
        set_opt_string(ruby, entry, "uri", reference.uri.as_deref())?;
        entry.aset(
            ruby.to_symbol("digest_method"),
            reference.digest_method.as_str(),
        )?;
        entry.aset(ruby.to_symbol("expected"), reference.expected.as_str())?;
        entry.aset(ruby.to_symbol("computed"), reference.computed.as_str())?;
        entry.aset(ruby.to_symbol("valid"), reference.is_valid())?;
        references.push(entry)?;
    }
    hash.aset(ruby.to_symbol("references"), references)?;
    Ok(hash)
}

// ---- timestamp token -----------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::XAdES::TimestampToken", free_immediately)]
pub(crate) struct TimestampTokenHandle {
    inner: SendBox<TimestampToken>,
}

fn timestamp_token_self<'a>(ruby: &Ruby, value: Value) -> Result<&'a TimestampTokenHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::XAdES::TimestampToken",
        )
    })
}

fn timestamp_token_parse(ruby: &Ruby, der: Value) -> Result<TimestampTokenHandle, Error> {
    let bytes = bytes_of(der)?;
    let token = TimestampToken::parse(&bytes).map_err(|error| xades_err(ruby, error))?;
    Ok(TimestampTokenHandle {
        inner: SendBox(token),
    })
}

fn timestamp_token_der(ruby: &Ruby, rb_self: Value) -> Result<RString, Error> {
    let token = timestamp_token_self(ruby, rb_self)?;
    Ok(ruby.str_from_slice(&token.inner.0.der))
}

fn timestamp_token_policy(ruby: &Ruby, rb_self: Value) -> Result<String, Error> {
    Ok(timestamp_token_self(ruby, rb_self)?.inner.0.policy.clone())
}

fn timestamp_token_digest_name(ruby: &Ruby, rb_self: Value) -> Result<String, Error> {
    Ok(timestamp_token_self(ruby, rb_self)?.inner.0.digest_name.clone())
}

fn timestamp_token_digest_oid(ruby: &Ruby, rb_self: Value) -> Result<String, Error> {
    Ok(timestamp_token_self(ruby, rb_self)?.inner.0.digest_oid.clone())
}

fn timestamp_token_hashed_message(ruby: &Ruby, rb_self: Value) -> Result<RString, Error> {
    let token = timestamp_token_self(ruby, rb_self)?;
    Ok(ruby.str_from_slice(&token.inner.0.hashed_message))
}

fn timestamp_token_serial_number(ruby: &Ruby, rb_self: Value) -> Result<i64, Error> {
    Ok(timestamp_token_self(ruby, rb_self)?.inner.0.serial_number)
}

fn timestamp_token_gen_time(ruby: &Ruby, rb_self: Value) -> Result<String, Error> {
    Ok(timestamp_token_self(ruby, rb_self)?.inner.0.gen_time.clone())
}

fn timestamp_token_tst_info_der(ruby: &Ruby, rb_self: Value) -> Result<RString, Error> {
    let token = timestamp_token_self(ruby, rb_self)?;
    Ok(ruby.str_from_slice(&token.inner.0.tst_info_der))
}

fn timestamp_token_message_imprint_valid(
    ruby: &Ruby,
    rb_self: Value,
    data: Value,
) -> Result<bool, Error> {
    let token = timestamp_token_self(ruby, rb_self)?;
    let bytes = bytes_of(data)?;
    Ok(token.inner.0.message_imprint_valid(&bytes))
}

fn timestamp_token_signature_valid(
    ruby: &Ruby,
    rb_self: Value,
    certificates: Value,
) -> Result<bool, Error> {
    let token = timestamp_token_self(ruby, rb_self)?;
    let certs = certificates_of(ruby, Some(certificates))?;
    Ok(token.inner.0.signature_valid(&certs))
}

fn timestamp_token_inspect(ruby: &Ruby, rb_self: Value) -> Result<String, Error> {
    let token = timestamp_token_self(ruby, rb_self)?;
    let _ = ruby;
    Ok(format!(
        "#<Moxml::Native::XAdES::TimestampToken policy={:?} digest={} serial={}>",
        token.inner.0.policy, token.inner.0.digest_name, token.inner.0.serial_number
    ))
}

fn timestamp_verification_hash(
    ruby: &Ruby,
    result: &TimestampVerification,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("kind"), result.kind.as_str())?;
    set_opt_string(ruby, hash, "id", result.id.as_deref())?;
    match &result.token {
        Some(token) => {
            let handle = TimestampTokenHandle {
                inner: SendBox(token.clone()),
            };
            hash.aset(ruby.to_symbol("token"), ruby.obj_wrap(handle))?;
        }
        None => {
            hash.aset(ruby.to_symbol("token"), ruby.qnil())?;
        }
    }
    hash.aset(ruby.to_symbol("imprint_valid"), result.imprint_valid)?;
    set_opt_bool(ruby, hash, "signature_valid", result.signature_valid)?;
    set_opt_string(ruby, hash, "error", result.error.as_deref())?;
    hash.aset(ruby.to_symbol("valid"), result.valid())?;
    Ok(hash)
}

fn checks_hash(ruby: &Ruby, checks: &VerificationChecks) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("signature_valid"), checks.signature_valid)?;
    hash.aset(ruby.to_symbol("references_valid"), checks.references_valid)?;
    hash.aset(
        ruby.to_symbol("signed_properties_valid"),
        checks.signed_properties_valid,
    )?;
    hash.aset(
        ruby.to_symbol("signing_certificate_valid"),
        checks.signing_certificate_valid,
    )?;
    hash.aset(
        ruby.to_symbol("signature_timestamp_valid"),
        checks.signature_timestamp_valid,
    )?;
    hash.aset(
        ruby.to_symbol("validation_data_valid"),
        checks.validation_data_valid,
    )?;
    hash.aset(
        ruby.to_symbol("archive_timestamp_valid"),
        checks.archive_timestamp_valid,
    )?;
    hash.aset(
        ruby.to_symbol("certificate_values_valid"),
        checks.certificate_values_valid,
    )?;
    hash.aset(
        ruby.to_symbol("revocation_values_valid"),
        checks.revocation_values_valid,
    )?;
    Ok(hash)
}

fn verification_result_hash(
    ruby: &Ruby,
    result: &VerificationResult,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    match result.requested_profile {
        Some(profile) => {
            hash.aset(ruby.to_symbol("requested_profile"), profile_symbol(ruby, profile))?;
        }
        None => {
            hash.aset(ruby.to_symbol("requested_profile"), ruby.qnil())?;
        }
    }
    match result.detected_profile {
        Some(profile) => {
            hash.aset(ruby.to_symbol("detected_profile"), profile_symbol(ruby, profile))?;
        }
        None => {
            hash.aset(ruby.to_symbol("detected_profile"), ruby.qnil())?;
        }
    }
    hash.aset(ruby.to_symbol("valid"), result.valid)?;
    match &result.core_result {
        Some(core) => {
            hash.aset(ruby.to_symbol("core_result"), core_result_hash(ruby, core)?)?;
        }
        None => {
            hash.aset(ruby.to_symbol("core_result"), ruby.qnil())?;
        }
    }
    match &result.qualifying_properties {
        Some(qp) => {
            hash.aset(
                ruby.to_symbol("qualifying_properties"),
                qualifying_properties_hash(ruby, qp)?,
            )?;
        }
        None => {
            hash.aset(ruby.to_symbol("qualifying_properties"), ruby.qnil())?;
        }
    }
    let timestamp_results = ruby.ary_new_capa(result.timestamp_results.len());
    for stamp in &result.timestamp_results {
        timestamp_results.push(timestamp_verification_hash(ruby, stamp)?)?;
    }
    hash.aset(ruby.to_symbol("timestamp_results"), timestamp_results)?;
    let archive_results = ruby.ary_new_capa(result.archive_timestamp_results.len());
    for stamp in &result.archive_timestamp_results {
        archive_results.push(timestamp_verification_hash(ruby, stamp)?)?;
    }
    hash.aset(ruby.to_symbol("archive_timestamp_results"), archive_results)?;
    let errors = ruby.ary_new_capa(result.errors.len());
    for error in &result.errors {
        errors.push(error.as_str())?;
    }
    hash.aset(ruby.to_symbol("errors"), errors)?;
    set_opt_string(ruby, hash, "signature_id", result.signature_id.as_deref())?;
    hash.aset(ruby.to_symbol("checks"), checks_hash(ruby, &result.checks)?)?;
    Ok(hash)
}

fn renewal_entry_hash(ruby: &Ruby, entry: &RenewalEntryResult) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    set_opt_string(ruby, hash, "uri", entry.uri.as_deref())?;
    hash.aset(
        ruby.to_symbol("original_ref_digest"),
        entry.original_ref_digest.as_str(),
    )?;
    hash.aset(
        ruby.to_symbol("new_sd_digest_value"),
        entry.new_sd_digest_value.as_str(),
    )?;
    hash.aset(
        ruby.to_symbol("reference_matched"),
        entry.reference_matched,
    )?;
    hash.aset(ruby.to_symbol("digest_matched"), entry.digest_matched)?;
    hash.aset(ruby.to_symbol("valid"), entry.valid())?;
    Ok(hash)
}

fn renewal_verification_hash(
    ruby: &Ruby,
    verification: &RenewedDigestsVerification,
) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("valid"), verification.valid)?;
    let entries = ruby.ary_new_capa(verification.entries.len());
    for entry in &verification.entries {
        entries.push(renewal_entry_hash(ruby, entry)?)?;
    }
    hash.aset(ruby.to_symbol("entries"), entries)?;
    let errors = ruby.ary_new_capa(verification.errors.len());
    for error in &verification.errors {
        errors.push(error.as_str())?;
    }
    hash.aset(ruby.to_symbol("errors"), errors)?;
    Ok(hash)
}

// ---- resolver bridge -----------------------------------------------------

enum ResolverInput {
    Map(HashMap<String, Vec<u8>>),
    Ruby(Opaque<Value>),
}

impl DetachedResolver for ResolverInput {
    fn resolve(&self, uri: &str) -> Option<Vec<u8>> {
        match self {
            ResolverInput::Map(map) => map.get(uri).cloned(),
            ResolverInput::Ruby(opaque) => {
                let ruby = Ruby::get().ok()?;
                let target = ruby.get_inner(*opaque);
                let uri_value = ruby.str_new(uri).as_value();
                let result: Value = target.funcall("call", (uri_value,)).ok()?;
                if result.is_nil() {
                    return None;
                }
                bytes_of(result).ok()
            }
        }
    }
}

fn resolver_input(ruby: &Ruby, value: Option<Value>) -> Result<Option<ResolverInput>, Error> {
    let Some(value) = value else {
        return Ok(None);
    };
    if value.is_nil() {
        return Ok(None);
    }
    if let Some(hash) = RHash::from_value(value) {
        let mut map = HashMap::new();
        hash.foreach(|key: Value, val: Value| -> Result<magnus::r_hash::ForEach, Error> {
            if !val.is_nil() {
                map.insert(convert::value_to_string(key)?, bytes_of(val)?);
            }
            Ok(magnus::r_hash::ForEach::Continue)
        })?;
        return Ok(Some(ResolverInput::Map(map)));
    }
    if value.respond_to("call", false)? {
        return Ok(Some(ResolverInput::Ruby(Opaque::from(value))));
    }
    Err(Error::new(
        ruby.exception_arg_error(),
        "resolver must be a Hash, Proc or Method",
    ))
}

// ---- operations ----------------------------------------------------------

fn document_of(ruby: &Ruby, value: Value) -> Result<(crate::DocumentHandle, bool), Error> {
    // Return document handle plus whether it came from a node (the node
    // path borrows the shared document state for sign/verify).
    if let Ok(handle) = fast_document(ruby, value) {
        return Ok((crate::DocumentHandle::from_shared(
            std::sync::Arc::clone(&handle.inner),
        ), false));
    }
    if let Ok(node) = crate::fast_node(ruby, value) {
        return Ok((crate::DocumentHandle::from_shared(
            std::sync::Arc::clone(&node.doc),
        ), true));
    }
    Err(Error::new(
        ruby.exception_type_error(),
        "expected a Moxml::Native::Document or Moxml::Native::Node",
    ))
}

fn xades_sign(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value), (), (), (), RHash, ()>(args)?;
    let (document_value, key_value): (Value, Value) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let profile = match opts.get("profile") {
        Some(value) => profile_of(ruby, value)?,
        None => Profile::BB,
    };
    let certificate_value = opts.get("certificate").ok_or_else(|| {
        Error::new(
            ruby.exception_arg_error(),
            "XAdES signing requires certificate: (signing certificate)",
        )
    })?;
    let certificate = certificate_of(ruby, certificate_value)?;
    let key = key_input(ruby, key_value)?;

    let mut options = SignOptions::default();
    options.profile = profile;
    options.certificate = Some(certificate);
    options.chain = certificates_of(ruby, opts.get("chain"))?;
    if let Some(value) = opts.get("key_info") {
        options.key_info = Some(key_info_from_value(ruby, value)?);
    }
    options.signature_id = opts.opt_string("signature_id")?;
    options.signed_properties_id = opts.opt_string("signed_properties_id")?;
    options.qualifying_properties_id = opts.opt_string("qualifying_properties_id")?;
    options.unsigned_properties_id = opts.opt_string("unsigned_properties_id")?;
    options.certificate_uri = opts.opt_string("certificate_uri")?;
    options.certificate_digest_method = opts.opt_string("certificate_digest_method")?;
    options.canonicalization_method = opts.opt_string("canonicalization_method")?;
    options.digest_method = opts.opt_string("digest_method")?;
    options.signature_method = opts.opt_string("signature_method")?;
    if let Some(value) = opts.get("signature_context") {
        options.signature_context = Some(bytes_of(value)?);
    }
    if opts.has("transforms") {
        if let Some(value) = opts.get("transforms") {
            if !value.is_nil() {
                options.transforms = Some(convert::array_to_strings(value)?);
            }
        }
    }
    if let Some(value) = opts.opt_string("reference_uri")? {
        options.reference_uri = value;
    }
    options.signing_time = opts.opt_string("signing_time")?;
    if let Some(value) = opts.get("timestamp_provider") {
        options.timestamp_provider = Some(timestamp_provider(ruby, value)?);
    }
    if let Some(value) = opts.get("archive_timestamp_provider") {
        options.archive_timestamp_provider = Some(timestamp_provider(ruby, value)?);
    }
    options.crls = der_bytes_list(ruby, opts.get("crls"))?;
    options.ocsp_responses = der_bytes_list(ruby, opts.get("ocsp_responses"))?;
    if let Some(value) = opts.get("validation_certificates") {
        if !value.is_nil() {
            options.validation_certificates = Some(certificates_of(ruby, Some(value))?);
        }
    }

    let doc_handle = {
        if let Ok(handle) = fast_document(ruby, document_value) {
            crate::DocumentHandle::from_shared(std::sync::Arc::clone(&handle.inner))
        } else if let Ok(node) = crate::fast_node(ruby, document_value) {
            crate::DocumentHandle::from_shared(std::sync::Arc::clone(&node.doc))
        } else {
            return Err(Error::new(
                ruby.exception_type_error(),
                "expected a Moxml::Native::Document or Moxml::Native::Node",
            ));
        }
    };
    let result = {
        let mut state = lock_doc(&doc_handle.inner);
        xades::sign(&mut state.doc, key.as_ref(), &options)
            .map_err(|error| xades_err(ruby, error))?
    };
    let hash = ruby.hash_new();
    let signature_element = arena_handle(&doc_handle.inner, result.signature_element);
    hash.aset(
        ruby.to_symbol("signature_element"),
        ruby.obj_wrap(signature_element),
    )?;
    set_opt_string(ruby, hash, "signature_id", result.signature_id())?;
    hash.aset(
        ruby.to_symbol("profile"),
        profile_symbol(ruby, result.profile),
    )?;
    hash.aset(ruby.to_symbol("profile_label"), result.profile_label())?;
    hash.aset(ruby.to_symbol("signing_time"), result.signing_time.as_str())?;
    hash.aset(
        ruby.to_symbol("signature_value"),
        ruby.str_from_slice(&result.signature_value),
    )?;
    hash.aset(
        ruby.to_symbol("qualifying_properties"),
        qualifying_properties_hash(ruby, &result.qualifying_properties)?,
    )?;
    hash.aset(
        ruby.to_symbol("signature"),
        sig::signature_hash(ruby, &result.signature)?,
    )?;
    Ok(hash)
}

fn xades_verify(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value,), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (document_value,): (Value,) = args.required;
    let (key_value,): (Option<Value>,) = args.optional;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let key = match key_value {
        Some(value) if !value.is_nil() => Some(key_input(ruby, value)?),
        _ => None,
    };
    let profile = match opts.get("profile") {
        Some(value) => profile_from_value_or_nil(ruby, Some(value))?,
        None => None,
    };
    let verify_options = VerifyOptions {
        profile,
        tsa_certificates: certificates_of(ruby, opts.get("tsa_certificates"))?,
        certificates: certificates_of(ruby, opts.get("certificates"))?,
        signature_id: opts.opt_string("signature_id")?,
    };
    let doc_handle = if let Ok(handle) = fast_document(ruby, document_value) {
        crate::DocumentHandle::from_shared(std::sync::Arc::clone(&handle.inner))
    } else if let Ok(node) = crate::fast_node(ruby, document_value) {
        crate::DocumentHandle::from_shared(std::sync::Arc::clone(&node.doc))
    } else {
        return Err(Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Document or Moxml::Native::Node",
        ));
    };
    let result = {
        let state = lock_doc(&doc_handle.inner);
        xades::verify(&state.doc, key.as_ref().map(KeyInput::as_ref), &verify_options)
            .map_err(|error| xades_err(ruby, error))?
    };
    verification_result_hash(ruby, &result)
}

fn xades_renew_digests(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (document_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = RenewOptions {
        digest_method: opts.opt_string("digest_method")?,
        canonicalization_method: opts.opt_string("canonicalization_method")?,
        id: opts.opt_string("id")?,
        signature_id: opts.opt_string("signature_id")?,
    };
    let resolver = resolver_input(ruby, opts.get("resolver"))?;
    let doc_handle = document_of(ruby, document_value)?.0;
    let model = {
        let mut state = lock_doc(&doc_handle.inner);
        let resolver_ref: Option<&dyn DetachedResolver> =
            resolver.as_ref().map(|r| r as &dyn DetachedResolver);
        xades::renew_digests(&mut state.doc, &options, resolver_ref)
            .map_err(|error| xades_err(ruby, error))?
    };
    renewed_digests_hash(ruby, &model)
}

fn xades_build_renewed_digests_v2(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (document_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = RenewOptions {
        digest_method: opts.opt_string("digest_method")?,
        canonicalization_method: opts.opt_string("canonicalization_method")?,
        id: opts.opt_string("id")?,
        signature_id: opts.opt_string("signature_id")?,
    };
    let resolver = resolver_input(ruby, opts.get("resolver"))?;
    let doc_handle = document_of(ruby, document_value)?.0;
    let model = {
        let state = lock_doc(&doc_handle.inner);
        let resolver_ref: Option<&dyn DetachedResolver> =
            resolver.as_ref().map(|r| r as &dyn DetachedResolver);
        xades::build_renewed_digests_v2(&state.doc, &options, resolver_ref)
            .map_err(|error| xades_err(ruby, error))?
    };
    renewed_digests_hash(ruby, &model)
}

fn xades_verify_renewed_digests(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (document_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let options = RenewVerifyOptions {
        signature_id: opts.opt_string("signature_id")?,
    };
    let resolver = resolver_input(ruby, opts.get("resolver"))?;
    let doc_handle = document_of(ruby, document_value)?.0;
    let result = {
        let state = lock_doc(&doc_handle.inner);
        let resolver_ref: Option<&dyn DetachedResolver> =
            resolver.as_ref().map(|r| r as &dyn DetachedResolver);
        xades::verify_renewed_digests(&state.doc, &options, resolver_ref)
    };
    renewal_verification_hash(ruby, &result)
}

// ---- certificate constructors -------------------------------------------

fn certificate_from_der(ruby: &Ruby, der: Value) -> Result<CertificateHandle, Error> {
    let bytes = bytes_of(der)?;
    let cert = X509Certificate::from_der(&bytes).map_err(|error| xades_err(ruby, error))?;
    Ok(CertificateHandle {
        inner: SendBox(cert),
    })
}

fn certificate_from_pem(ruby: &Ruby, pem: String) -> Result<CertificateHandle, Error> {
    let cert = X509Certificate::from_pem(&pem).map_err(|error| xades_err(ruby, error))?;
    Ok(CertificateHandle {
        inner: SendBox(cert),
    })
}

fn certificate_from_bytes(ruby: &Ruby, bytes_value: Value) -> Result<CertificateHandle, Error> {
    let bytes = bytes_of(bytes_value)?;
    let cert = X509Certificate::from_bytes(&bytes).map_err(|error| xades_err(ruby, error))?;
    Ok(CertificateHandle {
        inner: SendBox(cert),
    })
}

// ---- init ----------------------------------------------------------------

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    native.define_error("XadesError", convert::exception_class(ruby, "Moxml::Native::Error"))?;

    let xades = native.define_module("XAdES")?;
    // Also expose the module under Moxml::Native::Signature::XAdES,
    // mirroring the facade's Moxml::Signature::XAdES nesting.
    if let Ok(signature) = native.funcall::<_, _, magnus::RModule>("const_get", ("Signature",)) {
        signature.const_set("XAdES", xades)?;
    }
    xades.const_set("XADES_NS", moxml::signature::xades::XADES_NS)?;
    xades.const_set("XADES141_NS", moxml::signature::xades::XADES141_NS)?;
    xades.const_set(
        "SIGNED_PROPERTIES_TYPE",
        moxml::signature::xades::SIGNED_PROPERTIES_TYPE,
    )?;

    let profile = xades.define_module("Profile")?;
    profile.const_set("B_B", ruby.to_symbol("xades_b_b"))?;
    profile.const_set("B_T", ruby.to_symbol("xades_b_t"))?;
    profile.const_set("B_LT", ruby.to_symbol("xades_b_lt"))?;
    profile.const_set("B_LTA", ruby.to_symbol("xades_b_lta"))?;
    profile.define_module_function("normalize", function!(profile_normalize, 1))?;
    profile.define_module_function("label", function!(profile_label, 1))?;
    profile.define_module_function("level", function!(profile_level, 1))?;
    profile.define_module_function("at_least?", function!(profile_at_least, 2))?;
    profile.define_module_function("detect", function!(profile_detect, 1))?;

    let certificate = xades.define_class("Certificate", ruby.class_object())?;
    certificate.define_singleton_method("from_der", function!(certificate_from_der, 1))?;
    certificate.define_singleton_method("from_pem", function!(certificate_from_pem, 1))?;
    certificate.define_singleton_method("from_bytes", function!(certificate_from_bytes, 1))?;
    certificate.define_method("der", method!(certificate_der, 0))?;
    certificate.define_method("to_der", method!(certificate_der, 0))?;
    certificate.define_method("serial_number", method!(certificate_serial_number, 0))?;
    certificate.define_method("issuer_der", method!(certificate_issuer_der, 0))?;
    certificate.define_method("subject_der", method!(certificate_subject_der, 0))?;
    certificate.define_method(
        "subject_public_key_info",
        method!(certificate_spki_der, 0),
    )?;
    certificate.define_method("subject_key_identifier", method!(certificate_ski, 0))?;
    certificate.define_method(
        "issuer_and_serial_der",
        method!(certificate_issuer_and_serial_der, 0),
    )?;
    certificate.define_method("inspect", method!(certificate_inspect, 0))?;

    let token = xades.define_class("TimestampToken", ruby.class_object())?;
    token.define_singleton_method("parse", function!(timestamp_token_parse, 1))?;
    token.define_method("der", method!(timestamp_token_der, 0))?;
    token.define_method("policy", method!(timestamp_token_policy, 0))?;
    token.define_method("digest_name", method!(timestamp_token_digest_name, 0))?;
    token.define_method("digest_oid", method!(timestamp_token_digest_oid, 0))?;
    token.define_method("hashed_message", method!(timestamp_token_hashed_message, 0))?;
    token.define_method("serial_number", method!(timestamp_token_serial_number, 0))?;
    token.define_method("gen_time", method!(timestamp_token_gen_time, 0))?;
    token.define_method("tst_info_der", method!(timestamp_token_tst_info_der, 0))?;
    token.define_method(
        "message_imprint_valid?",
        method!(timestamp_token_message_imprint_valid, 1),
    )?;
    token.define_method(
        "signature_valid?",
        method!(timestamp_token_signature_valid, 1),
    )?;
    token.define_method("inspect", method!(timestamp_token_inspect, 0))?;

    xades.define_module_function("sign", function!(xades_sign, -1))?;
    xades.define_module_function("verify", function!(xades_verify, -1))?;
    xades.define_module_function("renew_digests", function!(xades_renew_digests, -1))?;
    xades.define_module_function(
        "build_renewed_digests_v2",
        function!(xades_build_renewed_digests_v2, -1),
    )?;
    xades.define_module_function(
        "verify_renewed_digests",
        function!(xades_verify_renewed_digests, -1),
    )?;

    Ok(())
}
