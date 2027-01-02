//! Ruby <-> Rust conversion helpers shared by the extension modules:
//! error mapping, keyword-option parsing, Ruby value materialization,
//! and the format value converters.

use std::collections::HashMap;

use magnus::{
    exception::ExceptionClass, prelude::*, r_hash::ForEach, Error, RArray, RHash, RString,
    Ruby, Symbol, TryConvert, Value,
};

use moxml::document::{Error as MoxmlError, NodeId};

pub type OptsMap = HashMap<String, Value>;

/// A keyword-option bag: every Ruby keyword becomes a String key.
pub struct Opts {
    map: OptsMap,
}

impl Opts {
    pub fn from_ruby(ruby: &Ruby, hash: RHash) -> Result<Opts, Error> {
        let _ = ruby;
        let mut map = HashMap::new();
        hash.foreach(|key: Value, value: Value| -> Result<ForEach, Error> {
            let key = value_to_string(key)?;
            map.insert(key, value);
            Ok(ForEach::Continue)
        })?;
        Ok(Opts { map })
    }

    #[allow(dead_code)]
    pub fn empty() -> Opts {
        Opts {
            map: HashMap::new(),
        }
    }

    pub fn get(&self, key: &str) -> Option<Value> {
        self.map.get(key).copied().filter(|v| !v.is_nil())
    }

    pub fn has(&self, key: &str) -> bool {
        self.map.contains_key(key)
    }

    pub fn bool(&self, key: &str, default: bool) -> Result<bool, Error> {
        match self.get(key) {
            Some(value) => bool_of(value),
            None => Ok(default),
        }
    }

    pub fn opt_bool(&self, key: &str) -> Result<Option<bool>, Error> {
        match self.get(key) {
            Some(value) => Ok(Some(bool_of(value)?)),
            None => Ok(None),
        }
    }

    pub fn opt_usize(&self, key: &str) -> Result<Option<usize>, Error> {
        match self.get(key) {
            Some(value) => {
                if value.is_nil() {
                    return Ok(None);
                }
                let int: i64 = TryConvert::try_convert(value).map_err(|_| {
                    let ruby = Ruby::get_with(value);
                    Error::new(
                        ruby.exception_type_error(),
                        format!("option {key} must be an Integer"),
                    )
                })?;
                if int < 0 {
                    let ruby = Ruby::get_with(value);
                    return Err(Error::new(
                        ruby.exception_arg_error(),
                        format!("option {key} must be non-negative"),
                    ));
                }
                Ok(Some(int as usize))
            }
            None => Ok(None),
        }
    }

    pub fn opt_string(&self, key: &str) -> Result<Option<String>, Error> {
        match self.get(key) {
            Some(value) => Ok(Some(value_to_string(value)?)),
            None => Ok(None),
        }
    }

    pub fn string(&self, key: &str, default: &str) -> Result<String, Error> {
        match self.get(key) {
            Some(value) => value_to_string(value),
            None => Ok(default.to_string()),
        }
    }

    pub fn string_list(&self, key: &str) -> Result<Vec<String>, Error> {
        match self.get(key) {
            Some(value) => array_to_strings(value),
            None => Ok(Vec::new()),
        }
    }

    #[allow(dead_code)]
    pub fn string_hash(&self, key: &str) -> Result<HashMap<String, String>, Error> {
        match self.get(key) {
            Some(value) => hash_to_strings(value),
            None => Ok(HashMap::new()),
        }
    }

    #[allow(dead_code)]
    pub fn bytes(&self, key: &str) -> Result<Option<Vec<u8>>, Error> {
        match self.get(key) {
            Some(value) => {
                let s = RString::from_value(value).ok_or_else(|| {
                    let ruby = Ruby::get_with(value);
                    Error::new(
                        ruby.exception_type_error(),
                        format!("option {key} must be a String"),
                    )
                })?;
                Ok(Some(unsafe { s.as_slice().to_vec() }))
            }
            None => Ok(None),
        }
    }
}

