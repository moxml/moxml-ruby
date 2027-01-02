//! OASIS XML Catalogs 1.1, XInclude 1.0 and namespace fixup faces.

use std::sync::Arc;

use magnus::scan_args::scan_args;
use magnus::value::Opaque;
use magnus::{
    function, method, prelude::*, Error, RArray, RHash, RString, Ruby, TryConvert, Value,
};
use moxml::catalog::resolver::{cache_len, clear_cache};
use moxml::catalog::{
    CatalogDocument, Composition, Entry, EntryKind, Prefer, PreparedXsd, Preprocessor, Resolver,
    URIUtils,
};
use moxml::document::{NodeId, ParserPolicy};
use moxml::namespace_fixup;
use moxml::xinclude::{self, XIncludeError, XIncludeOptions};

use crate::convert::{self, Opts};
use crate::{fast_document, fast_node, lock_doc, SendBox, SharedDoc};

// ---- error helpers -------------------------------------------------------

pub(crate) fn catalog_error(ruby: &Ruby, error: moxml::catalog::CatalogError) -> Error {
    let reason = error.reason().as_str();
    let message = match error.uri() {
        Some(uri) => format!("{reason}: {} ({uri})", error.message()),
        None => format!("{reason}: {}", error.message()),
    };
    convert::class_error(ruby, "Moxml::Native::CatalogError", message)
}

pub(crate) fn xinclude_error(ruby: &Ruby, error: XIncludeError) -> Error {
    let reason = error.reason().as_str();
    let message = match error.href() {
        Some(href) => format!("{reason}: {} ({href})", error.message()),
        None => format!("{reason}: {}", error.message()),
    };
    convert::class_error(ruby, "Moxml::Native::XIncludeError", message)
}

// ---- Resolver ------------------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::Resolver", free_immediately)]
pub(crate) struct ResolverHandle {
    pub(crate) inner: SendBox<Resolver>,
}

fn catalogs_of(ruby: &Ruby, value: Value) -> Result<Vec<String>, Error> {
    if let Some(array) = RArray::from_value(value) {
        let mut out = Vec::with_capacity(array.len());
        for item in array {
            out.push(convert::value_to_string(item)?);
        }
        return Ok(out);
    }
    let _ = ruby;
    Ok(vec![convert::value_to_string(value)?])
}

fn prefer_of(ruby: &Ruby, value: Value) -> Result<Prefer, Error> {
    let name = convert::value_to_string(value)?;
    Prefer::parse(&name).ok_or_else(|| {
        Error::new(
            ruby.exception_arg_error(),
            format!("prefer must be :public or :system (got {name:?})"),
        )
    })
}

fn resolver_from_builder(
    mut resolver: Resolver,
    ruby: &Ruby,
    opts: &Opts,
) -> Result<Resolver, Error> {
    if let Some(value) = opts.get("prefer") {
        resolver = resolver.with_prefer(prefer_of(ruby, value)?);
    }
    if let Some(value) = opts.opt_bool("no_network")? {
        resolver = resolver.with_no_network(value);
    }
    if let Some(value) = opts.opt_bool("allow_local_files")? {
        resolver = resolver.with_allow_local_files(value);
    }
    if let Some(value) = opts.opt_bool("cache")? {
        resolver = resolver.with_cache(value);
    }
    if let Some(value) = opts.get("policy") {
        let disabled = if let Some(symbol) = magnus::Symbol::from_value(value) {
            !matches!(symbol.name()?.as_ref(), "none" | "nil")
        } else if let Some(string) = RString::from_value(value) {
            let text = unsafe { string.as_slice() };
            !matches!(text, b"none" | b"nil" | b"")
        } else {
            !convert::is_false(value)
        };
        if disabled {
            let policy = ParserPolicy::default();
            resolver = resolver.with_policy(Some(&policy));
        }
    }
    Ok(resolver)
}

fn resolver_new(ruby: &Ruby, args: &[Value]) -> Result<ResolverHandle, Error> {
    let args = scan_args::<(), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (positional,): (Option<Value>,) = args.optional;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let catalogs = match opts.get("catalogs") {
        Some(value) => Some(catalogs_of(ruby, value)?),
        None => match positional {
            Some(value) => Some(catalogs_of(ruby, value)?),
            None => None,
        },
    };
    let base = match catalogs {
        Some(list) => Resolver::with_catalogs(list),
        None => Resolver::new(),
    };
    let resolver = resolver_from_builder(base, ruby, &opts)?;
    if let Some(value) = opts.get("documents") {
        let array = RArray::from_value(value).ok_or_else(|| {
            Error::new(
                ruby.exception_type_error(),
                "documents must be an Array of Moxml::Native::CatalogDocument",
            )
        })?;
        let mut resolver = resolver;
        for item in array {
            let handle: &CatalogDocumentHandle = TryConvert::try_convert(item).map_err(|_| {
                Error::new(
                    ruby.exception_type_error(),
                    "documents must be an Array of Moxml::Native::CatalogDocument",
                )
            })?;
            resolver = resolver.with_document(handle.inner.0.clone());
        }
        return Ok(ResolverHandle {
            inner: SendBox(resolver),
        });
    }
    Ok(ResolverHandle {
        inner: SendBox(resolver),
    })
}

fn resolver_from_env(ruby: &Ruby, args: &[Value]) -> Result<ResolverHandle, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let resolver = resolver_from_builder(Resolver::new(), ruby, &opts)?;
    Ok(ResolverHandle {
        inner: SendBox(resolver),
    })
}

fn resolver_with_catalogs(ruby: &Ruby, args: &[Value]) -> Result<ResolverHandle, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (catalogs_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let resolver = resolver_from_builder(
        Resolver::with_catalogs(catalogs_of(ruby, catalogs_value)?),
        ruby,
        &opts,
    )?;
    Ok(ResolverHandle {
        inner: SendBox(resolver),
    })
}

