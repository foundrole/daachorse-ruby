//! Ruby bindings for the [daachorse](https://crates.io/crates/daachorse) double-array
//! Aho-Corasick automaton.

use std::borrow::Cow;
use std::collections::HashSet;
use std::ffi::c_void;
use std::panic::{self, AssertUnwindSafe};

use daachorse::{DoubleArrayAhoCorasick, DoubleArrayAhoCorasickBuilder, MatchKind};
use magnus::{
    function, method, prelude::*, value::Lazy, Error, ExceptionClass, RArray, RModule, RString,
    Ruby,
};

/// Magic bytes at the start of every dump.
const MAGIC: &[u8; 4] = b"DAAC";
/// Version of the dump layout. Bumped whenever the header or the bundled daachorse
/// serialization changes incompatibly.
const FORMAT_VERSION: u8 = 1;
const HEADER_LEN: usize = 8;
const FLAG_ASCII_CASE_INSENSITIVE: u8 = 0b0000_0001;
const KNOWN_FLAGS: u8 = FLAG_ASCII_CASE_INSENSITIVE;

/// Haystacks at least this long are searched with the GVL released.
const NOGVL_TEXT_BYTES: usize = 16 * 1024;

const U32_BYTES: usize = 4;
const STATE_BYTES: usize = 12;
const LEFTMOST_STATE_BYTES: usize = 8;
const FAIL_BYTES: usize = 4;
const OUTPUT_BYTES: usize = 12;

static ERROR: Lazy<ExceptionClass> = Lazy::new(|ruby| error_class(ruby, "Error"));
static FORMAT_ERROR: Lazy<ExceptionClass> = Lazy::new(|ruby| error_class(ruby, "FormatError"));

fn error_class(ruby: &Ruby, name: &str) -> ExceptionClass {
    ruby.class_object()
        .const_get::<_, RModule>("Daachorse")
        .and_then(|module| module.const_get(name))
        .expect("Daachorse error classes are defined before the extension is loaded")
}

fn error(ruby: &Ruby, message: impl Into<Cow<'static, str>>) -> Error {
    Error::new(ruby.get_inner(&ERROR), message)
}

fn format_error(ruby: &Ruby, message: impl Into<Cow<'static, str>>) -> Error {
    Error::new(ruby.get_inner(&FORMAT_ERROR), message)
}

fn match_kind_from_id(id: u8) -> Option<MatchKind> {
    match id {
        0 => Some(MatchKind::Standard),
        1 => Some(MatchKind::LeftmostLongest),
        2 => Some(MatchKind::LeftmostFirst),
        _ => None,
    }
}

fn match_kind_id(kind: MatchKind) -> u8 {
    match kind {
        MatchKind::Standard => 0,
        MatchKind::LeftmostLongest => 1,
        MatchKind::LeftmostFirst => 2,
    }
}

/// Runs `work` without holding the GVL. `work` must not touch any Ruby object.
fn without_gvl<F, R>(work: F) -> R
where
    F: FnOnce() -> R,
{
    struct Call<F, R> {
        work: Option<F>,
        result: Option<std::thread::Result<R>>,
    }

    unsafe extern "C" fn trampoline<F, R>(data: *mut c_void) -> *mut c_void
    where
        F: FnOnce() -> R,
    {
        let call = unsafe { &mut *(data as *mut Call<F, R>) };
        if let Some(work) = call.work.take() {
            call.result = Some(panic::catch_unwind(AssertUnwindSafe(work)));
        }
        std::ptr::null_mut()
    }

    let mut call = Call {
        work: Some(work),
        result: None,
    };
    unsafe {
        rb_sys::rb_thread_call_without_gvl(
            Some(trampoline::<F, R>),
            &mut call as *mut Call<F, R> as *mut c_void,
            None,
            std::ptr::null_mut(),
        );
    }
    match call.result {
        Some(Ok(value)) => value,
        Some(Err(payload)) => panic::resume_unwind(payload),
        None => unreachable!("the trampoline always runs"),
    }
}

