//! magnus 0.9.5 native Rust engine behind the Canon Ruby API.
//!
//! The processing model is `canon-rs` 0.1.11 (the Rust runtime of the
//! canon contract): canonical forms (inclusive C14N 1.1, RFC 8785 JCS,
//! YAML, HTML), deterministic CBOR (RFC 8949 Section 4.2.1), RDF Dataset
//! Canonicalization 1.0 (RDFC-1.0) for N-Quads, canonical digests,
//! equivalence, structured differences, the semantic tree diff, the RFC
//! 6902/7396/5261 patch formats, and the three-way structural merge.
//! Every function is stateless — arguments in, Ruby values out — so the
//! extension holds no global mutable state and independent calls are
//! safe from worker Ractors.

use magnus::{
    function, kwargs,
    prelude::*,
    r_hash::ForEach,
    scan_args::{get_kwargs, scan_args},
    Error, ExceptionClass, Float, Integer, RArray, RHash, RString, Ruby, Value,
};

use canon_rs::{
    merge::{Conflict, MergeResult},
    patch::GeneratedPatch,
    semantic::{MatchBy, SemanticDiffOptions},
    CanonicalizeOptions, CborDiffResult, ComparisonResult, DiffCode, DiffValue, Difference,
    Error as CanonRsError, Format, JsonNumber, JsonValue, PatchValue, Profile, RdfcDiffResult,
};

extern "C" {
    /// Declares the extension Ractor-safe (ruby/internal/intern/load.h).
    fn rb_ext_ractor_safe(flag: bool);
}

fn exception_class(ruby: &Ruby, path: &str) -> ExceptionClass {
    ruby.class_object()
        .funcall::<_, _, ExceptionClass>("const_get", (path,))
        .unwrap_or_else(|_| ruby.exception_standard_error())
}

/// Maps a canon-rs error onto the closest canon Ruby exception class.
///
/// Format mismatches, patch refusals and JCS/I-JSON refusals keep their
/// dedicated subclasses; every other failure (malformed input, C14N
/// refusal, relative namespace URI, unsupported format/profile) is a
/// `Canon::Error`.
fn canon_error(ruby: &Ruby, error: CanonRsError) -> Error {
    match error {
        CanonRsError::CompareFormatMismatch { first, second } => {
            let class = exception_class(ruby, "Canon::CompareFormatMismatchError");
            match class.new_instance((first.as_str(), second.as_str())) {
                Ok(instance) => Error::from(instance),
                Err(_) => Error::new(
                    class,
                    format!("Cannot compare different formats: {first} vs {second}"),
                ),
            }
        }
        CanonRsError::PatchError { message, operation } => {
            let class = exception_class(ruby, "Canon::PatchError");
            let operation: Value = match operation {
                Some(op) => ruby.str_new(&op).as_value(),
                None => ruby.qnil().as_value(),
            };
            let keywords = kwargs!(ruby, "operation" => operation);
            match class.new_instance((message.clone(), keywords)) {
                Ok(instance) => Error::from(instance),
                Err(_) => Error::new(class, message),
            }
        }
        CanonRsError::PatchUnrepresentable(message) => Error::new(
            exception_class(ruby, "Canon::PatchUnrepresentableError"),
            message,
        ),
        error @ (CanonRsError::JcsNonFiniteNumber
        | CanonRsError::JcsIntegerOutOfRange(_)
        | CanonRsError::JcsInvalidUtf16(_)
        | CanonRsError::JsonDuplicateKey(_)) => Error::new(
            exception_class(ruby, "Canon::Json::JCS::Error"),
            error.to_string(),
        ),
        CanonRsError::CborParse(message) => {
            Error::new(exception_class(ruby, "Canon::CborParseError"), message)
        }
        CanonRsError::CborDuplicateKey(key) => {
            Error::new(exception_class(ruby, "Canon::CborDuplicateKeyError"), key)
        }
        CanonRsError::CborNotDeterministic(message) => Error::new(
            exception_class(ruby, "Canon::CborNotDeterministicError"),
            message,
        ),
        CanonRsError::CborEncode(message) => {
            Error::new(exception_class(ruby, "Canon::CborEncodeError"), message)
        }
        CanonRsError::NQuadsParse(message) => {
            let class = exception_class(ruby, "Canon::NQuadsParseError");
            let (line, column) = nquads_position(&message);
            let line: Value = match line {
                Some(number) => ruby.into_value(number).as_value(),
                None => ruby.qnil().as_value(),
            };
            let column: Value = match column {
                Some(number) => ruby.into_value(number).as_value(),
                None => ruby.qnil().as_value(),
            };
            let keywords = kwargs!(ruby, "line" => line, "column" => column);
            match class.new_instance((message.clone(), keywords)) {
                Ok(instance) => Error::from(instance),
                Err(_) => Error::new(class, message),
            }
        }
        CanonRsError::Rdfc(message) => {
            Error::new(exception_class(ruby, "Canon::RdfcError"), message)
        }
        CanonRsError::SizeLimitExceeded {
            kind,
            actual,
            limit,
        } => {
            let class = exception_class(ruby, "Canon::SizeLimitExceededError");
            let kind_symbol: Value = ruby.to_symbol(&kind).as_value();
            match class.new_instance((
                kind_symbol,
                ruby.into_value(actual),
                ruby.into_value(limit),
            )) {
                Ok(instance) => Error::from(instance),
                Err(_) => Error::new(
                    class,
                    format!("Size limit exceeded: {kind} {actual} > {limit}"),
                ),
            }
        }
        other => Error::new(exception_class(ruby, "Canon::Error"), other.to_string()),
    }
}