pub(crate) fn resolver_from_value(ruby: &Ruby, value: Value) -> Result<Option<Resolver>, Error> {
    if value.is_nil() {
        return Ok(None);
    }
    let handle = resolver_self(ruby, value)?;
    Ok(Some(handle.inner.0.clone()))
}

fn resolver_self(ruby: &Ruby, value: Value) -> Result<&'static ResolverHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Resolver",
        )
    })
}

fn resolver_build(ruby: &Ruby, rb_self_value: Value, opts: &Opts) -> Result<ResolverHandle, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    let resolver = resolver_from_builder(handle.inner.0.clone(), ruby, opts)?;
    Ok(ResolverHandle {
        inner: SendBox(resolver),
    })
}

fn resolver_with_prefer(
    ruby: &Ruby,
    rb_self_value: Value,
    prefer: Value,
) -> Result<ResolverHandle, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    let resolver = handle.inner.0.clone().with_prefer(prefer_of(ruby, prefer)?);
    Ok(ResolverHandle {
        inner: SendBox(resolver),
    })
}

fn resolver_with_no_network(
    ruby: &Ruby,
    rb_self_value: Value,
    value: bool,
) -> Result<ResolverHandle, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    Ok(ResolverHandle {
        inner: SendBox(handle.inner.0.clone().with_no_network(value)),
    })
}

fn resolver_with_allow_local_files(
    ruby: &Ruby,
    rb_self_value: Value,
    value: bool,
) -> Result<ResolverHandle, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    Ok(ResolverHandle {
        inner: SendBox(handle.inner.0.clone().with_allow_local_files(value)),
    })
}

fn resolver_with_cache(
    ruby: &Ruby,
    rb_self_value: Value,
    value: bool,
) -> Result<ResolverHandle, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    Ok(ResolverHandle {
        inner: SendBox(handle.inner.0.clone().with_cache(value)),
    })
}

fn resolver_with_resource_loader(
    ruby: &Ruby,
    rb_self_value: Value,
    callable: Value,
) -> Result<ResolverHandle, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    if callable.is_nil() {
        return Ok(ResolverHandle {
            inner: SendBox(handle.inner.0.clone()),
        });
    }
    let opaque = Opaque::from(callable);
    let resolver = handle
        .inner
        .0
        .clone()
        .with_resource_loader(move |uri: &str| {
            use moxml::catalog::{CatalogError, CatalogErrorReason};
            let ruby = Ruby::get().map_err(|_| {
                CatalogError::new(
                    CatalogErrorReason::ResourceError,
                    "resource loader called off the Ruby thread",
                )
                .with_uri(uri)
            })?;
            let target = ruby.get_inner(opaque);
            let uri_value = ruby.str_new(uri).as_value();
            match target.funcall::<_, _, Value>("call", (uri_value,)) {
                Ok(result) => {
                    if result.is_nil() {
                        return Err(CatalogError::new(
                            CatalogErrorReason::ResourceError,
                            "resource loader returned nil",
                        )
                        .with_uri(uri));
                    }
                    if let Some(string) = RString::from_value(result) {
                        return Ok(unsafe { string.as_slice().to_vec() });
                    }
                    match String::try_convert(result) {
                        Ok(text) => Ok(text.into_bytes()),
                        Err(error) => Err(CatalogError::new(
                            CatalogErrorReason::ResourceError,
                            format!("resource loader returned a non-string value: {error}"),
                        )
                        .with_uri(uri)),
                    }
                }
                Err(error) => Err(CatalogError::new(
                    CatalogErrorReason::ResourceError,
                    format!("resource loader raised: {error}"),
                )
                .with_uri(uri)),
            }
        });
    Ok(ResolverHandle {
        inner: SendBox(resolver),
    })
}

fn resolver_has_resource_loader(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    let _ = ruby;
    Ok(handle.inner.0.has_resource_loader())
}

fn resolver_with_document(
    ruby: &Ruby,
    rb_self_value: Value,
    document_value: Value,
) -> Result<ResolverHandle, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    let document: &CatalogDocumentHandle =
        TryConvert::try_convert(document_value).map_err(|_| {
            Error::new(
                ruby.exception_type_error(),
                "expected a Moxml::Native::CatalogDocument",
            )
        })?;
    Ok(ResolverHandle {
        inner: SendBox(
            handle
                .inner
                .0
                .clone()
                .with_document(document.inner.0.clone()),
        ),
    })
}

fn resolver_with_policy(
    ruby: &Ruby,
    rb_self_value: Value,
    policy: Value,
) -> Result<ResolverHandle, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    let disabled = if policy.is_nil() {
        false
    } else if let Some(symbol) = magnus::Symbol::from_value(policy) {
        !matches!(symbol.name()?.as_ref(), "none" | "nil")
    } else if let Some(string) = RString::from_value(policy) {
        let text = unsafe { string.as_slice() };
        !matches!(text, b"none" | b"nil" | b"")
    } else {
        !convert::is_false(policy)
    };
    let resolver = if disabled {
        let policy = ParserPolicy::default();
        handle.inner.0.clone().with_policy(Some(&policy))
    } else {
        handle.inner.0.clone()
    };
    Ok(ResolverHandle {
        inner: SendBox(resolver),
    })
}

fn resolver_with(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<ResolverHandle, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    resolver_build(ruby, rb_self_value, &opts)
}

fn resolver_string_list(ruby: &Ruby, rb_self_value: Value, method: &str) -> Result<RArray, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    let values = if method == "locations" {
        handle.inner.0.catalog_locations()
    } else {
        handle.inner.0.catalog_paths()
    };
    let array = ruby.ary_new_capa(values.len());
    for value in values {
        array.push(value)?;
    }
    Ok(array)
}

fn resolver_catalog_locations(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    resolver_string_list(ruby, rb_self_value, "locations")
}