/// Reads the match kind byte out of a daachorse 5.1 serialization that
/// `DoubleArrayAhoCorasick::deserialize` already accepted.
fn serialized_match_kind(body: &[u8]) -> Option<u8> {
    let mut offset = 0usize;
    for element_bytes in [STATE_BYTES, LEFTMOST_STATE_BYTES, FAIL_BYTES, OUTPUT_BYTES] {
        let len_bytes = body.get(offset..offset.checked_add(U32_BYTES)?)?;
        let len = u32::from_le_bytes(len_bytes.try_into().ok()?) as usize;
        offset = offset
            .checked_add(U32_BYTES)?
            .checked_add(len.checked_mul(element_bytes)?)?;
    }
    body.get(offset).copied()
}

#[derive(magnus::TypedData)]
#[magnus(class = "Daachorse::Automaton", free_immediately, size)]
struct Automaton {
    pma: DoubleArrayAhoCorasick<u32>,
    match_kind: MatchKind,
    ascii_case_insensitive: bool,
}

impl Automaton {
    fn build(
        ruby: &Ruby,
        patterns: RArray,
        kind_id: u8,
        ascii_case_insensitive: bool,
    ) -> Result<Self, Error> {
        let match_kind = match_kind_from_id(kind_id)
            .ok_or_else(|| Error::new(ruby.exception_arg_error(), "unknown match kind"))?;
        let mut entries: Vec<(Vec<u8>, u32)> = Vec::with_capacity(patterns.len());
        for (index, item) in patterns.into_iter().enumerate() {
            let pattern = RString::try_convert(item)?;
            let bytes = unsafe { pattern.as_slice() };
            if bytes.is_empty() {
                return Err(Error::new(
                    ruby.exception_arg_error(),
                    format!("empty pattern at index {index}"),
                ));
            }
            let value = u32::try_from(index)
                .map_err(|_| error(ruby, "too many patterns (limit is 2**32)"))?;
            let bytes = if ascii_case_insensitive {
                bytes.to_ascii_lowercase()
            } else {
                bytes.to_vec()
            };
            entries.push((bytes, value));
        }
        if entries.is_empty() {
            return Err(Error::new(
                ruby.exception_arg_error(),
                "at least one pattern is required",
            ));
        }

        let built = without_gvl(move || {
            let mut seen: HashSet<&[u8]> = HashSet::with_capacity(entries.len());
            let unique = entries
                .iter()
                .filter(|(bytes, _)| seen.insert(bytes.as_slice()))
                .map(|(bytes, value)| (bytes.as_slice(), *value));
            DoubleArrayAhoCorasickBuilder::new()
                .match_kind(match_kind)
                .build_with_values(unique)
                .map_err(|failure| failure.to_string())
        });
        let pma = built.map_err(|message| error(ruby, format!("build failed: {message}")))?;
        Ok(Self {
            pma,
            match_kind,
            ascii_case_insensitive,
        })
    }

    fn load(ruby: &Ruby, source: RString) -> Result<Self, Error> {
        let bytes = unsafe { source.as_slice() };
        if bytes.len() < HEADER_LEN || &bytes[..MAGIC.len()] != MAGIC {
            return Err(format_error(ruby, "not a daachorse automaton dump"));
        }
        let version = bytes[4];
        if version != FORMAT_VERSION {
            return Err(format_error(
                ruby,
                format!("unsupported dump format version {version} (expected {FORMAT_VERSION})"),
            ));
        }
        let flags = bytes[5];
        if flags & !KNOWN_FLAGS != 0 {
            return Err(format_error(ruby, format!("unknown flags {flags:#010b}")));
        }
        let kind_id = bytes[6];
        let match_kind = match_kind_from_id(kind_id)
            .ok_or_else(|| format_error(ruby, format!("unknown match kind {kind_id}")))?;
        if bytes[7] != 0 {
            return Err(format_error(ruby, "reserved header byte is not zero"));
        }
        let body = &bytes[HEADER_LEN..];
        let (pma, rest) = DoubleArrayAhoCorasick::<u32>::deserialize(body)
            .map_err(|failure| format_error(ruby, format!("invalid automaton: {failure}")))?;
        if !rest.is_empty() {
            return Err(format_error(ruby, "trailing bytes after the automaton"));
        }
        if serialized_match_kind(body) != Some(kind_id) {
            return Err(format_error(
                ruby,
                "match kind in the header does not match the automaton",
            ));
        }
        Ok(Self {
            pma,
            match_kind,
            ascii_case_insensitive: flags & FLAG_ASCII_CASE_INSENSITIVE != 0,
        })
    }