pub fn is_true(value: Value) -> bool {
    let ruby = Ruby::get_with(value);
    value.equal(ruby.qtrue().as_value()).unwrap_or(false)
}

pub fn is_false(value: Value) -> bool {
    let ruby = Ruby::get_with(value);
    value.equal(ruby.qfalse().as_value()).unwrap_or(false)
}

pub fn bool_of(value: Value) -> Result<bool, Error> {
    let ruby = Ruby::get_with(value);
    if value.is_nil() || is_false(value) {
        return Ok(false);
    }
    if is_true(value) {
        return Ok(true);
    }
    if let Some(sym) = Symbol::from_value(value) {
        let name = sym.name()?;
        match name.as_ref() {
            "true" | "yes" => return Ok(true),
            "false" | "no" | "nil" => return Ok(false),
            _ => {}
        }
    }
    let _ = ruby;
    Ok(true)
}

/// Converts a Ruby value to a String: Strings stay as-is, everything
/// else answers `#to_s`.
pub fn value_to_string(value: Value) -> Result<String, Error> {
    String::try_convert(value).or_else(|_| value.funcall::<_, _, String>("to_s", ()))
}

pub fn opt_string_value(value: Value) -> Result<Option<String>, Error> {
    if value.is_nil() {
        return Ok(None);
    }
    Ok(Some(value_to_string(value)?))
}

pub fn array_to_strings(value: Value) -> Result<Vec<String>, Error> {
    let array = RArray::from_value(value).ok_or_else(|| {
        let ruby = Ruby::get_with(value);
        Error::new(
            ruby.exception_type_error(),
            "expected an Array of Strings",
        )
    })?;
    let mut out = Vec::with_capacity(array.len());
    for item in array {
        out.push(value_to_string(item)?);
    }
    Ok(out)
}

pub fn hash_to_strings(value: Value) -> Result<HashMap<String, String>, Error> {
    let hash = RHash::from_value(value).ok_or_else(|| {
        let ruby = Ruby::get_with(value);
        Error::new(ruby.exception_type_error(), "expected a Hash of Strings")
    })?;
    let mut out = HashMap::with_capacity(hash.len());
    hash.foreach(|key: Value, val: Value| -> Result<ForEach, Error> {
        out.insert(value_to_string(key)?, value_to_string(val)?);
        Ok(ForEach::Continue)
    })?;
    Ok(out)
}

/// Parses an optional positional namespaces Hash (prefix => URI).
pub fn parse_namespaces(value: Option<Value>) -> Result<HashMap<String, String>, Error> {
    let Some(value) = value else {
        return Ok(HashMap::new());
    };
    if value.is_nil() {
        return Ok(HashMap::new());
    }
    hash_to_strings(value)
}

/// Parses attributes given as a Hash or an Array of [name, value] pairs.
pub fn parse_attrs(value: Option<Value>) -> Result<Vec<(String, String)>, Error> {
    let Some(value) = value else {
        return Ok(Vec::new());
    };
    if value.is_nil() {
        return Ok(Vec::new());
    }
    if let Some(hash) = RHash::from_value(value) {
        let mut out = Vec::with_capacity(hash.len());
        hash.foreach(|key: Value, val: Value| -> Result<ForEach, Error> {
            out.push((value_to_string(key)?, value_to_string(val)?));
            Ok(ForEach::Continue)
        })?;
        return Ok(out);
    }
    if let Some(array) = RArray::from_value(value) {
        let mut out = Vec::with_capacity(array.len());
        for item in array {
            let pair: RArray = RArray::try_convert(item).map_err(|_| {
                let ruby = Ruby::get_with(value);
                Error::new(
                    ruby.exception_type_error(),
                    "attributes must be a Hash or an Array of [name, value] pairs",
                )
            })?;
            let mut iter = pair.into_iter();
            let key = iter.next().ok_or_else(|| {
                let ruby = Ruby::get_with(value);
                Error::new(ruby.exception_arg_error(), "attribute pair is empty")
            })?;
            let val = iter.next().ok_or_else(|| {
                let ruby = Ruby::get_with(value);
                Error::new(ruby.exception_arg_error(), "attribute pair has one element")
            })?;
            out.push((value_to_string(key)?, value_to_string(val)?));
        }
        return Ok(out);
    }
    let ruby = Ruby::get_with(value);
    Err(Error::new(
        ruby.exception_type_error(),
        "attributes must be a Hash or an Array of [name, value] pairs",
    ))
}