fn resolver_catalog_paths(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    resolver_string_list(ruby, rb_self_value, "paths")
}

fn resolver_prefer(ruby: &Ruby, rb_self_value: Value) -> Result<magnus::Symbol, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    Ok(ruby.to_symbol(handle.inner.0.prefer().as_str()))
}

fn resolver_resolve_external(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<Option<String>, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (public_id, system_id): (Value, Value) = args.required;
    let public_id = convert::opt_string_value(public_id)?;
    let system_id = convert::opt_string_value(system_id)?;
    let handle = resolver_self(ruby, rb_self_value)?;
    Ok(handle
        .inner
        .0
        .resolve_external(public_id.as_deref(), system_id.as_deref()))
}

fn resolver_resolve_system(
    ruby: &Ruby,
    rb_self_value: Value,
    system_id: String,
) -> Result<Option<String>, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    Ok(handle.inner.0.resolve_system(&system_id))
}

fn resolver_resolve_public(
    ruby: &Ruby,
    rb_self_value: Value,
    public_id: String,
) -> Result<Option<String>, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    Ok(handle.inner.0.resolve_public(&public_id))
}

fn resolver_resolve_uri(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<Option<String>, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (uri,): (String,) = args.required;
    let (base_uri,): (Option<Value>,) = args.optional;
    let base_uri = match base_uri {
        Some(value) => convert::opt_string_value(value)?,
        None => None,
    };
    let handle = resolver_self(ruby, rb_self_value)?;
    Ok(handle.inner.0.resolve_uri(&uri, base_uri.as_deref()))
}

fn resolver_resolve(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<Option<String>, Error> {
    let args = scan_args::<(), (), (), (), RHash, ()>(args)?;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let uri = opts.opt_string("uri")?;
    let public_id = opts.opt_string("public_id")?;
    let system_id = opts.opt_string("system_id")?;
    let base_uri = opts.opt_string("base_uri")?;
    let handle = resolver_self(ruby, rb_self_value)?;
    Ok(handle.inner.0.resolve(
        uri.as_deref(),
        public_id.as_deref(),
        system_id.as_deref(),
        base_uri.as_deref(),
    ))
}

fn resolver_read(ruby: &Ruby, rb_self_value: Value, location: String) -> Result<String, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    handle
        .inner
        .0
        .read(&location)
        .map_err(|error| catalog_error(ruby, error))
}

fn resolver_read_bytes(
    ruby: &Ruby,
    rb_self_value: Value,
    location: String,
) -> Result<RString, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    let bytes = handle
        .inner
        .0
        .read_bytes(&location)
        .map_err(|error| catalog_error(ruby, error))?;
    Ok(ruby.str_from_slice(&bytes))
}

fn resolver_read_local(
    ruby: &Ruby,
    rb_self_value: Value,
    location: String,
) -> Result<String, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    handle
        .inner
        .0
        .read_local(&location)
        .map_err(|error| catalog_error(ruby, error))
}

fn resolver_read_local_bytes(
    ruby: &Ruby,
    rb_self_value: Value,
    location: String,
) -> Result<RString, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    let bytes = handle
        .inner
        .0
        .read_local_bytes(&location)
        .map_err(|error| catalog_error(ruby, error))?;
    Ok(ruby.str_from_slice(&bytes))
}

fn resolver_read_remote(
    ruby: &Ruby,
    rb_self_value: Value,
    location: String,
) -> Result<String, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    handle
        .inner
        .0
        .read_remote(&location)
        .map_err(|error| catalog_error(ruby, error))
}

fn resolver_read_remote_bytes(
    ruby: &Ruby,
    rb_self_value: Value,
    location: String,
) -> Result<RString, Error> {
    let handle = resolver_self(ruby, rb_self_value)?;
    let bytes = handle
        .inner
        .0
        .read_remote_bytes(&location)
        .map_err(|error| catalog_error(ruby, error))?;
    Ok(ruby.str_from_slice(&bytes))
}

fn resolver_disabled(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    Ok(resolver_self(ruby, rb_self_value)?.inner.0.disabled())
}

fn resolver_no_network(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    Ok(resolver_self(ruby, rb_self_value)?.inner.0.no_network())
}

fn resolver_allow_local_files(ruby: &Ruby, rb_self_value: Value) -> Result<bool, Error> {
    Ok(resolver_self(ruby, rb_self_value)?
        .inner
        .0
        .allow_local_files())
}

fn catalog_clear_cache() {
    clear_cache();
}

fn catalog_cache_len() -> usize {
    cache_len()
}

// ---- CatalogDocument / CatalogEntry --------------------------------------

#[magnus::wrap(class = "Moxml::Native::CatalogDocument", free_immediately)]
pub(crate) struct CatalogDocumentHandle {
    inner: SendBox<CatalogDocument>,
}

#[magnus::wrap(class = "Moxml::Native::CatalogEntry", free_immediately)]
pub(crate) struct CatalogEntryHandle {
    inner: Entry,
}

fn entry_kind_name(kind: EntryKind) -> &'static str {
    match kind {
        EntryKind::System => "system",
        EntryKind::RewriteSystem => "rewrite_system",
        EntryKind::SystemSuffix => "system_suffix",
        EntryKind::Public => "public",
        EntryKind::RewriteUri => "rewrite_uri",
        EntryKind::Uri => "uri",
        EntryKind::UriSuffix => "uri_suffix",
        EntryKind::DelegateSystem => "delegate_system",
        EntryKind::DelegatePublic => "delegate_public",
        EntryKind::DelegateUri => "delegate_uri",
        EntryKind::NextCatalog => "next_catalog",
    }
}