/// The 1-based `line` and `column` carried by an N-Quads parse error
/// message ("line N, column M: ..."), when present.
fn nquads_position(message: &str) -> (Option<i64>, Option<i64>) {
    let Some(rest) = message.strip_prefix("line ") else {
        return (None, None);
    };
    let Some((line, rest)) = rest.split_once(", column ") else {
        return (None, None);
    };
    let Some((column, _)) = rest.split_once(':') else {
        return (None, None);
    };
    match (line.parse::<i64>(), column.parse::<i64>()) {
        (Ok(line), Ok(column)) => (Some(line), Some(column)),
        _ => (None, None),
    }
}

/// A Ruby String argument copied as raw bytes regardless of encoding
/// (CBOR inputs are byte strings; the pure-Ruby lane requires a String).
fn bytes_argument(ruby: &Ruby, value: Value) -> Result<Vec<u8>, Error> {
    if let Some(string) = RString::from_value(value) {
        return Ok(unsafe { string.as_slice() }.to_vec());
    }
    let class: Value = value.funcall("class", ())?;
    let class: String = class.funcall("to_s", ())?;
    Err(Error::new(
        ruby.exception_arg_error(),
        format!("CBOR input must be a String of bytes, got {class}"),
    ))
}

/// A Ruby-value copy of any name/value argument. A Ruby String is read
/// as UTF-8 bytes regardless of its encoding (a binary string read from
/// disk with valid UTF-8 bytes is accepted, as the pure-Ruby lanes
/// accept it); Symbol and other values answer `#to_s`.
fn value_to_string(ruby: &Ruby, value: Value) -> Result<String, Error> {
    if let Some(string) = RString::from_value(value) {
        let bytes = unsafe { string.as_slice() }.to_vec();
        return String::from_utf8(bytes).map_err(|_| {
            Error::new(
                ruby.exception_encoding_error(),
                "string contains invalid UTF-8 bytes",
            )
        });
    }
    value.funcall::<_, _, String>("to_s", ())
}

fn parse_format(ruby: &Ruby, value: Value) -> Result<Format, Error> {
    let name = value_to_string(ruby, value)?;
    name.parse::<Format>()
        .map_err(|error| canon_error(ruby, error))
}

fn parse_profile_name(ruby: &Ruby, name: &str, format: Format) -> Result<Profile, Error> {
    let name = name.to_ascii_lowercase().replace('-', "_");
    match name.as_str() {
        "" | "default" => Ok(Profile::Default),
        "strict" => Ok(Profile::Strict),
        "rendered" => Ok(Profile::Rendered),
        "spec_friendly" => Ok(Profile::SpecFriendly),
        "content_only" => Ok(Profile::ContentOnly),
        "html4" => Ok(Profile::Html4),
        "html5" => Ok(Profile::Html5),
        other => Err(canon_error(
            ruby,
            CanonRsError::UnsupportedProfile {
                format,
                profile: other.to_string(),
            },
        )),
    }
}

fn parse_profile(ruby: &Ruby, value: Option<Value>, format: Format) -> Result<Profile, Error> {
    let Some(value) = value else {
        return Ok(Profile::Default);
    };
    let name = value_to_string(ruby, value)?;
    parse_profile_name(ruby, &name, format)
}

/// The Ruby Canon comparison-result integer code for a canon-rs DiffCode
/// (mirrors `Canon::Comparison::MISSING_ATTRIBUTE` … `UNEQUAL_PRIMITIVES`).
fn diff_code_number(code: DiffCode) -> i64 {
    match code {
        DiffCode::MissingAttribute => 2,
        DiffCode::MissingNode => 3,
        DiffCode::UnequalAttributes => 4,
        DiffCode::UnequalComments => 5,
        DiffCode::UnequalDocuments => 6,
        DiffCode::UnequalElements => 7,
        DiffCode::UnequalNodeTypes => 8,
        DiffCode::UnequalTextContents => 9,
        DiffCode::MissingHashKey => 10,
        DiffCode::UnequalHashValues => 11,
        DiffCode::UnequalHashKeyOrder => 12,
        DiffCode::UnequalArrayLengths => 13,
        DiffCode::UnequalArrayElements => 14,
        DiffCode::UnequalTypes => 15,
        DiffCode::UnequalPrimitives => 16,
    }
}

