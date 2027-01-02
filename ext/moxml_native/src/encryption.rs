//! XML Encryption 1.1 face (`moxml::encryption`): model <-> Ruby Hash
//! conversion, parser/serializer, algorithm table and RSA key transport.

use std::sync::Arc;

use magnus::scan_args::scan_args;
use magnus::{function, prelude::*, Error, RArray, RHash, RString, Ruby, TryConvert, Value};
use moxml::encryption::{
    self, AgreementMethod, CipherReference, ConcatKdfParams, EncryptedData, EncryptedKey,
    EncryptedType, EncryptionError, EncryptionMethod, KeyDerivationMethod, KeyInfo, ReferenceList,
};
use moxml::signature::{
    DsaKeyValue, EcKeyValue, KeyValue, RsaKeyValue, X509Data, X509Digest, X509IssuerSerial,
};

use crate::convert;
use crate::{fast_document, fast_node, lock_doc};

fn encryption_err(ruby: &Ruby, error: EncryptionError) -> Error {
    convert::class_error(ruby, "Moxml::Native::EncryptionError", error.to_string())
}

fn bytes_of(value: Value) -> Result<Vec<u8>, Error> {
    if let Some(string) = RString::from_value(value) {
        return Ok(unsafe { string.as_slice().to_vec() });
    }
    Ok(convert::value_to_string(value)?.into_bytes())
}

// ---- Ruby hash accessors --------------------------------------------------

fn get_string(ruby: &Ruby, hash: RHash, key: &str) -> Result<Option<String>, Error> {
    match convert::hash_get(ruby, hash, key) {
        Some(value) => Ok(Some(convert::value_to_string(value)?)),
        None => Ok(None),
    }
}

fn get_bytes(ruby: &Ruby, hash: RHash, key: &str) -> Result<Option<Vec<u8>>, Error> {
    match convert::hash_get(ruby, hash, key) {
        Some(value) => Ok(Some(bytes_of(value)?)),
        None => Ok(None),
    }
}

fn get_u32(ruby: &Ruby, hash: RHash, key: &str) -> Result<Option<u32>, Error> {
    let Some(value) = convert::hash_get(ruby, hash, key) else {
        return Ok(None);
    };
    let int: i64 = TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            format!("{key} must be an Integer"),
        )
    })?;
    u32::try_from(int).map(Some).map_err(|_| {
        Error::new(
            ruby.exception_arg_error(),
            format!("{key} must fit in a 32-bit unsigned integer"),
        )
    })
}

fn get_hash(ruby: &Ruby, hash: RHash, key: &str) -> Result<Option<RHash>, Error> {
    match convert::hash_get(ruby, hash, key) {
        Some(value) => match RHash::from_value(value) {
            Some(inner) => Ok(Some(inner)),
            None => Err(Error::new(
                ruby.exception_type_error(),
                format!("{key} must be a Hash"),
            )),
        },
        None => Ok(None),
    }
}

fn get_string_list(ruby: &Ruby, hash: RHash, key: &str) -> Result<Vec<String>, Error> {
    match convert::hash_get(ruby, hash, key) {
        Some(value) => {
            if value.is_nil() {
                return Ok(Vec::new());
            }
            convert::array_to_strings(value)
        }
        None => Ok(Vec::new()),
    }
}

fn get_hash_list(ruby: &Ruby, hash: RHash, key: &str) -> Result<Vec<RHash>, Error> {
    match convert::hash_get(ruby, hash, key) {
        Some(value) => {
            if value.is_nil() {
                return Ok(Vec::new());
            }
            let array = RArray::from_value(value).ok_or_else(|| {
                Error::new(
                    ruby.exception_type_error(),
                    format!("{key} must be an Array of Hashes"),
                )
            })?;
            let mut out = Vec::with_capacity(array.len());
            for item in array {
                let inner = RHash::from_value(item).ok_or_else(|| {
                    Error::new(
                        ruby.exception_type_error(),
                        format!("{key} entries must be Hashes"),
                    )
                })?;
                out.push(inner);
            }
            Ok(out)
        }
        None => Ok(Vec::new()),
    }
}

fn set_opt_string(
    ruby: &Ruby,
    hash: RHash,
    key: &str,
    value: Option<&String>,
) -> Result<(), Error> {
    match value {
        Some(text) => hash.aset(ruby.to_symbol(key), text.as_str()),
        None => hash.aset(ruby.to_symbol(key), ruby.qnil()),
    }
}

fn set_opt_bytes(
    ruby: &Ruby,
    hash: RHash,
    key: &str,
    value: Option<&Vec<u8>>,
) -> Result<(), Error> {
    match value {
        Some(bytes) => hash.aset(ruby.to_symbol(key), ruby.str_from_slice(bytes)),
        None => hash.aset(ruby.to_symbol(key), ruby.qnil()),
    }
}