fn entry_kind_of(ruby: &Ruby, value: Value) -> Result<EntryKind, Error> {
    let name = convert::value_to_string(value)?;
    let normalized: String = name
        .chars()
        .filter(|ch| *ch != '_' && *ch != '-')
        .map(|ch| ch.to_ascii_lowercase())
        .collect();
    Ok(match normalized.as_str() {
        "system" => EntryKind::System,
        "rewritesystem" => EntryKind::RewriteSystem,
        "systemsuffix" => EntryKind::SystemSuffix,
        "public" => EntryKind::Public,
        "rewriteuri" => EntryKind::RewriteUri,
        "uri" => EntryKind::Uri,
        "urisuffix" => EntryKind::UriSuffix,
        "delegatesystem" => EntryKind::DelegateSystem,
        "delegatepublic" => EntryKind::DelegatePublic,
        "delegateuri" => EntryKind::DelegateUri,
        "nextcatalog" => EntryKind::NextCatalog,
        other => {
            return Err(Error::new(
                ruby.exception_arg_error(),
                format!("unknown catalog entry kind {other:?}"),
            ))
        }
    })
}

fn catalog_document_parse(ruby: &Ruby, args: &[Value]) -> Result<CatalogDocumentHandle, Error> {
    let args = scan_args::<(String,), (), (), (), RHash, ()>(args)?;
    let (source,): (String,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let uri = opts.opt_string("uri")?;
    let document = CatalogDocument::parse(&source, uri.as_deref())
        .map_err(|error| catalog_error(ruby, error))?;
    Ok(CatalogDocumentHandle {
        inner: SendBox(document),
    })
}

fn catalog_document_self(
    ruby: &Ruby,
    value: Value,
) -> Result<&'static CatalogDocumentHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::CatalogDocument",
        )
    })
}

fn catalog_document_uri(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    Ok(catalog_document_self(ruby, rb_self_value)?
        .inner
        .0
        .uri()
        .map(str::to_string))
}

fn catalog_entry_array(ruby: &Ruby, entries: &[Entry]) -> Result<RArray, Error> {
    let array = ruby.ary_new_capa(entries.len());
    for entry in entries {
        array.push(ruby.obj_wrap(CatalogEntryHandle {
            inner: entry.clone(),
        }))?;
    }
    Ok(array)
}

fn catalog_document_entries(ruby: &Ruby, rb_self_value: Value) -> Result<RArray, Error> {
    let document = catalog_document_self(ruby, rb_self_value)?;
    catalog_entry_array(ruby, document.inner.0.entries())
}

fn catalog_document_entries_of(
    ruby: &Ruby,
    rb_self_value: Value,
    kind: Value,
) -> Result<RArray, Error> {
    let document = catalog_document_self(ruby, rb_self_value)?;
    let kind = entry_kind_of(ruby, kind)?;
    let entries: Vec<Entry> = document
        .inner
        .0
        .entries_of(kind)
        .into_iter()
        .cloned()
        .collect();
    catalog_entry_array(ruby, &entries)
}

fn catalog_entry_self(ruby: &Ruby, value: Value) -> Result<&'static CatalogEntryHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::CatalogEntry",
        )
    })
}

fn catalog_entry_kind(ruby: &Ruby, rb_self_value: Value) -> Result<magnus::Symbol, Error> {
    let entry = catalog_entry_self(ruby, rb_self_value)?;
    Ok(ruby.to_symbol(entry_kind_name(entry.inner.kind())))
}

fn catalog_entry_match_value(ruby: &Ruby, rb_self_value: Value) -> Result<Option<String>, Error> {
    let entry = catalog_entry_self(ruby, rb_self_value)?;
    Ok(entry.inner.match_value().map(str::to_string))
}

fn catalog_entry_value(ruby: &Ruby, rb_self_value: Value) -> Result<String, Error> {
    let entry = catalog_entry_self(ruby, rb_self_value)?;
    Ok(entry.inner.value().to_string())
}

fn catalog_entry_prefer(ruby: &Ruby, rb_self_value: Value) -> Result<Value, Error> {
    let entry = catalog_entry_self(ruby, rb_self_value)?;
    match entry.inner.prefer() {
        Some(prefer) => Ok(ruby.to_symbol(prefer.as_str()).as_value()),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn catalog_entry_order(ruby: &Ruby, rb_self_value: Value) -> Result<usize, Error> {
    let entry = catalog_entry_self(ruby, rb_self_value)?;
    Ok(entry.inner.order())
}

fn catalog_entry_to_h(ruby: &Ruby, rb_self_value: Value) -> Result<RHash, Error> {
    let entry = catalog_entry_self(ruby, rb_self_value)?;
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("kind"), entry_kind_name(entry.inner.kind()))?;
    hash.aset(ruby.to_symbol("match_value"), entry.inner.match_value())?;
    hash.aset(ruby.to_symbol("value"), entry.inner.value())?;
    match entry.inner.prefer() {
        Some(prefer) => hash.aset(ruby.to_symbol("prefer"), ruby.to_symbol(prefer.as_str()))?,
        None => hash.aset(ruby.to_symbol("prefer"), ruby.qnil())?,
    }
    hash.aset(ruby.to_symbol("order"), entry.inner.order())?;
    Ok(hash)
}

// ---- Catalog::Preprocessor ------------------------------------------------

#[magnus::wrap(class = "Moxml::Native::Catalog::Preprocessor", free_immediately)]
pub(crate) struct PreprocessorHandle {
    inner: SendBox<parking_lot::Mutex<Preprocessor>>,
}

fn preprocessor_self<'a>(ruby: &Ruby, value: Value) -> Result<&'a PreprocessorHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Catalog::Preprocessor",
        )
    })
}

fn preprocessor_new(ruby: &Ruby, resolver_value: Value) -> Result<PreprocessorHandle, Error> {
    let resolver = resolver_from_value(ruby, resolver_value)?.ok_or_else(|| {
        Error::new(
            ruby.exception_arg_error(),
            "expected a Moxml::Native::Resolver",
        )
    })?;
    Ok(PreprocessorHandle {
        inner: SendBox(parking_lot::Mutex::new(Preprocessor::new(resolver))),
    })
}