fn diff_value_to_ruby(ruby: &Ruby, value: &DiffValue) -> Result<Value, Error> {
    let out: Value = match value {
        DiffValue::Null => ruby.qnil().as_value(),
        DiffValue::Bool(flag) => ruby.into_value(*flag).as_value(),
        DiffValue::Int(number) => ruby.integer_from_i128(*number).as_value(),
        DiffValue::Float(number) => ruby.into_value(*number).as_value(),
        DiffValue::String(text) => ruby.str_new(text).as_value(),
        DiffValue::Sequence(items) => {
            let array = ruby.ary_new_capa(items.len());
            for item in items {
                array.push(diff_value_to_ruby(ruby, item)?)?;
            }
            array.as_value()
        }
        DiffValue::Mapping(entries) => {
            let hash = ruby.hash_new_capa(entries.len());
            for (key, val) in entries {
                hash.aset(
                    diff_value_to_ruby(ruby, key)?,
                    diff_value_to_ruby(ruby, val)?,
                )?;
            }
            hash.as_value()
        }
    };
    Ok(out)
}

fn difference_to_ruby(ruby: &Ruby, difference: &Difference) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("path"), ruby.str_new(&difference.path))?;
    hash.aset(
        ruby.to_symbol("dimension"),
        ruby.to_symbol(difference.dimension.as_str()),
    )?;
    hash.aset(
        ruby.to_symbol("code"),
        ruby.to_symbol(difference.code.as_str()),
    )?;
    hash.aset(
        ruby.to_symbol("diff_code"),
        diff_code_number(difference.code),
    )?;
    hash.aset(ruby.to_symbol("reason"), ruby.str_new(&difference.reason))?;
    let value_a: Value = match &difference.value_a {
        Some(value) => diff_value_to_ruby(ruby, value)?,
        None => ruby.qnil().as_value(),
    };
    hash.aset(ruby.to_symbol("value_a"), value_a)?;
    let value_b: Value = match &difference.value_b {
        Some(value) => diff_value_to_ruby(ruby, value)?,
        None => ruby.qnil().as_value(),
    };
    hash.aset(ruby.to_symbol("value_b"), value_b)?;
    hash.aset(ruby.to_symbol("normative"), difference.normative)?;
    Ok(hash)
}

/// The Ruby-facing comparison result shape: a Hash carrying the
/// `Canon::Comparison::ComparisonResult` accessors as keys (`:format`,
/// `:profile`, `:profile_definition`, `:equivalent`, `:differences`,
/// `:summary`), with each difference a Hash in `DiffNode#to_h` shape
/// plus the canon-rs `:code` symbol / `:diff_code` integer.
fn comparison_result_to_ruby(ruby: &Ruby, result: &ComparisonResult) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(
        ruby.to_symbol("format"),
        ruby.to_symbol(result.format.as_str()),
    )?;
    hash.aset(
        ruby.to_symbol("profile"),
        ruby.to_symbol(result.profile.as_str()),
    )?;
    let definition: Value = match &result.profile_definition {
        Some(name) => ruby.str_new(name).as_value(),
        None => ruby.qnil().as_value(),
    };
    hash.aset(ruby.to_symbol("profile_definition"), definition)?;
    hash.aset(ruby.to_symbol("equivalent"), result.equivalent)?;
    let differences = ruby.ary_new_capa(result.differences.len());
    for difference in &result.differences {
        differences.push(difference_to_ruby(ruby, difference)?)?;
    }
    hash.aset(ruby.to_symbol("differences"), differences)?;
    hash.aset(ruby.to_symbol("summary"), ruby.str_new(&result.summary()))?;
    Ok(hash)
}

/// Converts a canon-rs [`JsonValue`] into its Ruby value: object keys are
/// Strings (the `JSON.parse` shape), integers stay Integers and floats
/// stay Floats.
fn json_value_to_ruby(ruby: &Ruby, value: &JsonValue) -> Result<Value, Error> {
    let out: Value = match value {
        JsonValue::Null => ruby.qnil().as_value(),
        JsonValue::Bool(flag) => ruby.into_value(*flag).as_value(),
        JsonValue::Number(JsonNumber::Int(number)) => ruby.integer_from_i128(*number).as_value(),
        JsonValue::Number(JsonNumber::Float(number)) => ruby.into_value(*number).as_value(),
        JsonValue::String(text) => ruby.str_new(text).as_value(),
        JsonValue::Array(items) => {
            let array = ruby.ary_new_capa(items.len());
            for item in items {
                array.push(json_value_to_ruby(ruby, item)?)?;
            }
            array.as_value()
        }
        JsonValue::Object(entries) => {
            let hash = ruby.hash_new_capa(entries.len());
            for (key, val) in entries {
                hash.aset(ruby.str_new(key), json_value_to_ruby(ruby, val)?)?;
            }
            hash.as_value()
        }
    };
    Ok(out)
}