fn set_opt_u32(ruby: &Ruby, hash: RHash, key: &str, value: Option<u32>) -> Result<(), Error> {
    match value {
        Some(number) => hash.aset(ruby.to_symbol(key), number),
        None => hash.aset(ruby.to_symbol(key), ruby.qnil()),
    }
}

// ---- model -> Ruby Hash ---------------------------------------------------

fn method_hash(ruby: &Ruby, method: &EncryptionMethod) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("algorithm"), method.algorithm.as_str())?;
    set_opt_u32(ruby, hash, "key_size", method.key_size)?;
    set_opt_string(ruby, hash, "digest_method", method.digest_method.as_ref())?;
    set_opt_string(ruby, hash, "mgf_algorithm", method.mgf_algorithm.as_ref())?;
    set_opt_bytes(ruby, hash, "oaep_params", method.oaep_params.as_ref())?;
    Ok(hash)
}

fn cipher_reference_hash(ruby: &Ruby, reference: &CipherReference) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("uri"), reference.uri.as_str())?;
    let transforms = ruby.ary_new_capa(reference.transforms.len());
    for transform in &reference.transforms {
        transforms.push(transform.as_str())?;
    }
    hash.aset(ruby.to_symbol("transforms"), transforms)?;
    Ok(hash)
}

fn key_value_hash(ruby: &Ruby, key_value: &KeyValue) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    match &key_value.rsa_key_value {
        Some(rsa) => {
            let inner = ruby.hash_new();
            set_opt_string(ruby, inner, "modulus", rsa.modulus.as_ref())?;
            set_opt_string(ruby, inner, "exponent", rsa.exponent.as_ref())?;
            hash.aset(ruby.to_symbol("rsa_key_value"), inner)?;
        }
        None => hash.aset(ruby.to_symbol("rsa_key_value"), ruby.qnil())?,
    }
    match &key_value.dsa_key_value {
        Some(dsa) => {
            let inner = ruby.hash_new();
            set_opt_string(ruby, inner, "p", dsa.p.as_ref())?;
            set_opt_string(ruby, inner, "q", dsa.q.as_ref())?;
            set_opt_string(ruby, inner, "g", dsa.g.as_ref())?;
            set_opt_string(ruby, inner, "y", dsa.y.as_ref())?;
            set_opt_string(ruby, inner, "j", dsa.j.as_ref())?;
            set_opt_string(ruby, inner, "seed", dsa.seed.as_ref())?;
            set_opt_string(ruby, inner, "pgen_counter", dsa.pgen_counter.as_ref())?;
            hash.aset(ruby.to_symbol("dsa_key_value"), inner)?;
        }
        None => hash.aset(ruby.to_symbol("dsa_key_value"), ruby.qnil())?,
    }
    match &key_value.ec_key_value {
        Some(ec) => {
            let inner = ruby.hash_new();
            set_opt_string(ruby, inner, "named_curve_uri", ec.named_curve_uri.as_ref())?;
            set_opt_string(ruby, inner, "public_key", ec.public_key.as_ref())?;
            hash.aset(ruby.to_symbol("ec_key_value"), inner)?;
        }
        None => hash.aset(ruby.to_symbol("ec_key_value"), ruby.qnil())?,
    }
    Ok(hash)
}

fn x509_data_hash(ruby: &Ruby, data: &X509Data) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    let certificates = ruby.ary_new_capa(data.certificates.len());
    for cert in &data.certificates {
        certificates.push(cert.as_str())?;
    }
    hash.aset(ruby.to_symbol("certificates"), certificates)?;
    set_opt_string(ruby, hash, "subject_name", data.subject_name.as_ref())?;
    match &data.issuer_serial {
        Some(serial) => {
            let inner = ruby.hash_new();
            inner.aset(ruby.to_symbol("issuer_name"), serial.issuer_name.as_str())?;
            inner.aset(
                ruby.to_symbol("serial_number"),
                serial.serial_number.as_str(),
            )?;
            hash.aset(ruby.to_symbol("issuer_serial"), inner)?;
        }
        None => hash.aset(ruby.to_symbol("issuer_serial"), ruby.qnil())?,
    }
    set_opt_string(ruby, hash, "subject_key_id", data.subject_key_id.as_ref())?;
    let crls = ruby.ary_new_capa(data.crls.len());
    for crl in &data.crls {
        crls.push(crl.as_str())?;
    }
    hash.aset(ruby.to_symbol("crls"), crls)?;
    let digests = ruby.ary_new_capa(data.digests.len());
    for digest in &data.digests {
        let inner = ruby.hash_new();
        set_opt_string(ruby, inner, "algorithm", digest.algorithm.as_ref())?;
        set_opt_string(ruby, inner, "digest", digest.digest.as_ref())?;
        digests.push(inner)?;
    }
    hash.aset(ruby.to_symbol("digests"), digests)?;
    Ok(hash)
}