fn preprocessor_process(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (xml,): (String,) = args.required;
    let (positional_base,): (Option<Value>,) = args.optional;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let base_uri = match opts.opt_string("base_uri")? {
        Some(base) => Some(base),
        None => match positional_base {
            Some(value) => convert::opt_string_value(value)?,
            None => None,
        },
    };
    let handle = preprocessor_self(ruby, rb_self_value)?;
    let mut guard = handle.inner.0.lock();
    guard
        .process(&xml, base_uri.as_deref())
        .map_err(|error| catalog_error(ruby, error))
}

// ---- Catalog::Composition / PreparedXsd -----------------------------------

#[magnus::wrap(class = "Moxml::Native::Catalog::Composition", free_immediately)]
pub(crate) struct CompositionHandle {
    inner: SendBox<Composition>,
}

#[magnus::wrap(class = "Moxml::Native::PreparedXsd", free_immediately)]
pub(crate) struct PreparedXsdHandle {
    inner: SendBox<PreparedXsd>,
}

fn composition_new(ruby: &Ruby, resolver_value: Value) -> Result<CompositionHandle, Error> {
    let resolver = resolver_from_value(ruby, resolver_value)?.ok_or_else(|| {
        Error::new(
            ruby.exception_arg_error(),
            "expected a Moxml::Native::Resolver",
        )
    })?;
    Ok(CompositionHandle {
        inner: SendBox(Composition::new(resolver)),
    })
}

fn composition_prepare_xsd(
    ruby: &Ruby,
    rb_self_value: Value,
    inputs_value: Value,
) -> Result<PreparedXsdHandle, Error> {
    let handle: &CompositionHandle = TryConvert::try_convert(rb_self_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Catalog::Composition",
        )
    })?;
    let inputs = convert::array_to_strings(inputs_value)?;
    let prepared = handle
        .inner
        .0
        .prepare_xsd(&inputs)
        .map_err(|error| catalog_error(ruby, error))?;
    Ok(PreparedXsdHandle {
        inner: SendBox(prepared),
    })
}

fn composition_prepare_xslt(
    ruby: &Ruby,
    rb_self_value: Value,
    args: &[Value],
) -> Result<String, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), RHash, ()>(args)?;
    let (source,): (String,) = args.required;
    let (base_uri_value,): (Option<Value>,) = args.optional;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let base_uri = match opts.opt_string("base_uri")? {
        Some(base) => Some(base),
        None => match base_uri_value {
            Some(value) => convert::opt_string_value(value)?,
            None => None,
        },
    };
    let handle: &CompositionHandle = TryConvert::try_convert(rb_self_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Catalog::Composition",
        )
    })?;
    handle
        .inner
        .0
        .prepare_xslt(&source, base_uri.as_deref())
        .map_err(|error| convert::moxml_error(ruby, error))
}

fn prepared_xsd_self<'a>(ruby: &Ruby, value: Value) -> Result<&'a PreparedXsdHandle, Error> {
    TryConvert::try_convert(value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::PreparedXsd",
        )
    })
}

fn prepared_xsd_root_paths(ruby: &Ruby, rb_self_value: Value) -> Result<Vec<String>, Error> {
    let handle = prepared_xsd_self(ruby, rb_self_value)?;
    Ok(handle
        .inner
        .0
        .root_paths()
        .iter()
        .map(|path| path.display().to_string())
        .collect())
}

fn prepared_xsd_root_sources(ruby: &Ruby, rb_self_value: Value) -> Result<Vec<String>, Error> {
    let handle = prepared_xsd_self(ruby, rb_self_value)?;
    Ok(handle.inner.0.root_sources().to_vec())
}

fn prepared_xsd_root_locations(ruby: &Ruby, rb_self_value: Value) -> Result<Vec<String>, Error> {
    let handle = prepared_xsd_self(ruby, rb_self_value)?;
    Ok(handle.inner.0.root_locations().to_vec())
}

// ---- URIUtils module functions -------------------------------------------

fn uri_has_scheme(value: String) -> bool {
    URIUtils::has_scheme(&value)
}

fn uri_drive_path(value: String) -> bool {
    URIUtils::drive_path(&value)
}

fn uri_file_uri(value: String) -> bool {
    URIUtils::file_uri(&value)
}

fn uri_network_uri(value: String) -> bool {
    URIUtils::network_uri(&value)
}

fn uri_absolute_reference(value: String) -> bool {
    URIUtils::absolute_reference(&value)
}

fn uri_normalize_uri(value: String) -> String {
    URIUtils::normalize_uri(&value)
}

fn uri_normalize_public_id(value: String) -> String {
    URIUtils::normalize_public_id(&value)
}

fn uri_publicid_urn(value: String) -> bool {
    URIUtils::publicid_urn(&value)
}

fn uri_unwrap_publicid_urn(value: String) -> String {
    URIUtils::unwrap_publicid_urn(&value)
}

fn uri_resolve(args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (reference,): (String,) = args.required;
    let (base,): (Option<Value>,) = args.optional;
    let base = match base {
        Some(value) => convert::opt_string_value(value)?,
        None => None,
    };
    Ok(URIUtils::resolve(&reference, base.as_deref()))
}

fn uri_path_to_file_uri(value: String) -> String {
    URIUtils::path_to_file_uri(&value)
}

fn uri_escape_path(value: String) -> String {
    URIUtils::escape_path(&value)
}

fn uri_file_uri_to_path(value: String) -> Option<String> {
    URIUtils::file_uri_to_path(&value)
}

fn uri_to_path(value: String) -> Option<String> {
    URIUtils::to_path(&value)
}

fn uri_canonical_location(value: String) -> String {
    URIUtils::canonical_location(&value)
}

fn uri_strip_fragment(value: String) -> String {
    URIUtils::strip_fragment(&value).to_string()
}