    fn dump(ruby: &Ruby, rb_self: &Self) -> RString {
        let body = rb_self.pma.serialize();
        let mut bytes = Vec::with_capacity(HEADER_LEN + body.len());
        bytes.extend_from_slice(MAGIC);
        bytes.push(FORMAT_VERSION);
        bytes.push(if rb_self.ascii_case_insensitive {
            FLAG_ASCII_CASE_INSENSITIVE
        } else {
            0
        });
        bytes.push(match_kind_id(rb_self.match_kind));
        bytes.push(0);
        bytes.extend_from_slice(&body);
        ruby.str_from_slice(&bytes)
    }

    fn haystack<'a>(&self, text: &'a [u8]) -> Cow<'a, [u8]> {
        if self.ascii_case_insensitive {
            Cow::Owned(text.to_ascii_lowercase())
        } else {
            Cow::Borrowed(text)
        }
    }

    fn try_each<E>(
        &self,
        haystack: &[u8],
        mut visit: impl FnMut(usize, usize, u32) -> Result<(), E>,
    ) -> Result<(), E> {
        if self.match_kind == MatchKind::Standard {
            for hit in self.pma.find_iter(haystack) {
                visit(hit.start(), hit.end(), hit.value())?;
            }
        } else {
            for hit in self.pma.leftmost_find_iter(haystack) {
                visit(hit.start(), hit.end(), hit.value())?;
            }
        }
        Ok(())
    }

    fn try_each_overlapping<E>(
        &self,
        haystack: &[u8],
        mut visit: impl FnMut(usize, usize, u32) -> Result<(), E>,
    ) -> Result<(), E> {
        for hit in self.pma.find_overlapping_iter(haystack) {
            visit(hit.start(), hit.end(), hit.value())?;
        }
        Ok(())
    }

    fn collect(&self, text: &[u8], overlapping: bool) -> Vec<(usize, usize, u32)> {
        let haystack = self.haystack(text);
        let mut hits = Vec::new();
        let push = |start, end, value| {
            hits.push((start, end, value));
            Ok::<(), ()>(())
        };
        let _ = if overlapping {
            self.try_each_overlapping(&haystack, push)
        } else {
            self.try_each(&haystack, push)
        };
        hits
    }

    /// Collects matches, releasing the GVL for long texts. The text is copied first
    /// so that no Ruby memory is read while other threads run.
    fn collect_from(&self, text: RString, overlapping: bool) -> Vec<(usize, usize, u32)> {
        let bytes = unsafe { text.as_slice() };
        if bytes.len() < NOGVL_TEXT_BYTES {
            return self.collect(bytes, overlapping);
        }
        let owned = bytes.to_vec();
        without_gvl(|| self.collect(&owned, overlapping))
    }

    fn require_standard(&self, ruby: &Ruby) -> Result<(), Error> {
        if self.match_kind == MatchKind::Standard {
            Ok(())
        } else {
            Err(error(
                ruby,
                "overlapping search requires match_kind: :standard",
            ))
        }
    }

    fn yield_matches(
        ruby: &Ruby,
        rb_self: &Self,
        text: RString,
        overlapping: bool,
    ) -> Result<(), Error> {
        let owned = unsafe { text.as_slice() }.to_vec();
        let haystack = rb_self.haystack(&owned);
        let visit = |start: usize, end: usize, value: u32| {
            ruby.yield_values::<_, magnus::Value>((start, end, value))
                .map(|_| ())
        };
        if overlapping {
            rb_self.try_each_overlapping(&haystack, visit)
        } else {
            rb_self.try_each(&haystack, visit)
        }
    }

    fn each_match(ruby: &Ruby, rb_self: &Self, text: RString) -> Result<(), Error> {
        Self::yield_matches(ruby, rb_self, text, false)
    }

    fn each_overlapping(ruby: &Ruby, rb_self: &Self, text: RString) -> Result<(), Error> {
        rb_self.require_standard(ruby)?;
        Self::yield_matches(ruby, rb_self, text, true)
    }

    fn nested(ruby: &Ruby, hits: Vec<(usize, usize, u32)>) -> RArray {
        let result = ruby.ary_new_capa(hits.len());
        for (start, end, value) in hits {
            let _ = result.push(ruby.ary_new_from_values(&[
                ruby.integer_from_u64(start as u64).as_value(),
                ruby.integer_from_u64(end as u64).as_value(),
                ruby.integer_from_u64(u64::from(value)).as_value(),
            ]));
        }
        result
    }

    fn find_all(ruby: &Ruby, rb_self: &Self, text: RString) -> RArray {
        Self::nested(ruby, rb_self.collect_from(text, false))
    }

    fn find_all_flat(ruby: &Ruby, rb_self: &Self, text: RString) -> RArray {
        let hits = rb_self.collect_from(text, false);
        let result = ruby.ary_new_capa(hits.len() * 3);
        for (start, end, value) in hits {
            let _ = result.push(start);
            let _ = result.push(end);
            let _ = result.push(value);
        }
        result
    }

    fn find_overlapping(ruby: &Ruby, rb_self: &Self, text: RString) -> Result<RArray, Error> {
        rb_self.require_standard(ruby)?;
        Ok(Self::nested(ruby, rb_self.collect_from(text, true)))
    }

    fn is_match(rb_self: &Self, text: RString) -> bool {
        let bytes = unsafe { text.as_slice() };
        let haystack = rb_self.haystack(bytes);
        rb_self
            .try_each(&haystack, |_, _, _| Err::<(), ()>(()))
            .is_err()
    }

    fn match_kind_id(rb_self: &Self) -> u8 {
        match_kind_id(rb_self.match_kind)
    }

    fn ascii_case_insensitive(rb_self: &Self) -> bool {
        rb_self.ascii_case_insensitive
    }

    fn heap_bytes(rb_self: &Self) -> usize {
        rb_self.pma.heap_bytes()
    }

    fn num_states(rb_self: &Self) -> usize {
        rb_self.pma.num_states()
    }
}