/// Fetches a Hash entry by either Symbol or String key (Ruby callers
/// naturally use symbol keys for option/spec hashes).
pub fn hash_get(ruby: &Ruby, hash: RHash, name: &str) -> Option<Value> {
    let sym = ruby.to_symbol(name);
    if let Ok(value) = hash.aref::<_, Value>(sym) {
        if !value.is_nil() {
            return Some(value);
        }
    }
    if let Ok(value) = hash.aref::<_, Value>(name) {
        if !value.is_nil() {
            return Some(value);
        }
    }
    None
}

// ---- error classes ----------------------------------------------------

pub fn exception_class(ruby: &Ruby, path: &str) -> ExceptionClass {
    ruby.class_object()
        .funcall::<_, _, ExceptionClass>("const_get", (path,))
        .unwrap_or_else(|_| ruby.exception_runtime_error())
}

pub fn class_error(ruby: &Ruby, path: &str, message: impl Into<String>) -> Error {
    Error::new(exception_class(ruby, path), message.into())
}

pub fn native_error(ruby: &Ruby, message: impl Into<String>) -> Error {
    Error::new(
        exception_class(ruby, "Moxml::Native::Error"),
        message.into(),
    )
}

/// Maps a moxml-rs document error to the typed Ruby error hierarchy.
/// Every subclass inherits Moxml::Native::Error.
pub fn moxml_error(ruby: &Ruby, error: MoxmlError) -> Error {
    if let MoxmlError::Catalog(error) = error {
        return crate::catalog::catalog_error(ruby, error);
    }
    let path = match &error {
        MoxmlError::XInclude(_) => "Moxml::Native::XIncludeError",
        MoxmlError::XPath(_) => "Moxml::Native::XPathError",
        MoxmlError::Css(_) => "Moxml::Native::CssError",
        MoxmlError::Xslt(_) => "Moxml::Native::XsltError",
        MoxmlError::RelaxNg(_) => "Moxml::Native::RelaxNgError",
        MoxmlError::Schematron(_) => "Moxml::Native::SchematronError",
        MoxmlError::Engine(_) => "Moxml::Native::EngineError",
        _ => "Moxml::Native::Error",
    };
    Error::new(exception_class(ruby, path), error.to_string())
}

/// Parse failures always answer Moxml::Native::ParseError.
pub fn parse_error(ruby: &Ruby, error: MoxmlError) -> Error {
    Error::new(
        exception_class(ruby, "Moxml::Native::ParseError"),
        error.to_string(),
    )
}

#[allow(dead_code)]
pub fn format_error(ruby: &Ruby, class: &str, message: impl Into<String>) -> Error {
    Error::new(
        exception_class(ruby, class),
        format!("Moxml::Native::FormatError {}: {}", class, message.into()),
    )
}

// ---- small Ruby hash builders -----------------------------------------

pub fn pair_array(ruby: &Ruby, name: &str, value: &str) -> RArray {
    let pair = ruby.ary_new_capa(2);
    let _ = pair.push(name);
    let _ = pair.push(value);
    pair
}

#[allow(dead_code)]
pub fn num_to_ruby(ruby: &Ruby, number: f64) -> Value {
    ruby.into_value(number)
}

// ---- source span helpers ------------------------------------------------

pub fn range_hash(ruby: &Ruby, start: usize, end: usize) -> RHash {
    let hash = ruby.hash_new();
    let _ = hash.aset(ruby.to_symbol("start"), start);
    let _ = hash.aset(ruby.to_symbol("end"), end);
    hash
}