fn uri_normalize_location(value: Option<String>) -> Option<String> {
    URIUtils::normalize_location(value.as_deref())
}

fn uri_escape_attr(value: String) -> String {
    URIUtils::escape_attr(&value)
}

fn uri_relative_reference(args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(String,), (Option<Value>,), (), (), (), ()>(args)?;
    let (target,): (String,) = args.required;
    let (base,): (Option<Value>,) = args.optional;
    let base = match base {
        Some(value) => convert::opt_string_value(value)?,
        None => None,
    };
    Ok(URIUtils::relative_reference(&target, base.as_deref()))
}

fn uri_same_location(args: &[Value]) -> Result<bool, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (target, base): (Value, Value) = args.required;
    let target = convert::opt_string_value(target)?;
    let base = convert::opt_string_value(base)?;
    Ok(URIUtils::same_location(target.as_deref(), base.as_deref()))
}

fn uri_base_uri_for(ruby: &Ruby, args: &[Value]) -> Result<Option<String>, Error> {
    let args = scan_args::<(Value, Value), (), (), (), RHash, ()>(args)?;
    let (document_value, node_value): (Value, Value) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let document_base = opts.opt_string("document_base")?;
    let doc_handle = fast_document(ruby, document_value)?;
    let node_handle = fast_node(ruby, node_value)?;
    let node_id = node_handle.arena_id(ruby)?;
    if !Arc::ptr_eq(&doc_handle.inner, &node_handle.doc) {
        return Err(convert::native_error(
            ruby,
            "node belongs to a different document",
        ));
    }
    let state = lock_doc(&doc_handle.inner);
    Ok(URIUtils::base_uri_for(
        &state.doc,
        node_id,
        document_base.as_deref(),
    ))
}

// ---- XInclude ------------------------------------------------------------

fn xinclude_process(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(Value,), (), (), (), RHash, ()>(args)?;
    let (document_value,): (Value,) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let doc_handle = fast_document(ruby, document_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Document",
        )
    })?;
    let mut options = XIncludeOptions::new();
    if let Some(value) = opts.get("resolver") {
        let resolver: &ResolverHandle = TryConvert::try_convert(value).map_err(|_| {
            Error::new(
                ruby.exception_type_error(),
                "resolver must be a Moxml::Native::Resolver",
            )
        })?;
        options = options.with_resolver(resolver.inner.0.clone());
    }
    if let Some(base_uri) = opts.opt_string("base_uri")? {
        options = options.with_base_uri(base_uri);
    }
    if let Some(no_network) = opts.opt_bool("no_network")? {
        options = options.no_network(no_network);
    }
    let mut state = lock_doc(&doc_handle.inner);
    xinclude::process_with_options(&mut state.doc, &options)
        .map_err(|error| xinclude_error(ruby, error))?;
    if state.empty {
        let root = state.doc.root();
        if state
            .doc
            .node_name(root)
            .map(|name| name != "_moxml_empty_")
            .unwrap_or(false)
        {
            state.empty = false;
        }
    }
    drop(state);
    Ok(document_value)
}

// ---- NamespaceFixup ------------------------------------------------------

fn doc_node_pair(
    ruby: &Ruby,
    document_value: Value,
    node_value: Value,
) -> Result<(SharedDoc, NodeId), Error> {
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

fn bindings_hash(ruby: &Ruby, bindings: &[(String, String)]) -> Result<RHash, Error> {
    let hash = ruby.hash_new_capa(bindings.len());
    for (prefix, uri) in bindings {
        hash.aset(prefix.as_str(), uri.as_str())?;
    }
    Ok(hash)
}

fn nsfixup_in_scope_bindings(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (document_value, node_value): (Value, Value) = args.required;
    let (shared, node_id) = doc_node_pair(ruby, document_value, node_value)?;
    let state = lock_doc(&shared);
    let bindings = namespace_fixup::in_scope_bindings(&state.doc, node_id)
        .map_err(|error| crate::moxml_error(ruby, error))?;
    drop(state);
    bindings_hash(ruby, &bindings)
}

fn nsfixup_needed_bindings(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (document_value, node_value): (Value, Value) = args.required;
    let (shared, node_id) = doc_node_pair(ruby, document_value, node_value)?;
    let state = lock_doc(&shared);
    let in_scope = namespace_fixup::in_scope_bindings(&state.doc, node_id)
        .map_err(|error| crate::moxml_error(ruby, error))?;
    let bindings = namespace_fixup::needed_bindings(&state.doc, node_id, &in_scope)
        .map_err(|error| crate::moxml_error(ruby, error))?;
    drop(state);
    bindings_hash(ruby, &bindings)
}

fn nsfixup_declared_prefixes(ruby: &Ruby, args: &[Value]) -> Result<RArray, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (document_value, node_value): (Value, Value) = args.required;
    let (shared, node_id) = doc_node_pair(ruby, document_value, node_value)?;
    let state = lock_doc(&shared);
    let prefixes = namespace_fixup::declared_prefixes(&state.doc, node_id);
    drop(state);
    let array = ruby.ary_new_capa(prefixes.len());
    for prefix in prefixes {
        array.push(prefix)?;
    }
    Ok(array)
}

fn nsfixup_default_binding(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (document_value, node_value): (Value, Value) = args.required;
    let (shared, node_id) = doc_node_pair(ruby, document_value, node_value)?;
    let state = lock_doc(&shared);
    Ok(namespace_fixup::default_binding(&state.doc, node_id))
}

fn nsfixup_markup(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value, Value), (), (), (), RHash, ()>(args)?;
    let (document_value, node_value): (Value, Value) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let all = opts.bool("all", false)?;
    let (shared, node_id) = doc_node_pair(ruby, document_value, node_value)?;
    let state = lock_doc(&shared);
    if all {
        namespace_fixup::markup_all(&state.doc, node_id)
            .map_err(|error| crate::moxml_error(ruby, error))
    } else {
        namespace_fixup::markup(&state.doc, node_id)
            .map_err(|error| crate::moxml_error(ruby, error))
    }
}