impl magnus::DataTypeFunctions for Automaton {
    fn size(&self) -> usize {
        std::mem::size_of::<Self>() + self.pma.heap_bytes()
    }
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let module = ruby.define_module("Daachorse")?;
    let class = module.define_class("Automaton", ruby.class_object())?;
    class.undef_default_alloc_func();
    class.define_singleton_method("_build", function!(Automaton::build, 3))?;
    class.define_singleton_method("_load", function!(Automaton::load, 1))?;
    class.define_method("dump", method!(Automaton::dump, 0))?;
    class.define_method("_each_match", method!(Automaton::each_match, 1))?;
    class.define_method("_each_overlapping", method!(Automaton::each_overlapping, 1))?;
    class.define_method("find_all", method!(Automaton::find_all, 1))?;
    class.define_method("find_all_flat", method!(Automaton::find_all_flat, 1))?;
    class.define_method("find_overlapping", method!(Automaton::find_overlapping, 1))?;
    class.define_method("match?", method!(Automaton::is_match, 1))?;
    class.define_method("_match_kind_id", method!(Automaton::match_kind_id, 0))?;
    class.define_method(
        "ascii_case_insensitive?",
        method!(Automaton::ascii_case_insensitive, 0),
    )?;
    class.define_method("heap_bytes", method!(Automaton::heap_bytes, 0))?;
    class.define_method("num_states", method!(Automaton::num_states, 0))?;
    Ok(())
}