/// Converts a canon-rs [`PatchValue`] into its Ruby value (`nil`,
/// booleans, integers, floats, strings, Arrays and String-keyed Hashes —
/// a non-string YAML mapping key is rendered by its canonical pointer
/// spelling).
fn patch_value_to_ruby(ruby: &Ruby, value: &PatchValue) -> Result<Value, Error> {
    json_value_to_ruby(ruby, &value.to_json_value())
}

/// A Ruby value as a [`JsonValue`] tree: Hash → object (keys via `#to_s`),
/// Array → array, String → string, Integer → integer, Float → number,
/// true/false → bool, nil → null, anything else (Symbols) via `#to_s`.
fn ruby_to_json_value(ruby: &Ruby, value: Value) -> Result<JsonValue, Error> {
    if value.is_nil() {
        return Ok(JsonValue::Null);
    }
    if value.equal(ruby.qtrue())? {
        return Ok(JsonValue::Bool(true));
    }
    if value.equal(ruby.qfalse())? {
        return Ok(JsonValue::Bool(false));
    }
    if RString::from_value(value).is_some() {
        return Ok(JsonValue::String(value_to_string(ruby, value)?));
    }
    if let Some(integer) = Integer::from_value(value) {
        return Ok(JsonValue::Number(JsonNumber::Int(integer.to_i128()?)));
    }
    if let Some(float) = Float::from_value(value) {
        return Ok(JsonValue::Number(JsonNumber::Float(float.to_f64())));
    }
    if let Some(array) = RArray::from_value(value) {
        let mut items = Vec::with_capacity(array.len());
        for index in 0..array.len() {
            items.push(ruby_to_json_value(ruby, array.entry(index as isize)?)?);
        }
        return Ok(JsonValue::Array(items));
    }
    if let Some(hash) = RHash::from_value(value) {
        let mut entries = Vec::with_capacity(hash.len());
        hash.foreach(|key: Value, val: Value| {
            entries.push((value_to_string(ruby, key)?, ruby_to_json_value(ruby, val)?));
            Ok(ForEach::Continue)
        })?;
        return Ok(JsonValue::Object(entries));
    }
    Ok(JsonValue::String(value_to_string(ruby, value)?))
}

fn option_argument_error(ruby: &Ruby, message: String) -> Error {
    Error::new(ruby.exception_arg_error(), message)
}

fn option_string(ruby: &Ruby, key: &str, value: &JsonValue) -> Result<String, Error> {
    match value {
        JsonValue::String(text) => Ok(text.clone()),
        _ => Err(option_argument_error(
            ruby,
            format!("semantic option {key:?} must be a string"),
        )),
    }
}

fn option_bool(ruby: &Ruby, key: &str, value: &JsonValue) -> Result<bool, Error> {
    match value {
        JsonValue::Bool(flag) => Ok(*flag),
        _ => Err(option_argument_error(
            ruby,
            format!("semantic option {key:?} must be true or false"),
        )),
    }
}

fn option_f64(ruby: &Ruby, key: &str, value: &JsonValue) -> Result<f64, Error> {
    match value {
        JsonValue::Number(number) => Ok(number.as_f64()),
        _ => Err(option_argument_error(
            ruby,
            format!("semantic option {key:?} must be a number"),
        )),
    }
}

fn option_usize(ruby: &Ruby, key: &str, value: &JsonValue) -> Result<usize, Error> {
    match value {
        JsonValue::Number(JsonNumber::Int(number)) if *number >= 0 => {
            usize::try_from(*number).map_err(|_| {
                option_argument_error(ruby, format!("semantic option {key:?} is out of range"))
            })
        }
        _ => Err(option_argument_error(
            ruby,
            format!("semantic option {key:?} must be a non-negative integer"),
        )),
    }
}

fn option_match_by(ruby: &Ruby, value: &JsonValue, format: Format) -> Result<MatchBy, Error> {
    match value {
        JsonValue::String(spec) => Ok(MatchBy::parse(format, spec)),
        JsonValue::Object(members) if members.len() == 1 => {
            let (tag, raw) = &members[0];
            let name = option_string(ruby, tag, raw)?;
            match tag.as_str() {
                "attribute" => Ok(MatchBy::attribute(name)),
                "key" => Ok(MatchBy::key(name)),
                other => Err(option_argument_error(
                    ruby,
                    format!(
                        "semantic option \"match_by\" object must name \"attribute\" or \"key\", got {other:?}"
                    ),
                )),
            }
        }
        _ => Err(option_argument_error(
            ruby,
            "semantic option \"match_by\" must be a string or a one-key {\"attribute\"|\"key\" => name} object"
                .to_string(),
        )),
    }
}