fn nsfixup_markup_for(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value, Value, Value, Value), (), (), (), RHash, ()>(args)?;
    let (document_value, node_value, host_value, parent_value): (Value, Value, Value, Value) =
        args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let all = opts.bool("all", false)?;
    let (source_shared, source_id) = doc_node_pair(ruby, document_value, node_value)?;
    let host_handle = fast_document(ruby, host_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Document for host",
        )
    })?;
    let parent_handle = fast_node(ruby, parent_value)?;
    let parent_id = parent_handle.arena_id(ruby)?;
    if !Arc::ptr_eq(&host_handle.inner, &parent_handle.doc) {
        return Err(convert::native_error(
            ruby,
            "parent node belongs to a different host document",
        ));
    }
    if Arc::ptr_eq(&source_shared, &host_handle.inner) {
        let state = lock_doc(&source_shared);
        return namespace_fixup::markup_for(&state.doc, source_id, &state.doc, parent_id, all)
            .map_err(|error| crate::moxml_error(ruby, error));
    }
    let host_shared = Arc::clone(&host_handle.inner);
    // Acquire both document locks in a stable address order so
    // concurrent opposite-direction calls cannot deadlock.
    let source_first =
        (Arc::as_ptr(&source_shared) as usize) < (Arc::as_ptr(&host_shared) as usize);
    let (first, second) = if source_first {
        (&source_shared, &host_shared)
    } else {
        (&host_shared, &source_shared)
    };
    let first_guard = lock_doc(first);
    let second_guard = lock_doc(second);
    let (source_doc, host_doc) = if source_first {
        (&first_guard.doc, &second_guard.doc)
    } else {
        (&second_guard.doc, &first_guard.doc)
    };
    namespace_fixup::markup_for(source_doc, source_id, host_doc, parent_id, all)
        .map_err(|error| crate::moxml_error(ruby, error))
}

fn nsfixup_copy(ruby: &Ruby, args: &[Value]) -> Result<crate::NodeHandle, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), RHash, ()>(args)?;
    let (document_value, node_value, target_value): (Value, Value, Value) = args.required;
    let opts = Opts::from_ruby(ruby, args.keywords)?;
    let all = opts.bool("all", false)?;
    let parent_value = opts.get("parent");
    let (source_shared, source_id) = doc_node_pair(ruby, document_value, node_value)?;
    let target_handle = fast_document(ruby, target_value).map_err(|_| {
        Error::new(
            ruby.exception_type_error(),
            "expected a Moxml::Native::Document for target",
        )
    })?;
    let parent_id = match parent_value {
        Some(value) => {
            let parent_handle = fast_node(ruby, value)?;
            if !Arc::ptr_eq(&target_handle.inner, &parent_handle.doc) {
                return Err(convert::native_error(
                    ruby,
                    "parent node belongs to a different target document",
                ));
            }
            Some(parent_handle.arena_id(ruby)?)
        }
        None => None,
    };
    if Arc::ptr_eq(&source_shared, &target_handle.inner) {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "source and target documents must be different",
        ));
    }
    let target_shared = Arc::clone(&target_handle.inner);
    let source_first =
        (Arc::as_ptr(&source_shared) as usize) <= (Arc::as_ptr(&target_shared) as usize);
    let new_id = if source_first {
        let source_guard = lock_doc(&source_shared);
        let mut target_guard = lock_doc(&target_shared);
        namespace_fixup::copy(
            &source_guard.doc,
            source_id,
            &mut target_guard.doc,
            parent_id,
            all,
        )
        .map_err(|error| crate::moxml_error(ruby, error))?
    } else {
        let mut target_guard = lock_doc(&target_shared);
        let source_guard = lock_doc(&source_shared);
        namespace_fixup::copy(
            &source_guard.doc,
            source_id,
            &mut target_guard.doc,
            parent_id,
            all,
        )
        .map_err(|error| crate::moxml_error(ruby, error))?
    };
    Ok(crate::arena_handle(&target_handle.inner, new_id))
}

// ---- init ----------------------------------------------------------------