/// Converts a `SourceSpan` to a Ruby Hash with byte ranges and 1-based
/// line/column positions computed against the retained source bytes.
pub fn source_span_hash(
    ruby: &Ruby,
    span: &moxml::document::SourceSpan,
    source: Option<&[u8]>,
) -> RHash {
    let hash = ruby.hash_new();
    let _ = hash.aset(ruby.to_symbol("start"), span.full.start);
    let _ = hash.aset(ruby.to_symbol("end"), span.full.end);
    let _ = hash.aset(ruby.to_symbol("start_tag_start"), span.start_tag.start);
    let _ = hash.aset(ruby.to_symbol("start_tag_end"), span.start_tag.end);
    match &span.end_tag {
        Some(end) => {
            let _ = hash.aset(ruby.to_symbol("end_tag_start"), end.start);
            let _ = hash.aset(ruby.to_symbol("end_tag_end"), end.end);
        }
        None => {
            let _ = hash.aset(ruby.to_symbol("end_tag_start"), ruby.qnil());
            let _ = hash.aset(ruby.to_symbol("end_tag_end"), ruby.qnil());
        }
    }
    let _ = hash.aset(ruby.to_symbol("self_closing"), span.self_closing);
    if let Some(bytes) = source {
        let (sl, sc) = moxml::document::line_column(bytes, span.full.start);
        let (el, ec) = moxml::document::line_column(bytes, span.full.end);
        let _ = hash.aset(ruby.to_symbol("start_line"), sl);
        let _ = hash.aset(ruby.to_symbol("start_column"), sc);
        let _ = hash.aset(ruby.to_symbol("end_line"), el);
        let _ = hash.aset(ruby.to_symbol("end_column"), ec);
    }
    hash
}

#[allow(dead_code)]
pub fn position_tuple(source: &[u8], offset: usize) -> (usize, usize) {
    moxml::document::line_column(source, offset)
}

// ---- value conversion ---------------------------------------------------

/// Converts a yeptris Value (the JSON/YAML/CBOR data model) to Ruby.
pub fn yep_value_to_ruby(ruby: &Ruby, value: &yeptris::Value) -> Result<Value, Error> {
    match value {
        yeptris::Value::Null => Ok(ruby.qnil().as_value()),
        yeptris::Value::Bool(b) => Ok(ruby.into_value(*b)),
        yeptris::Value::Number(number) => match number {
            yeptris::Number::I64(i) => Ok(ruby.into_value(*i)),
            yeptris::Number::U64(u) => Ok(ruby.into_value(*u as i64)),
            yeptris::Number::F64(f) => Ok(ruby.into_value(*f)),
        },
        yeptris::Value::String(s) => Ok(ruby.str_new(s).as_value()),
        yeptris::Value::Sequence(items) => {
            let array = ruby.ary_new_capa(items.len());
            for item in items {
                array.push(yep_value_to_ruby(ruby, item)?)?;
            }
            Ok(array.as_value())
        }
        yeptris::Value::Mapping(mapping) => {
            let hash = ruby.hash_new_capa(mapping.0.len());
            for (key, val) in &mapping.0 {
                let key = yep_value_to_ruby(ruby, key)?;
                let val = yep_value_to_ruby(ruby, val)?;
                hash.aset(key, val)?;
            }
            Ok(hash.as_value())
        }
        yeptris::Value::Tagged(tagged) => yep_value_to_ruby(ruby, &tagged.value),
    }
}