fn semantic_options_from_json(
    ruby: &Ruby,
    value: &JsonValue,
    format: Format,
) -> Result<SemanticDiffOptions, Error> {
    let JsonValue::Object(entries) = value else {
        return Err(option_argument_error(
            ruby,
            "semantic options must be a Hash or a JSON object".to_string(),
        ));
    };
    let mut options = SemanticDiffOptions::default();
    for (key, raw) in entries {
        match key.as_str() {
            "profile" => {
                let name = option_string(ruby, key, raw)?;
                options.profile = parse_profile_name(ruby, &name, format)?;
            }
            "similarity_threshold" => {
                options.similarity_threshold = option_f64(ruby, key, raw)?;
            }
            "hash_matching" => options.hash_matching = option_bool(ruby, key, raw)?,
            "similarity_matching" => options.similarity_matching = option_bool(ruby, key, raw)?,
            "propagation" => options.propagation = option_bool(ruby, key, raw)?,
            "match_by" => options.match_by = Some(option_match_by(ruby, raw, format)?),
            "rename_detection" => options.rename_detection = option_bool(ruby, key, raw)?,
            "rename_threshold" => options.rename_threshold = option_f64(ruby, key, raw)?,
            "move_matching" => options.move_matching = option_bool(ruby, key, raw)?,
            "max_node_count" => options.max_node_count = option_usize(ruby, key, raw)?,
            other => {
                return Err(option_argument_error(
                    ruby,
                    format!("unknown semantic option {other:?}"),
                ));
            }
        }
    }
    Ok(options)
}

/// Parses semantic diff options from a Ruby Hash or a JSON object string;
/// `nil` yields the defaults.
fn parse_semantic_options(
    ruby: &Ruby,
    value: Value,
    format: Format,
) -> Result<SemanticDiffOptions, Error> {
    if value.is_nil() {
        return Ok(SemanticDiffOptions::default());
    }
    if RString::from_value(value).is_some() {
        let text = value_to_string(ruby, value)?;
        let parsed = canon_rs::parse_json(&text).map_err(|error| {
            option_argument_error(ruby, format!("invalid semantic options JSON: {error}"))
        })?;
        return semantic_options_from_json(ruby, &parsed, format);
    }
    let parsed = ruby_to_json_value(ruby, value)?;
    semantic_options_from_json(ruby, &parsed, format)
}

fn optional_patch_value_to_ruby(
    ruby: &Ruby,
    value: &Option<PatchValue>,
) -> Result<Value, Error> {
    match value {
        Some(value) => patch_value_to_ruby(ruby, value),
        None => Ok(ruby.qnil().as_value()),
    }
}

fn conflict_to_ruby(ruby: &Ruby, conflict: &Conflict) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("path"), ruby.str_new(&conflict.path))?;
    hash.aset(
        ruby.to_symbol("base"),
        optional_patch_value_to_ruby(ruby, &conflict.base)?,
    )?;
    hash.aset(
        ruby.to_symbol("ours"),
        optional_patch_value_to_ruby(ruby, &conflict.ours)?,
    )?;
    hash.aset(
        ruby.to_symbol("theirs"),
        optional_patch_value_to_ruby(ruby, &conflict.theirs)?,
    )?;
    hash.aset(
        ruby.to_symbol("reason"),
        ruby.to_symbol(conflict.reason.as_str()),
    )?;
    Ok(hash)
}

fn merge_result_to_ruby(ruby: &Ruby, result: &MergeResult) -> Result<RHash, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.to_symbol("merged"), ruby.str_new(&result.merged))?;
    hash.aset(ruby.to_symbol("clean"), result.clean)?;
    let conflicts = ruby.ary_new_capa(result.conflicts.len());
    for conflict in &result.conflicts {
        conflicts.push(conflict_to_ruby(ruby, conflict)?)?;
    }
    hash.aset(ruby.to_symbol("conflicts"), conflicts)?;
    Ok(hash)
}

/// The wasm-face `cbor_diff` JSON shape decoded into Ruby objects:
/// `{"equivalent" => bool, "differences" => [{"path", "kind", "message",
/// "value_a", "value_b"}]}` with String keys (the `JSON.parse` shape).
fn cbor_diff_to_ruby(ruby: &Ruby, result: &CborDiffResult) -> Result<Value, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.str_new("equivalent"), result.equivalent)?;
    let differences = ruby.ary_new_capa(result.differences.len());
    for difference in &result.differences {
        let entry = ruby.hash_new();
        entry.aset(ruby.str_new("path"), ruby.str_new(&difference.path))?;
        entry.aset(
            ruby.str_new("kind"),
            ruby.str_new(difference.kind.as_str()),
        )?;
        entry.aset(ruby.str_new("message"), ruby.str_new(&difference.message))?;
        let value_a: Value = match &difference.value_a {
            Some(value) => ruby.str_new(value).as_value(),
            None => ruby.qnil().as_value(),
        };
        entry.aset(ruby.str_new("value_a"), value_a)?;
        let value_b: Value = match &difference.value_b {
            Some(value) => ruby.str_new(value).as_value(),
            None => ruby.qnil().as_value(),
        };
        entry.aset(ruby.str_new("value_b"), value_b)?;
        differences.push(entry)?;
    }
    hash.aset(ruby.str_new("differences"), differences)?;
    Ok(hash.as_value())
}