fn key_info_hash(ruby: &Ruby, key_info: &KeyInfo) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    set_opt_string(ruby, hash, "id", key_info.id.as_ref())?;
    set_opt_string(ruby, hash, "key_name", key_info.key_name.as_ref())?;
    match &key_info.key_value {
        Some(key_value) => hash.aset(
            ruby.to_symbol("key_value"),
            key_value_hash(ruby, key_value)?,
        )?,
        None => hash.aset(ruby.to_symbol("key_value"), ruby.qnil())?,
    }
    match &key_info.x509_data {
        Some(data) => hash.aset(ruby.to_symbol("x509_data"), x509_data_hash(ruby, data)?)?,
        None => hash.aset(ruby.to_symbol("x509_data"), ruby.qnil())?,
    }
    let keys = ruby.ary_new_capa(key_info.encrypted_keys.len());
    for key in &key_info.encrypted_keys {
        keys.push(encrypted_key_hash(ruby, key)?)?;
    }
    hash.aset(ruby.to_symbol("encrypted_keys"), keys)?;
    let agreements = ruby.ary_new_capa(key_info.agreement_methods.len());
    for agreement in &key_info.agreement_methods {
        agreements.push(agreement_method_hash(ruby, agreement)?)?;
    }
    hash.aset(ruby.to_symbol("agreement_methods"), agreements)?;
    let raw = ruby.ary_new_capa(key_info.raw_elements.len());
    for element in &key_info.raw_elements {
        raw.push(element.as_str())?;
    }
    hash.aset(ruby.to_symbol("raw_elements"), raw)?;
    Ok(hash)
}

fn concat_kdf_hash(ruby: &Ruby, params: &ConcatKdfParams) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    set_opt_string(ruby, hash, "algorithm_id", params.algorithm_id.as_ref())?;
    set_opt_string(ruby, hash, "party_u_info", params.party_u_info.as_ref())?;
    set_opt_string(ruby, hash, "party_v_info", params.party_v_info.as_ref())?;
    set_opt_string(ruby, hash, "supp_pub_info", params.supp_pub_info.as_ref())?;
    set_opt_string(ruby, hash, "supp_priv_info", params.supp_priv_info.as_ref())?;
    set_opt_string(ruby, hash, "digest_method", params.digest_method.as_ref())?;
    Ok(hash)
}

fn key_derivation_hash(ruby: &Ruby, method: &KeyDerivationMethod) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("algorithm"), method.algorithm.as_str())?;
    match &method.concat_kdf_params {
        Some(params) => hash.aset(
            ruby.to_symbol("concat_kdf_params"),
            concat_kdf_hash(ruby, params)?,
        )?,
        None => hash.aset(ruby.to_symbol("concat_kdf_params"), ruby.qnil())?,
    }
    Ok(hash)
}

fn agreement_method_hash(ruby: &Ruby, method: &AgreementMethod) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("algorithm"), method.algorithm.as_str())?;
    set_opt_bytes(ruby, hash, "ka_nonce", method.ka_nonce.as_ref())?;
    match &method.key_derivation_method {
        Some(derivation) => hash.aset(
            ruby.to_symbol("key_derivation_method"),
            key_derivation_hash(ruby, derivation)?,
        )?,
        None => hash.aset(ruby.to_symbol("key_derivation_method"), ruby.qnil())?,
    }
    match &method.originator_key_info {
        Some(key_info) => hash.aset(
            ruby.to_symbol("originator_key_info"),
            key_info_hash(ruby, key_info)?,
        )?,
        None => hash.aset(ruby.to_symbol("originator_key_info"), ruby.qnil())?,
    }
    match &method.recipient_key_info {
        Some(key_info) => hash.aset(
            ruby.to_symbol("recipient_key_info"),
            key_info_hash(ruby, key_info)?,
        )?,
        None => hash.aset(ruby.to_symbol("recipient_key_info"), ruby.qnil())?,
    }
    Ok(hash)
}

fn reference_list_hash(ruby: &Ruby, list: &ReferenceList) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    let data = ruby.ary_new_capa(list.data_references.len());
    for uri in &list.data_references {
        data.push(uri.as_str())?;
    }
    hash.aset(ruby.to_symbol("data_references"), data)?;
    let keys = ruby.ary_new_capa(list.key_references.len());
    for uri in &list.key_references {
        keys.push(uri.as_str())?;
    }
    hash.aset(ruby.to_symbol("key_references"), keys)?;
    Ok(hash)
}

fn encrypted_type_hash(ruby: &Ruby, base: &EncryptedType) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    set_opt_string(ruby, hash, "id", base.id.as_ref())?;
    set_opt_string(ruby, hash, "type_uri", base.type_uri.as_ref())?;
    set_opt_string(ruby, hash, "mime_type", base.mime_type.as_ref())?;
    set_opt_string(ruby, hash, "encoding", base.encoding.as_ref())?;
    match &base.encryption_method {
        Some(method) => hash.aset(
            ruby.to_symbol("encryption_method"),
            method_hash(ruby, method)?,
        )?,
        None => hash.aset(ruby.to_symbol("encryption_method"), ruby.qnil())?,
    }
    match &base.key_info {
        Some(key_info) => hash.aset(ruby.to_symbol("key_info"), key_info_hash(ruby, key_info)?)?,
        None => hash.aset(ruby.to_symbol("key_info"), ruby.qnil())?,
    }
    set_opt_bytes(ruby, hash, "cipher_value", base.cipher_value.as_ref())?;
    match &base.cipher_reference {
        Some(reference) => hash.aset(
            ruby.to_symbol("cipher_reference"),
            cipher_reference_hash(ruby, reference)?,
        )?,
        None => hash.aset(ruby.to_symbol("cipher_reference"), ruby.qnil())?,
    }
    Ok(hash)
}

