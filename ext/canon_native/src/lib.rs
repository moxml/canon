//! magnus 0.9.5 native Rust engine behind the Canon Ruby API.
//!
//! The processing model is `canon-rs` (the Rust runtime of the canon
//! contract): canonical forms (inclusive C14N 1.1, RFC 8785 JCS, YAML,
//! HTML), canonical digests, equivalence and structured differences.
//! Every function is stateless — arguments in, Ruby values out — so the
//! extension holds no global mutable state and independent calls are
//! safe from worker Ractors.

use magnus::{
    function, kwargs,
    prelude::*,
    scan_args::{get_kwargs, scan_args},
    Error, ExceptionClass, RHash, RString, Ruby, Value,
};

use canon_rs::{
    CanonicalizeOptions, ComparisonResult, DiffCode, DiffValue, Difference, Error as CanonRsError,
    Format, Profile,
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
        other => Error::new(exception_class(ruby, "Canon::Error"), other.to_string()),
    }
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

fn parse_profile(ruby: &Ruby, value: Option<Value>, format: Format) -> Result<Profile, Error> {
    let Some(value) = value else {
        return Ok(Profile::Default);
    };
    let name = value_to_string(ruby, value)?
        .to_ascii_lowercase()
        .replace('-', "_");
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

    Ok(())
}