/// The wasm-face `rdfc_diff` JSON shape decoded into Ruby objects:
/// `{"equivalent" => bool, "differences" => [{"graph", "kind",
/// "message", "statement"}]}` with String keys (the `JSON.parse` shape).
fn rdfc_diff_to_ruby(ruby: &Ruby, result: &RdfcDiffResult) -> Result<Value, Error> {
    let hash = ruby.hash_new();
    hash.aset(ruby.str_new("equivalent"), result.equivalent)?;
    let differences = ruby.ary_new_capa(result.differences.len());
    for difference in &result.differences {
        let entry = ruby.hash_new();
        entry.aset(ruby.str_new("graph"), ruby.str_new(&difference.graph))?;
        entry.aset(
            ruby.str_new("kind"),
            ruby.str_new(difference.kind.as_str()),
        )?;
        entry.aset(ruby.str_new("message"), ruby.str_new(&difference.message))?;
        entry.aset(
            ruby.str_new("statement"),
            ruby.str_new(&difference.statement),
        )?;
        differences.push(entry)?;
    }
    hash.aset(ruby.str_new("differences"), differences)?;
    Ok(hash.as_value())
}

fn version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

fn available() -> bool {
    true
}

fn native_canonical_form(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value, Value), (), (), (), RHash, ()>(args)?;
    let (format, content) = args.required;
    let kw = get_kwargs::<_, (), (Option<bool>,), ()>(args.keywords, &[], &["with_comments"])?;
    let (with_comments,) = kw.optional;
    let format = parse_format(ruby, format)?;
    let content = value_to_string(ruby, content)?;
    let options = CanonicalizeOptions {
        with_comments: with_comments.unwrap_or(false),
    };
    canon_rs::canonical_form_with(format, &content, &options)
        .map_err(|error| canon_error(ruby, error))
}

fn native_canonical_bytes(ruby: &Ruby, args: &[Value]) -> Result<RString, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (format, content) = args.required;
    let format = parse_format(ruby, format)?;
    let content = value_to_string(ruby, content)?;
    let bytes =
        canon_rs::canonical_bytes(format, &content).map_err(|error| canon_error(ruby, error))?;
    Ok(ruby.str_from_slice(&bytes))
}

fn native_canonical_digest(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (format, content) = args.required;
    let format = parse_format(ruby, format)?;
    let content = value_to_string(ruby, content)?;
    canon_rs::canonical_digest(format, &content).map_err(|error| canon_error(ruby, error))
}

fn native_ruby_canonical_form(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (format, content) = args.required;
    let format = parse_format(ruby, format)?;
    let content = value_to_string(ruby, content)?;
    canon_rs::ruby_canonical_form(format, &content).map_err(|error| canon_error(ruby, error))
}

fn native_ruby_canonical_digest(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (format, content) = args.required;
    let format = parse_format(ruby, format)?;
    let content = value_to_string(ruby, content)?;
    canon_rs::ruby_canonical_digest(format, &content).map_err(|error| canon_error(ruby, error))
}

fn native_jcs_canonicalize(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value,), (), (), (), (), ()>(args)?;
    let (content,) = args.required;
    let content = value_to_string(ruby, content)?;
    canon_rs::jcs_canonicalize(&content).map_err(|error| canon_error(ruby, error))
}

fn native_equivalent(ruby: &Ruby, args: &[Value]) -> Result<bool, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), RHash, ()>(args)?;
    let (format, first, second) = args.required;
    let kw = get_kwargs::<_, (), (Option<Value>,), ()>(args.keywords, &[], &["profile"])?;
    let (profile,) = kw.optional;
    let format = parse_format(ruby, format)?;
    let profile = parse_profile(ruby, profile, format)?;
    let first = value_to_string(ruby, first)?;
    let second = value_to_string(ruby, second)?;
    canon_rs::equivalent_with_profile(format, &first, &second, profile)
        .map_err(|error| canon_error(ruby, error))
}

fn native_diff(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), RHash, ()>(args)?;
    let (format, first, second) = args.required;
    let kw = get_kwargs::<_, (), (Option<Value>,), ()>(args.keywords, &[], &["profile"])?;
    let (profile,) = kw.optional;
    let format = parse_format(ruby, format)?;
    let profile = parse_profile(ruby, profile, format)?;
    let first = value_to_string(ruby, first)?;
    let second = value_to_string(ruby, second)?;
    let result = canon_rs::diff_with_profile(format, &first, &second, profile)
        .map_err(|error| canon_error(ruby, error))?;
    comparison_result_to_ruby(ruby, &result)
}