fn encrypted_data_hash(ruby: &Ruby, model: &EncryptedData) -> Result<RHash, Error> {
    encrypted_type_hash(ruby, &model.base)
}

fn encrypted_key_hash(ruby: &Ruby, model: &EncryptedKey) -> Result<RHash, Error> {
    let hash = encrypted_type_hash(ruby, &model.base)?;
    set_opt_string(ruby, hash, "recipient", model.recipient.as_ref())?;
    match &model.reference_list {
        Some(list) => hash.aset(
            ruby.to_symbol("reference_list"),
            reference_list_hash(ruby, list)?,
        )?,
        None => hash.aset(ruby.to_symbol("reference_list"), ruby.qnil())?,
    }
    set_opt_string(
        ruby,
        hash,
        "carried_key_name",
        model.carried_key_name.as_ref(),
    )?;
    Ok(hash)
}

// ---- Ruby Hash -> model ---------------------------------------------------

fn key_value_from_hash(ruby: &Ruby, hash: RHash) -> Result<KeyValue, Error> {
    let mut out = KeyValue::default();
    if let Some(rsa) = get_hash(ruby, hash, "rsa_key_value")? {
        out.rsa_key_value = Some(RsaKeyValue {
            modulus: get_string(ruby, rsa, "modulus")?,
            exponent: get_string(ruby, rsa, "exponent")?,
        });
    }
    if let Some(dsa) = get_hash(ruby, hash, "dsa_key_value")? {
        out.dsa_key_value = Some(DsaKeyValue {
            p: get_string(ruby, dsa, "p")?,
            q: get_string(ruby, dsa, "q")?,
            g: get_string(ruby, dsa, "g")?,
            y: get_string(ruby, dsa, "y")?,
            j: get_string(ruby, dsa, "j")?,
            seed: get_string(ruby, dsa, "seed")?,
            pgen_counter: get_string(ruby, dsa, "pgen_counter")?,
        });
    }
    if let Some(ec) = get_hash(ruby, hash, "ec_key_value")? {
        out.ec_key_value = Some(EcKeyValue {
            named_curve_uri: get_string(ruby, ec, "named_curve_uri")?,
            public_key: get_string(ruby, ec, "public_key")?,
        });
    }
    Ok(out)
}

fn x509_data_from_hash(ruby: &Ruby, hash: RHash) -> Result<X509Data, Error> {
    let mut out = X509Data {
        certificates: get_string_list(ruby, hash, "certificates")?,
        subject_name: get_string(ruby, hash, "subject_name")?,
        issuer_serial: None,
        subject_key_id: get_string(ruby, hash, "subject_key_id")?,
        crls: get_string_list(ruby, hash, "crls")?,
        digests: Vec::new(),
    };
    if let Some(serial) = get_hash(ruby, hash, "issuer_serial")? {
        out.issuer_serial = Some(X509IssuerSerial {
            issuer_name: get_string(ruby, serial, "issuer_name")?.unwrap_or_default(),
            serial_number: get_string(ruby, serial, "serial_number")?.unwrap_or_default(),
        });
    }
    for digest_hash in get_hash_list(ruby, hash, "digests")? {
        out.digests.push(X509Digest {
            algorithm: get_string(ruby, digest_hash, "algorithm")?,
            digest: get_string(ruby, digest_hash, "digest")?,
        });
    }
    Ok(out)
}

fn key_info_from_hash(ruby: &Ruby, hash: RHash) -> Result<KeyInfo, Error> {
    let mut out = KeyInfo {
        id: get_string(ruby, hash, "id")?,
        key_name: get_string(ruby, hash, "key_name")?,
        key_value: None,
        x509_data: None,
        encrypted_keys: Vec::new(),
        agreement_methods: Vec::new(),
        raw_elements: get_string_list(ruby, hash, "raw_elements")?,
    };
    if let Some(key_value) = get_hash(ruby, hash, "key_value")? {
        out.key_value = Some(key_value_from_hash(ruby, key_value)?);
    }
    if let Some(x509) = get_hash(ruby, hash, "x509_data")? {
        out.x509_data = Some(x509_data_from_hash(ruby, x509)?);
    }
    for key_hash in get_hash_list(ruby, hash, "encrypted_keys")? {
        out.encrypted_keys
            .push(encrypted_key_from_hash(ruby, key_hash)?);
    }
    for agreement_hash in get_hash_list(ruby, hash, "agreement_methods")? {
        out.agreement_methods
            .push(agreement_method_from_hash(ruby, agreement_hash)?);
    }
    Ok(out)
}