/// Converts a Ruby value to the yeptris Value model. Symbols become
/// Strings; Hash keys must be Strings (JSON requires object keys).
pub fn ruby_to_yep_value(value: Value) -> Result<yeptris::Value, Error> {
    let ruby = Ruby::get_with(value);
    if value.is_nil() {
        return Ok(yeptris::Value::Null);
    }
    if is_true(value) {
        return Ok(yeptris::Value::Bool(true));
    }
    if is_false(value) {
        return Ok(yeptris::Value::Bool(false));
    }
    if let Some(s) = RString::from_value(value) {
        let text = unsafe { s.as_slice() };
        let text = std::str::from_utf8(text).map_err(|_| {
            Error::new(ruby.exception_arg_error(), "format value string is not UTF-8")
        })?;
        return Ok(yeptris::Value::String(text.to_string()));
    }
    if let Some(sym) = Symbol::from_value(value) {
        return Ok(yeptris::Value::String(sym.name()?.to_string()));
    }
    if let Ok(i) = i64::try_convert(value) {
        return Ok(yeptris::Value::Number(yeptris::Number::I64(i)));
    }
    if let Ok(f) = f64::try_convert(value) {
        return Ok(yeptris::Value::Number(yeptris::Number::F64(f)));
    }
    if let Some(array) = RArray::from_value(value) {
        let mut out = Vec::with_capacity(array.len());
        for item in array {
            out.push(ruby_to_yep_value(item)?);
        }
        return Ok(yeptris::Value::Sequence(out));
    }
    if let Some(hash) = RHash::from_value(value) {
        let mut mapping = yeptris::Mapping::new();
        hash.foreach(|k: Value, v: Value| -> Result<ForEach, Error> {
            let key = match RString::from_value(k) {
                Some(s) => {
                    let bytes = unsafe { s.as_slice() };
                    std::str::from_utf8(bytes)
                        .map_err(|_| Error::new(ruby.exception_arg_error(), "key is not UTF-8"))?
                        .to_string()
                }
                None => value_to_string(k)?,
            };
            let val = ruby_to_yep_value(v)?;
            mapping.0.push((yeptris::Value::String(key), val));
            Ok(ForEach::Continue)
        })?;
        return Ok(yeptris::Value::Mapping(mapping));
    }
    // Fall back to #to_s for other scalar-like Ruby objects.
    let text = value_to_string(value)?;
    Ok(yeptris::Value::String(text))
}

/// Converts a teptris TOML Value to Ruby (datetime shapes become their
/// ISO 8601 / RFC 3339 spellings as Strings; the caller can wrap).
pub fn toml_value_to_ruby(ruby: &Ruby, value: &teptris::Value) -> Result<Value, Error> {
    use teptris::Value as TV;
    Ok(match value {
        TV::String(s) => ruby.str_new(s).as_value(),
        TV::Integer(i) => ruby.into_value(*i),
        TV::Float(f) => ruby.into_value(*f),
        TV::RawNumber(lexeme) => {
            if let Ok(i) = lexeme.parse::<i64>() {
                ruby.into_value(i)
            } else if let Ok(f) = lexeme.parse::<f64>() {
                ruby.into_value(f)
            } else {
                ruby.str_new(lexeme).as_value()
            }
        }
        TV::Boolean(b) => ruby.into_value(*b),
        TV::Datetime(dt) => ruby.str_new(&format_toml_datetime(dt)).as_value(),
        TV::Array(items) => {
            let array = ruby.ary_new_capa(items.len());
            for item in items {
                array.push(toml_value_to_ruby(ruby, item)?)?;
            }
            array.as_value()
        }
        TV::Table(table) => {
            let hash = ruby.hash_new_capa(table.len());
            for (key, val) in table.iter() {
                hash.aset(key, toml_value_to_ruby(ruby, val)?)?;
            }
            hash.as_value()
        }
    })
}

pub fn format_toml_datetime(dt: &teptris::Datetime) -> String {
    use teptris::DatetimeKind;
    let mut out = match dt.kind {
        DatetimeKind::Date => format!("{:04}-{:02}-{:02}", dt.year, dt.month, dt.day),
        DatetimeKind::Time => {
            let mut s = format!("{:02}:{:02}:{:02}", dt.hour, dt.minute, dt.second);
            if dt.nanosecond != 0 {
                s.push_str(&format!(".{:09}", dt.nanosecond));
            }
            s
        }
        DatetimeKind::LocalDateTime | DatetimeKind::Offset => {
            let mut s = format!(
                "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}",
                dt.year, dt.month, dt.day, dt.hour, dt.minute, dt.second
            );
            if dt.nanosecond != 0 {
                s.push_str(&format!(".{:09}", dt.nanosecond));
            }
            s
        }
    };
    if let Some(offset) = dt.offset_seconds {
        if dt.kind == DatetimeKind::Offset {
            let sign = if offset < 0 { '-' } else { '+' };
            let abs = offset.abs();
            out.push_str(&format!(
                "{}{:02}:{:02}",
                sign,
                abs / 3600,
                (abs % 3600) / 60
            ));
        }
    }
    out
}