fn native_semantic_diff(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), RHash, ()>(args)?;
    let (format, first, second) = args.required;
    let kw = get_kwargs::<_, (), (Option<Value>,), ()>(args.keywords, &[], &["profile"])?;
    let (profile,) = kw.optional;
    let format = parse_format(ruby, format)?;
    let profile = parse_profile(ruby, profile, format)?;
    let first = value_to_string(ruby, first)?;
    let second = value_to_string(ruby, second)?;
    let options = SemanticDiffOptions {
        profile,
        ..SemanticDiffOptions::default()
    };
    let result = canon_rs::semantic_diff_with_options(format, &first, &second, &options)
        .map_err(|error| canon_error(ruby, error))?;
    json_value_to_ruby(ruby, &result.to_json_value())
}

fn native_semantic_diff_options(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(Value, Value, Value, Value), (), (), (), (), ()>(args)?;
    let (format, first, second, options) = args.required;
    let format = parse_format(ruby, format)?;
    let options = parse_semantic_options(ruby, options, format)?;
    let first = value_to_string(ruby, first)?;
    let second = value_to_string(ruby, second)?;
    let result = canon_rs::semantic_diff_with_options(format, &first, &second, &options)
        .map_err(|error| canon_error(ruby, error))?;
    json_value_to_ruby(ruby, &result.to_json_value())
}

fn native_semantic_equivalent(ruby: &Ruby, args: &[Value]) -> Result<bool, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), RHash, ()>(args)?;
    let (format, first, second) = args.required;
    let kw = get_kwargs::<_, (), (Option<Value>,), ()>(args.keywords, &[], &["profile"])?;
    let (profile,) = kw.optional;
    let format = parse_format(ruby, format)?;
    let profile = parse_profile(ruby, profile, format)?;
    let first = value_to_string(ruby, first)?;
    let second = value_to_string(ruby, second)?;
    let options = SemanticDiffOptions {
        profile,
        ..SemanticDiffOptions::default()
    };
    canon_rs::semantic_equivalent_with_options(format, &first, &second, &options)
        .map_err(|error| canon_error(ruby, error))
}

fn native_patch_generate(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), (), ()>(args)?;
    let (format, first, second) = args.required;
    let format = parse_format(ruby, format)?;
    let first = value_to_string(ruby, first)?;
    let second = value_to_string(ruby, second)?;
    let generated = canon_rs::patch::generate(&first, &second, format)
        .map_err(|error| canon_error(ruby, error))?;
    match generated {
        GeneratedPatch::Operations(operations) => {
            let array = ruby.ary_new_capa(operations.len());
            for operation in &operations {
                array.push(json_value_to_ruby(ruby, &operation.to_json_value())?)?;
            }
            Ok(array.as_value())
        }
        GeneratedPatch::Xml(document) => Ok(ruby.str_new(&document).as_value()),
    }
}

fn native_patch_apply(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), (), ()>(args)?;
    let (format, target, patch) = args.required;
    let format = parse_format(ruby, format)?;
    let target = value_to_string(ruby, target)?;
    let patch = value_to_string(ruby, patch)?;
    canon_rs::patch::apply(&target, &patch, format).map_err(|error| canon_error(ruby, error))
}

fn native_merge_patch(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), (), ()>(args)?;
    let (format, target, patch) = args.required;
    let format = parse_format(ruby, format)?;
    let target = value_to_string(ruby, target)?;
    let patch = value_to_string(ruby, patch)?;
    canon_rs::patch::merge_patch(&target, &patch, format).map_err(|error| canon_error(ruby, error))
}

fn native_merge_patch_generate(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(Value, Value, Value), (), (), (), (), ()>(args)?;
    let (format, first, second) = args.required;
    let format = parse_format(ruby, format)?;
    let first = value_to_string(ruby, first)?;
    let second = value_to_string(ruby, second)?;
    let patch = canon_rs::patch::merge_generate(&first, &second, format)
        .map_err(|error| canon_error(ruby, error))?;
    patch_value_to_ruby(ruby, &patch)
}

fn native_merge(ruby: &Ruby, args: &[Value]) -> Result<RHash, Error> {
    let args = scan_args::<(Value, Value, Value, Value), (), (), (), (), ()>(args)?;
    let (format, base, ours, theirs) = args.required;
    let format = parse_format(ruby, format)?;
    let base = value_to_string(ruby, base)?;
    let ours = value_to_string(ruby, ours)?;
    let theirs = value_to_string(ruby, theirs)?;
    let result = canon_rs::merge::merge(format, &base, &ours, &theirs)
        .map_err(|error| canon_error(ruby, error))?;
    merge_result_to_ruby(ruby, &result)
}

fn native_cbor_canonical_form(ruby: &Ruby, args: &[Value]) -> Result<RString, Error> {
    let args = scan_args::<(Value,), (), (), (), (), ()>(args)?;
    let (input,) = args.required;
    let bytes = bytes_argument(ruby, input)?;
    let canonical =
        canon_rs::cbor_canonical_form(&bytes).map_err(|error| canon_error(ruby, error))?;
    Ok(ruby.str_from_slice(&canonical))
}

fn native_cbor_canonical_digest(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value,), (), (), (), (), ()>(args)?;
    let (input,) = args.required;
    let bytes = bytes_argument(ruby, input)?;
    canon_rs::cbor_canonical_digest(&bytes).map_err(|error| canon_error(ruby, error))
}