fn concat_kdf_from_hash(ruby: &Ruby, hash: RHash) -> Result<ConcatKdfParams, Error> {
    Ok(ConcatKdfParams {
        algorithm_id: get_string(ruby, hash, "algorithm_id")?,
        party_u_info: get_string(ruby, hash, "party_u_info")?,
        party_v_info: get_string(ruby, hash, "party_v_info")?,
        supp_pub_info: get_string(ruby, hash, "supp_pub_info")?,
        supp_priv_info: get_string(ruby, hash, "supp_priv_info")?,
        digest_method: get_string(ruby, hash, "digest_method")?,
    })
}

fn agreement_method_from_hash(ruby: &Ruby, hash: RHash) -> Result<AgreementMethod, Error> {
    let mut out = AgreementMethod {
        algorithm: get_string(ruby, hash, "algorithm")?.unwrap_or_default(),
        ka_nonce: get_bytes(ruby, hash, "ka_nonce")?,
        key_derivation_method: None,
        originator_key_info: None,
        recipient_key_info: None,
    };
    if let Some(derivation) = get_hash(ruby, hash, "key_derivation_method")? {
        out.key_derivation_method = Some(KeyDerivationMethod {
            algorithm: get_string(ruby, derivation, "algorithm")?.unwrap_or_default(),
            concat_kdf_params: match get_hash(ruby, derivation, "concat_kdf_params")? {
                Some(params) => Some(concat_kdf_from_hash(ruby, params)?),
                None => None,
            },
        });
    }
    if let Some(info) = get_hash(ruby, hash, "originator_key_info")? {
        out.originator_key_info = Some(key_info_from_hash(ruby, info)?);
    }
    if let Some(info) = get_hash(ruby, hash, "recipient_key_info")? {
        out.recipient_key_info = Some(key_info_from_hash(ruby, info)?);
    }
    Ok(out)
}

fn reference_list_from_hash(ruby: &Ruby, hash: RHash) -> Result<ReferenceList, Error> {
    Ok(ReferenceList {
        data_references: get_string_list(ruby, hash, "data_references")?,
        key_references: get_string_list(ruby, hash, "key_references")?,
    })
}

fn method_from_value(ruby: &Ruby, value: Value) -> Result<EncryptionMethod, Error> {
    if let Some(hash) = RHash::from_value(value) {
        let algorithm = get_string(ruby, hash, "algorithm")?.ok_or_else(|| {
            Error::new(
                ruby.exception_arg_error(),
                "encryption method requires an algorithm",
            )
        })?;
        let mut out = EncryptionMethod::new(algorithm);
        if let Some(size) = get_u32(ruby, hash, "key_size")? {
            out = out.with_key_size(size);
        }
        if let Some(digest) = get_string(ruby, hash, "digest_method")? {
            out = out.with_digest_method(digest);
        }
        if let Some(mgf) = get_string(ruby, hash, "mgf_algorithm")? {
            out = out.with_mgf_algorithm(mgf);
        }
        if let Some(params) = get_bytes(ruby, hash, "oaep_params")? {
            out = out.with_oaep_params(params);
        }
        return Ok(out);
    }
    Ok(EncryptionMethod::new(convert::value_to_string(value)?))
}

fn encrypted_type_from_hash(ruby: &Ruby, hash: RHash) -> Result<EncryptedType, Error> {
    let mut out = EncryptedType {
        id: get_string(ruby, hash, "id")?,
        type_uri: get_string(ruby, hash, "type_uri")?,
        mime_type: get_string(ruby, hash, "mime_type")?,
        encoding: get_string(ruby, hash, "encoding")?,
        encryption_method: None,
        key_info: None,
        cipher_value: get_bytes(ruby, hash, "cipher_value")?,
        cipher_reference: None,
    };
    if let Some(method_value) = convert::hash_get(ruby, hash, "encryption_method") {
        out.encryption_method = Some(method_from_value(ruby, method_value)?);
    }
    if let Some(info) = get_hash(ruby, hash, "key_info")? {
        out.key_info = Some(key_info_from_hash(ruby, info)?);
    }
    if let Some(reference) = get_hash(ruby, hash, "cipher_reference")? {
        out.cipher_reference = Some(CipherReference {
            uri: get_string(ruby, reference, "uri")?.unwrap_or_default(),
            transforms: get_string_list(ruby, reference, "transforms")?,
        });
    }
    Ok(out)
}

fn encrypted_data_from_hash(ruby: &Ruby, hash: RHash) -> Result<EncryptedData, Error> {
    Ok(EncryptedData {
        base: encrypted_type_from_hash(ruby, hash)?,
    })
}