pub fn ruby_to_toml_value(value: Value) -> Result<teptris::Value, Error> {
    let ruby = Ruby::get_with(value);
    if let Some(s) = RString::from_value(value) {
        let bytes = unsafe { s.as_slice() };
        let text = std::str::from_utf8(bytes)
            .map_err(|_| Error::new(ruby.exception_arg_error(), "TOML value is not UTF-8"))?;
        return Ok(teptris::Value::String(text.to_string()));
    }
    if let Some(sym) = Symbol::from_value(value) {
        return Ok(teptris::Value::String(sym.name()?.to_string()));
    }
    if is_true(value) {
        return Ok(teptris::Value::Boolean(true));
    }
    if is_false(value) {
        return Ok(teptris::Value::Boolean(false));
    }
    if let Ok(i) = i64::try_convert(value) {
        return Ok(teptris::Value::Integer(i));
    }
    if let Ok(f) = f64::try_convert(value) {
        return Ok(teptris::Value::Float(f));
    }
    if let Some(array) = RArray::from_value(value) {
        let mut out = Vec::with_capacity(array.len());
        for item in array {
            out.push(ruby_to_toml_value(item)?);
        }
        return Ok(teptris::Value::Array(out));
    }
    if let Some(hash) = RHash::from_value(value) {
        let mut entries = Vec::with_capacity(hash.len());
        hash.foreach(|k: Value, v: Value| -> Result<ForEach, Error> {
            entries.push((value_to_string(k)?, ruby_to_toml_value(v)?));
            Ok(ForEach::Continue)
        })?;
        return Ok(teptris::Value::Table(teptris::Table::from_entries(entries)));
    }
    let text = value_to_string(value)?;
    Ok(teptris::Value::String(text))
}

pub fn serde_json_to_ruby(ruby: &Ruby, value: &serde_json::Value) -> Result<Value, Error> {
    Ok(match value {
        serde_json::Value::Null => ruby.qnil().as_value(),
        serde_json::Value::Bool(b) => ruby.into_value(*b),
        serde_json::Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                ruby.into_value(i)
            } else if let Some(u) = n.as_u64() {
                ruby.into_value(u as i64)
            } else {
                ruby.into_value(n.as_f64().unwrap_or(f64::NAN))
            }
        }
        serde_json::Value::String(s) => ruby.str_new(s).as_value(),
        serde_json::Value::Array(items) => {
            let array = ruby.ary_new_capa(items.len());
            for item in items {
                array.push(serde_json_to_ruby(ruby, item)?)?;
            }
            array.as_value()
        }
        serde_json::Value::Object(map) => {
            let hash = ruby.hash_new_capa(map.len());
            for (key, val) in map {
                hash.aset(ruby.to_symbol(key), serde_json_to_ruby(ruby, val)?)?;
            }
            hash.as_value()
        }
    })
}

// ---- node lookup helpers used by features ------------------------------

/// Resolves an optional argument that may be a native Document handle,
/// a native Node handle, or a raw XML/String input.
#[allow(dead_code)]
pub fn string_or_bytes(value: Value) -> Result<Vec<u8>, Error> {
    let ruby = Ruby::get_with(value);
    if let Some(s) = RString::from_value(value) {
        return Ok(unsafe { s.as_slice().to_vec() });
    }
    if value.is_nil() {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "expected a String (or IO-like object)",
        ));
    }
    let text: String = value.funcall("to_s", ())?;
    Ok(text.into_bytes())
}

#[allow(dead_code)]
pub fn node_id_or_error(id: Option<NodeId>, ruby: &Ruby) -> Result<NodeId, Error> {
    id.ok_or_else(|| native_error(ruby, "operation requires a document node"))
}