fn native_cbor_equivalent(ruby: &Ruby, args: &[Value]) -> Result<bool, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (first, second) = args.required;
    let first = bytes_argument(ruby, first)?;
    let second = bytes_argument(ruby, second)?;
    canon_rs::cbor_equivalent(&first, &second).map_err(|error| canon_error(ruby, error))
}

fn native_cbor_diff(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (first, second) = args.required;
    let first = bytes_argument(ruby, first)?;
    let second = bytes_argument(ruby, second)?;
    let result = canon_rs::cbor_diff(&first, &second).map_err(|error| canon_error(ruby, error))?;
    cbor_diff_to_ruby(ruby, &result)
}

fn native_rdfc_canonicalize(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value,), (), (), (), (), ()>(args)?;
    let (input,) = args.required;
    let input = value_to_string(ruby, input)?;
    canon_rs::rdfc_canonicalize(&input).map_err(|error| canon_error(ruby, error))
}

fn native_rdfc_canonical_digest(ruby: &Ruby, args: &[Value]) -> Result<String, Error> {
    let args = scan_args::<(Value,), (), (), (), (), ()>(args)?;
    let (input,) = args.required;
    let input = value_to_string(ruby, input)?;
    canon_rs::rdfc_canonical_digest(&input).map_err(|error| canon_error(ruby, error))
}

fn native_rdfc_equivalent(ruby: &Ruby, args: &[Value]) -> Result<bool, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (first, second) = args.required;
    let first = value_to_string(ruby, first)?;
    let second = value_to_string(ruby, second)?;
    canon_rs::rdfc_equivalent(&first, &second).map_err(|error| canon_error(ruby, error))
}

fn native_rdfc_diff(ruby: &Ruby, args: &[Value]) -> Result<Value, Error> {
    let args = scan_args::<(Value, Value), (), (), (), (), ()>(args)?;
    let (first, second) = args.required;
    let first = value_to_string(ruby, first)?;
    let second = value_to_string(ruby, second)?;
    let result = canon_rs::rdfc_diff(&first, &second).map_err(|error| canon_error(ruby, error))?;
    rdfc_diff_to_ruby(ruby, &result)
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    // The extension holds no global mutable state: every call is a pure
    // function over its arguments, so worker Ractors may call it freely.
    unsafe { rb_ext_ractor_safe(true) };

    let canon = ruby.define_module("Canon")?;
    let native = canon.define_module("Native")?;

    native.define_module_function("version", function!(version, 0))?;
    native.define_module_function("available?", function!(available, 0))?;
    native.define_module_function("canonical_form", function!(native_canonical_form, -1))?;
    native.define_module_function("canonical_bytes", function!(native_canonical_bytes, -1))?;
    native.define_module_function("canonical_digest", function!(native_canonical_digest, -1))?;
    native.define_module_function(
        "ruby_canonical_form",
        function!(native_ruby_canonical_form, -1),
    )?;
    native.define_module_function(
        "ruby_canonical_digest",
        function!(native_ruby_canonical_digest, -1),
    )?;
    native.define_module_function("jcs_canonicalize", function!(native_jcs_canonicalize, -1))?;
    native.define_module_function("equivalent", function!(native_equivalent, -1))?;
    native.define_module_function("diff", function!(native_diff, -1))?;
    native.define_module_function("semantic_diff", function!(native_semantic_diff, -1))?;
    native.define_module_function(
        "semantic_diff_options",
        function!(native_semantic_diff_options, -1),
    )?;
    native.define_module_function(
        "semantic_equivalent",
        function!(native_semantic_equivalent, -1),
    )?;
    native.define_module_function("patch_generate", function!(native_patch_generate, -1))?;
    native.define_module_function("patch_apply", function!(native_patch_apply, -1))?;
    native.define_module_function("merge_patch", function!(native_merge_patch, -1))?;
    native.define_module_function(
        "merge_patch_generate",
        function!(native_merge_patch_generate, -1),
    )?;
    native.define_module_function("merge", function!(native_merge, -1))?;
    native.define_module_function(
        "cbor_canonical_form",
        function!(native_cbor_canonical_form, -1),
    )?;
    native.define_module_function(
        "cbor_canonical_digest",
        function!(native_cbor_canonical_digest, -1),
    )?;
    native.define_module_function("cbor_equivalent", function!(native_cbor_equivalent, -1))?;
    native.define_module_function("cbor_diff", function!(native_cbor_diff, -1))?;
    native.define_module_function("rdfc_canonicalize", function!(native_rdfc_canonicalize, -1))?;
    native.define_module_function(
        "rdfc_canonical_digest",
        function!(native_rdfc_canonical_digest, -1),
    )?;
    native.define_module_function("rdfc_equivalent", function!(native_rdfc_equivalent, -1))?;
    native.define_module_function("rdfc_diff", function!(native_rdfc_diff, -1))?;

    Ok(())
}