fn encrypted_key_from_hash(ruby: &Ruby, hash: RHash) -> Result<EncryptedKey, Error> {
    let base = encrypted_type_from_hash(ruby, hash)?;
    let recipient = get_string(ruby, hash, "recipient")?;
    let reference_list = match get_hash(ruby, hash, "reference_list")? {
        Some(list) => Some(reference_list_from_hash(ruby, list)?),
        None => None,
    };
    let carried_key_name = get_string(ruby, hash, "carried_key_name")?;
    Ok(EncryptedKey {
        base,
        recipient,
        reference_list,
        carried_key_name,
    })
}

fn key_from_value(ruby: &Ruby, value: Value) -> Result<&'static crate::sig::KeyHandle, Error> {
    TryConvert::try_convert(value)
        .map_err(|_| Error::new(ruby.exception_type_error(), "expected a Moxml::Native::Key"))
}

fn doc_node_pair(
    ruby: &Ruby,
    document_value: Value,
    node_value: Value,
) -> Result<(crate::SharedDoc, moxml::document::NodeId), Error> {
    let doc_handle = fast_document(ruby, document_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Document",
        )
    })?;
    let node_handle = fast_node(ruby, node_value)?;
    let node_id = node_handle.arena_id(ruby)?;
    if !Arc::ptr_eq(&doc_handle.inner, &node_handle.doc) {
        return Err(convert::native_error(
            ruby,
            "node belongs to a different document",
        ));
    }
    Ok((Arc::clone(&doc_handle.inner), node_id))
}

// ---- module functions -----------------------------------------------------

fn encryption_parse(ruby: &Ruby, source: String) -> Result<RHash, Error> {
    let model = encryption::parse(&source).map_err(|error| encryption_err(ruby, error))?;
    encrypted_data_hash(ruby, &model)
}

fn encryption_parse_document(ruby: &Ruby, document_value: Value) -> Result<RHash, Error> {
    let handle = fast_document(ruby, document_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Document",
        )
    })?;
    let state = lock_doc(&handle.inner);
    let model =
        encryption::parse_document(&state.doc).map_err(|error| encryption_err(ruby, error))?;
    drop(state);
    encrypted_data_hash(ruby, &model)
}

fn encryption_parse_element(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (document_value, node_value): (Value, Value) = args.required;
    let (shared, node_id) = doc_node_pair(ruby, document_value, node_value)?;
    let state = lock_doc(&shared);
    let model = encryption::parse_element(&state.doc, node_id)
        .map_err(|error| encryption_err(ruby, error))?;
    drop(state);
    encrypted_data_hash(ruby, &model)
}

fn encryption_parse_encrypted_key(ruby: &Ruby, source: String) -> Result<RHash, Error> {
    let model =
        encryption::parse_encrypted_key(&source).map_err(|error| encryption_err(ruby, error))?;
    encrypted_key_hash(ruby, &model)
}

fn encryption_parse_encrypted_key_document(
    ruby: &Ruby,
    document_value: Value,
) -> Result<RHash, Error> {
    let handle = fast_document(ruby, document_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Document",
        )
    })?;
    let state = lock_doc(&handle.inner);
    let model = encryption::parse_encrypted_key_document(&state.doc)
        .map_err(|error| encryption_err(ruby, error))?;
    drop(state);
    encrypted_key_hash(ruby, &model)
}

fn encryption_parse_encrypted_key_element(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (document_value, node_value): (Value, Value) = args.required;
    let (shared, node_id) = doc_node_pair(ruby, document_value, node_value)?;
    let state = lock_doc(&shared);
    let model = encryption::parse_encrypted_key_element(&state.doc, node_id)
        .map_err(|error| encryption_err(ruby, error))?;
    drop(state);
    encrypted_key_hash(ruby, &model)
}

fn encryption_locate(ruby: &Ruby, args: &[Value]) -> Result<Option<crate::NodeHandle>, Error> {
    let args = scan_args::<(Value, String), (), (), (), (), ()>(args)?;
    let (document_value, local_name): (Value, String) = args.required;
    let handle = fast_document(ruby, document_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Document",
        )
    })?;
    let state = lock_doc(&handle.inner);
    let found = encryption::locate(&state.doc, &local_name);
    drop(state);
    Ok(found.map(|id| crate::arena_handle(&handle.inner, id)))
}

fn encryption_serialize_data(ruby: &Ruby, hash: RHash) -> Result<crate::DocumentHandle, Error> {
    let model = encrypted_data_from_hash(ruby, hash)?;
    let doc = encryption::serialize_data(&model).map_err(|error| encryption_err(ruby, error))?;
    Ok(crate::DocumentHandle::from_document(doc, None))
}

fn encryption_serialize_key(ruby: &Ruby, hash: RHash) -> Result<crate::DocumentHandle, Error> {
    let model = encrypted_key_from_hash(ruby, hash)?;
    let doc = encryption::serialize_key(&model).map_err(|error| encryption_err(ruby, error))?;
    Ok(crate::DocumentHandle::from_document(doc, None))
}

fn encryption_to_xml_data(ruby: &Ruby, hash: RHash) -> Result<String, Error> {
    let model = encrypted_data_from_hash(ruby, hash)?;
    encryption::to_xml_data(&model).map_err(|error| encryption_err(ruby, error))
}