pub(crate) fn init(ruby: &Ruby, native: &magnus::RModule) -> Result<(), Error> {
    let resolver = native.define_class("Resolver", ruby.class_object())?;
    resolver.define_singleton_method("new", function!(resolver_new, -1))?;
    resolver.define_singleton_method("from_env", function!(resolver_from_env, -1))?;
    resolver.define_singleton_method("with_catalogs", function!(resolver_with_catalogs, -1))?;
    resolver.define_method("with", method!(resolver_with, -1))?;
    resolver.define_method("with_prefer", method!(resolver_with_prefer, 1))?;
    resolver.define_method("with_no_network", method!(resolver_with_no_network, 1))?;
    resolver.define_method(
        "with_allow_local_files",
        method!(resolver_with_allow_local_files, 1),
    )?;
    resolver.define_method("with_cache", method!(resolver_with_cache, 1))?;
    resolver.define_method("with_document", method!(resolver_with_document, 1))?;
    resolver.define_method(
        "with_resource_loader",
        method!(resolver_with_resource_loader, 1),
    )?;
    resolver.define_method(
        "has_resource_loader?",
        method!(resolver_has_resource_loader, 0),
    )?;
    resolver.define_method("with_policy", method!(resolver_with_policy, 1))?;
    resolver.define_method("resolve_external", method!(resolver_resolve_external, -1))?;
    resolver.define_method("resolve_system", method!(resolver_resolve_system, 1))?;
    resolver.define_method("resolve_public", method!(resolver_resolve_public, 1))?;
    resolver.define_method("resolve_uri", method!(resolver_resolve_uri, -1))?;
    resolver.define_method("resolve", method!(resolver_resolve, -1))?;
    resolver.define_method("read", method!(resolver_read, 1))?;
    resolver.define_method("read_bytes", method!(resolver_read_bytes, 1))?;
    resolver.define_method("read_local", method!(resolver_read_local, 1))?;
    resolver.define_method("read_local_bytes", method!(resolver_read_local_bytes, 1))?;
    resolver.define_method("read_remote", method!(resolver_read_remote, 1))?;
    resolver.define_method("read_remote_bytes", method!(resolver_read_remote_bytes, 1))?;
    resolver.define_method("disabled?", method!(resolver_disabled, 0))?;
    resolver.define_method("no_network?", method!(resolver_no_network, 0))?;
    resolver.define_method("allow_local_files?", method!(resolver_allow_local_files, 0))?;
    resolver.define_method("prefer", method!(resolver_prefer, 0))?;
    resolver.define_method("catalog_locations", method!(resolver_catalog_locations, 0))?;
    resolver.define_method("catalog_paths", method!(resolver_catalog_paths, 0))?;

    let catalog = native.define_module("Catalog")?;
    catalog.define_module_function("clear_cache", function!(catalog_clear_cache, 0))?;
    catalog.define_module_function("cache_len", function!(catalog_cache_len, 0))?;

    let preprocessor = catalog.define_class("Preprocessor", ruby.class_object())?;
    preprocessor.define_singleton_method("new", function!(preprocessor_new, 1))?;
    preprocessor.define_method("process", method!(preprocessor_process, -1))?;

    let composition = catalog.define_class("Composition", ruby.class_object())?;
    composition.define_singleton_method("new", function!(composition_new, 1))?;
    composition.define_method("prepare_xsd", method!(composition_prepare_xsd, 1))?;
    composition.define_method("prepare_xslt", method!(composition_prepare_xslt, -1))?;

    let prepared = native.define_class("PreparedXsd", ruby.class_object())?;
    prepared.define_method("root_paths", method!(prepared_xsd_root_paths, 0))?;
    prepared.define_method("root_sources", method!(prepared_xsd_root_sources, 0))?;
    prepared.define_method("root_locations", method!(prepared_xsd_root_locations, 0))?;

    let document = native.define_class("CatalogDocument", ruby.class_object())?;
    document.define_singleton_method("parse", function!(catalog_document_parse, -1))?;
    document.define_method("uri", method!(catalog_document_uri, 0))?;
    document.define_method("entries", method!(catalog_document_entries, 0))?;
    document.define_method("entries_of", method!(catalog_document_entries_of, 1))?;

    let entry = native.define_class("CatalogEntry", ruby.class_object())?;
    entry.define_method("kind", method!(catalog_entry_kind, 0))?;
    entry.define_method("match_value", method!(catalog_entry_match_value, 0))?;
    entry.define_method("value", method!(catalog_entry_value, 0))?;
    entry.define_method("prefer", method!(catalog_entry_prefer, 0))?;
    entry.define_method("order", method!(catalog_entry_order, 0))?;
    entry.define_method("to_h", method!(catalog_entry_to_h, 0))?;

    let uri = native.define_module("URIUtils")?;
    uri.define_module_function("has_scheme", function!(uri_has_scheme, 1))?;
    uri.define_module_function("drive_path", function!(uri_drive_path, 1))?;
    uri.define_module_function("file_uri", function!(uri_file_uri, 1))?;
    uri.define_module_function("network_uri", function!(uri_network_uri, 1))?;
    uri.define_module_function("absolute_reference", function!(uri_absolute_reference, 1))?;
    uri.define_module_function("normalize_uri", function!(uri_normalize_uri, 1))?;
    uri.define_module_function("normalize_public_id", function!(uri_normalize_public_id, 1))?;
    uri.define_module_function("publicid_urn", function!(uri_publicid_urn, 1))?;
    uri.define_module_function("unwrap_publicid_urn", function!(uri_unwrap_publicid_urn, 1))?;
    uri.define_module_function("resolve", function!(uri_resolve, -1))?;
    uri.define_module_function("path_to_file_uri", function!(uri_path_to_file_uri, 1))?;
    uri.define_module_function("escape_path", function!(uri_escape_path, 1))?;
    uri.define_module_function("file_uri_to_path", function!(uri_file_uri_to_path, 1))?;
    uri.define_module_function("to_path", function!(uri_to_path, 1))?;
    uri.define_module_function("canonical_location", function!(uri_canonical_location, 1))?;
    uri.define_module_function("strip_fragment", function!(uri_strip_fragment, 1))?;
    uri.define_module_function("normalize_location", function!(uri_normalize_location, 1))?;
    uri.define_module_function("escape_attr", function!(uri_escape_attr, 1))?;
    uri.define_module_function("relative_reference", function!(uri_relative_reference, -1))?;
    uri.define_module_function("same_location", function!(uri_same_location, -1))?;
    uri.define_module_function("base_uri_for", function!(uri_base_uri_for, -1))?;

    let xinclude = native.define_module("XInclude")?;
    xinclude.define_module_function("process", function!(xinclude_process, -1))?;

    let nsfixup = native.define_module("NamespaceFixup")?;
    nsfixup.define_module_function(
        "in_scope_bindings",
        function!(nsfixup_in_scope_bindings, -1),
    )?;
    nsfixup.define_module_function("needed_bindings", function!(nsfixup_needed_bindings, -1))?;
    nsfixup.define_module_function(
        "declared_prefixes",
        function!(nsfixup_declared_prefixes, -1),
    )?;
    nsfixup.define_module_function("default_binding", function!(nsfixup_default_binding, -1))?;
    nsfixup.define_module_function("markup", function!(nsfixup_markup, -1))?;
    nsfixup.define_module_function("markup_for", function!(nsfixup_markup_for, -1))?;
    nsfixup.define_module_function("copy", function!(nsfixup_copy, -1))?;

    Ok(())
}