fn encryption_to_xml_key(ruby: &Ruby, hash: RHash) -> Result<String, Error> {
    let model = encrypted_key_from_hash(ruby, hash)?;
    encryption::to_xml_key(&model).map_err(|error| encryption_err(ruby, error))
}

fn encryption_algorithm_uri(ruby: &Ruby, name: String) -> Result<String, Error> {
    encryption::algorithm_uri(&name).map_err(|error| encryption_err(ruby, error))
}

fn encryption_alias_uri(name: String) -> Option<String> {
    encryption::alias_uri(&name).map(str::to_string)
}

fn encryption_is_content_cipher_uri(uri: String) -> bool {
    encryption::is_content_cipher_uri(&uri)
}

fn encryption_is_blocked_algorithm_uri(_uri: String) -> bool {
    // moxml-rs#137 completed AES-GCM/CBC, AES KeyWrap, ECDH-ES and ML-KEM
    // (moxml 0.1.32+ / 0.7.0), removing the engine's blocked-algorithm
    // predicate. Retain the Ruby predicate for API compatibility: no XML
    // Encryption algorithm is blocked on dependency approval any more.
    false
}

fn encryption_wrap_key(ruby: &Ruby, args: &[Value]) -> Result<RString, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), (), ()>(args)?;
    let (content_key, method_value, key_value): (Value, Value, Value) = args.required;
    let content_key = bytes_of(content_key)?;
    let method = method_from_value(ruby, method_value)?;
    let key = key_from_value(ruby, key_value)?;
    let wrapped = encryption::wrap_key(&content_key, &method, key.key())
        .map_err(|error| encryption_err(ruby, error))?;
    Ok(ruby.str_from_slice(&wrapped))
}

fn encryption_unwrap_key(ruby: &Ruby, args: &[Value]) -> Result<RString, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), (), ()>(args)?;
    let (ciphertext, method_value, key_value): (Value, Value, Value) = args.required;
    let ciphertext = bytes_of(ciphertext)?;
    let method = method_from_value(ruby, method_value)?;
    let key = key_from_value(ruby, key_value)?;
    let plaintext = encryption::unwrap_key(&ciphertext, &method, key.key())
        .map_err(|error| encryption_err(ruby, error))?;
    Ok(ruby.str_from_slice(&plaintext))
}

fn encryption_encrypt_key(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), (), ()>(args)?;
    let (content_key, method_value, key_value): (Value, Value, Value) = args.required;
    let content_key = bytes_of(content_key)?;
    let method = method_from_value(ruby, method_value)?;
    let key = key_from_value(ruby, key_value)?;
    let model = encryption::encrypt_key(&content_key, &method, key.key())
        .map_err(|error| encryption_err(ruby, error))?;
    encrypted_key_hash(ruby, &model)
}

fn encryption_decrypt_key_model(ruby: &Ruby, args: &[Value]) -> Result<RString, Error> {
    let args = scan_args::<(RHash, Value), (), (), (), (), ()>(args)?;
    let (hash, key_value): (RHash, Value) = args.required;
    let model = encrypted_key_from_hash(ruby, hash)?;
    let key = key_from_value(ruby, key_value)?;
    let plaintext = encryption::decrypt_key_model(&model, key.key())
        .map_err(|error| encryption_err(ruby, error))?;
    Ok(ruby.str_from_slice(&plaintext))
}

fn encryption_decrypt_key_document(ruby: &Ruby, args: &[Value]) -> Result<RString, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (document_value, key_value): (Value, Value) = args.required;
    let handle = fast_document(ruby, document_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Document",
        )
    })?;
    let key = key_from_value(ruby, key_value)?;
    let state = lock_doc(&handle.inner);
    let plaintext = encryption::decrypt_key_document(&state.doc, key.key())
        .map_err(|error| encryption_err(ruby, error))?;
    drop(state);
    Ok(ruby.str_from_slice(&plaintext))
}

fn encryption_decrypt_key(ruby: &Ruby, args: &[Value]) -> Result<RString, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (source, key_value): (Value, Value) = args.required;
    let key = key_from_value(ruby, key_value)?;
    let plaintext = if let Some(hash) = RHash::from_value(source) {
        let model = encrypted_key_from_hash(ruby, hash)?;
        encryption::decrypt_key_model(&model, key.key())
            .map_err(|error| encryption_err(ruby, error))?
    } else if let Some(string) = RString::from_value(source) {
        let text = unsafe { String::from_utf8_lossy(string.as_slice()).into_owned() };
        encryption::decrypt_key(&text, key.key()).map_err(|error| encryption_err(ruby, error))?
    } else if let Ok(handle) = fast_document(ruby, source) {
        let state = lock_doc(&handle.inner);
        encryption::decrypt_key_document(&state.doc, key.key())
            .map_err(|error| encryption_err(ruby, error))?
    } else {
        return Err(Error::new(
            ruby.exception_type_error(),
            "expected an XML String, model Hash or Moxml::Native::Document",
        ));
    };
    Ok(ruby.str_from_slice(&plaintext))
}

fn encryption_constants(ruby: &Ruby) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    let entries: [(&str, &str); 28] = [
        ("XMLENC_NS", encryption::XMLENC_NS),
        ("XMLENC11_NS", encryption::XMLENC11_NS),
        ("DSIG_NS", encryption::DSIG_NS),
        ("DSIG11_NS", encryption::DSIG11_NS),
        ("ENC_ELEMENT_TYPE", encryption::ENC_ELEMENT_TYPE),
        ("ENC_CONTENT_TYPE", encryption::ENC_CONTENT_TYPE),
        ("AES128_GCM_URI", encryption::AES128_GCM_URI),
        ("AES192_GCM_URI", encryption::AES192_GCM_URI),
        ("AES256_GCM_URI", encryption::AES256_GCM_URI),
        ("AES128_CBC_URI", encryption::AES128_CBC_URI),
        ("AES192_CBC_URI", encryption::AES192_CBC_URI),
        ("AES256_CBC_URI", encryption::AES256_CBC_URI),
        ("RSA_OAEP_MGF1P_URI", encryption::RSA_OAEP_MGF1P_URI),
        ("RSA_OAEP_URI", encryption::RSA_OAEP_URI),
        ("RSA_PKCS1_URI", encryption::RSA_PKCS1_URI),
        ("ECDH_ES_URI", encryption::ECDH_ES_URI),
        ("CONCAT_KDF_URI", encryption::CONCAT_KDF_URI),
        ("KW_AES128_URI", encryption::KW_AES128_URI),
        ("KW_AES192_URI", encryption::KW_AES192_URI),
        ("KW_AES256_URI", encryption::KW_AES256_URI),
        ("ML_KEM_512_URI", encryption::ML_KEM_512_URI),
        ("ML_KEM_768_URI", encryption::ML_KEM_768_URI),
        ("ML_KEM_1024_URI", encryption::ML_KEM_1024_URI),
        ("MGF1_SHA1_URI", encryption::MGF1_SHA1_URI),
        ("MGF1_SHA256_URI", encryption::MGF1_SHA256_URI),
        ("SHA256_URI", encryption::SHA256_URI),
        ("SHA512_URI", encryption::SHA512_URI),
        (
            "DEFAULT_CONTENT_ALGORITHM",
            encryption::DEFAULT_CONTENT_ALGORITHM,
        ),
    ];
    for (name, uri) in entries {
        hash.aset(ruby.to_symbol(&name.to_ascii_lowercase()), uri)?;
    }
    Ok(hash)
}

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let module = native.define_module("Encryption")?;
    module.define_module_function("parse", function!(encryption_parse, 1))?;
    module.define_module_function("parse_document", function!(encryption_parse_document, 1))?;
    module.define_module_function("parse_element", function!(encryption_parse_element, -1))?;
    module.define_module_function(
        "parse_encrypted_key",
        function!(encryption_parse_encrypted_key, 1),
    )?;
    module.define_module_function(
        "parse_encrypted_key_document",
        function!(encryption_parse_encrypted_key_document, 1),
    )?;
    module.define_module_function(
        "parse_encrypted_key_element",
        function!(encryption_parse_encrypted_key_element, -1),
    )?;
    module.define_module_function("locate", function!(encryption_locate, -1))?;
    module.define_module_function("serialize_data", function!(encryption_serialize_data, 1))?;
    module.define_module_function("serialize_key", function!(encryption_serialize_key, 1))?;
    module.define_module_function("to_xml_data", function!(encryption_to_xml_data, 1))?;
    module.define_module_function("to_xml_key", function!(encryption_to_xml_key, 1))?;
    module.define_module_function("algorithm_uri", function!(encryption_algorithm_uri, 1))?;
    module.define_module_function("alias_uri", function!(encryption_alias_uri, 1))?;
    module.define_module_function(
        "is_content_cipher_uri?",
        function!(encryption_is_content_cipher_uri, 1),
    )?;
    module.define_module_function(
        "is_blocked_algorithm_uri?",
        function!(encryption_is_blocked_algorithm_uri, 1),
    )?;
    module.define_module_function("wrap_key", function!(encryption_wrap_key, -1))?;
    module.define_module_function("unwrap_key", function!(encryption_unwrap_key, -1))?;
    module.define_module_function("encrypt_key", function!(encryption_encrypt_key, -1))?;
    module.define_module_function("decrypt_key", function!(encryption_decrypt_key, -1))?;
    module.define_module_function(
        "decrypt_key_model",
        function!(encryption_decrypt_key_model, -1),
    )?;
    module.define_module_function(
        "decrypt_key_document",
        function!(encryption_decrypt_key_document, -1),
    )?;
    module.define_module_function("constants", function!(encryption_constants, 0))?;

    let _ = ruby;
    Ok(())
}
