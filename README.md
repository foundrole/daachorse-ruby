# daachorse

Fast multi-pattern string search for Ruby, backed by
[daachorse](https://github.com/daac-tools/daachorse), a compact double-array
Aho-Corasick automaton written in Rust.

- Hundreds of thousands of patterns in a few tens of megabytes.
- Standard, leftmost-longest and leftmost-first match semantics.
- Optional ASCII case-insensitive matching.
- `dump` / `load` so a built automaton can be saved to a file or shared
  between processes and loaded in milliseconds instead of rebuilt.
- Precompiled native gems for Linux (glibc and musl, x86_64 and aarch64) and
  macOS (x86_64 and arm64), Ruby 3.3 to 4.0. Other platforms compile from
  source and need a Rust toolchain.

Maintained by [FoundRole](https://www.foundrole.com), where it finds skill names
in job postings.

## Installation

```sh
bundle add daachorse
```

## Usage

```ruby
require "daachorse"

automaton = Daachorse::Automaton.new(%w[he she his hers], match_kind: :leftmost_longest)

automaton.find_all("ushers")      # => [[1, 4, 1]]
automaton.find_all_flat("ushers") # => [1, 4, 1]
automaton.match?("this")          # => true

automaton.each_match("she said his") do |start, finish, value|
  # start/finish are byte offsets, value is the pattern's index
end
```

### Values and offsets

The value reported for a match is the index of the pattern in the array given
to `Automaton.new`. If the same pattern appears more than once, the first
index wins. Patterns must be non-empty strings; an empty pattern raises
`ArgumentError`.

Patterns and texts are compared as raw bytes, whatever their encoding. Every
offset is a byte offset, so use `String#byteslice` to extract a match:

```ruby
text = "привет, мир"
start, finish, = Daachorse::Automaton.new(["мир"]).find_all(text).first
text.byteslice(start, finish - start) # => "мир"
```

### Match kinds

| `match_kind:`       | Reports                                                                                                           |
|---------------------|-------------------------------------------------------------------------------------------------------------------|
| `:standard` (default) | Non-overlapping matches in standard Aho-Corasick order: the match that ends first, then the search continues after it. |
| `:leftmost_longest` | The match that starts leftmost; among those, the longest pattern.                                                 |
| `:leftmost_first`   | The match that starts leftmost; among those, the pattern that comes first in the array.                           |

```ruby
patterns = %w[ab a abcd]
Daachorse::Automaton.new(patterns).find_all("abcd")                              # => [[0, 1, 1]]
Daachorse::Automaton.new(patterns, match_kind: :leftmost_longest).find_all("abcd") # => [[0, 4, 2]]
Daachorse::Automaton.new(patterns, match_kind: :leftmost_first).find_all("abcd")   # => [[0, 2, 0]]
```

Only `:standard` automata can report every occurrence, overlaps included:

```ruby
Daachorse::Automaton.new(patterns).find_overlapping("abcd")
# => [[0, 1, 1], [0, 2, 0], [0, 4, 2]]
```

Calling `each_overlapping` or `find_overlapping` on a leftmost automaton raises
`Daachorse::Error`.

### Case-insensitive matching

```ruby
automaton = Daachorse::Automaton.new(%w[ruby], ascii_case_insensitive: true)
automaton.find_all("Ruby RUBY ruby") # => [[0, 4, 0], [5, 9, 0], [10, 14, 0]]
```

Only the ASCII letters `A`–`Z` are folded. Other bytes, including every byte of
a multi-byte UTF-8 character, are compared exactly, so offsets stay valid for
the original text and `"É"` does not match `"é"`.

### Methods

| Method                        | Returns                                                                 |
|-------------------------------|-------------------------------------------------------------------------|
| `each_match(text) { \|start, finish, value\| }` | `self`; an `Enumerator` without a block. No array is allocated per match. |
| `find_all(text)`              | `[[start, finish, value], ...]`                                         |
| `find_all_flat(text)`         | `[start, finish, value, start, finish, value, ...]`                     |
| `match?(text)`                | `true` if any pattern occurs                                            |
| `each_overlapping(text)`, `find_overlapping(text)` | every occurrence (`:standard` only)                        |
| `dump`                        | binary `String`                                                         |
| `Automaton.load(bytes)`       | a new `Automaton`                                                       |
| `match_kind`, `ascii_case_insensitive?` | the build options                                             |
| `heap_bytes`                  | bytes of heap memory held by the automaton                              |
| `num_states`                  | number of automaton states                                              |

## Serialization

```ruby
File.binwrite("patterns.daac", automaton.dump)
automaton = Daachorse::Automaton.load(File.binread("patterns.daac"))
```

A dump is an 8-byte header followed by daachorse's own serialization:

| Bytes | Content                                                              |
|-------|----------------------------------------------------------------------|
| 0–3   | magic `DAAC`                                                         |
| 4     | dump format version, currently `1`                                   |
| 5     | flags; bit 0 set means ASCII case-insensitive                        |
| 6     | match kind: 0 standard, 1 leftmost-longest, 2 leftmost-first         |
| 7     | reserved, always 0                                                   |
| 8–    | `DoubleArrayAhoCorasick::serialize` output of the bundled daachorse  |

`load` rejects a wrong magic, an unknown format version, unknown flags, an
unknown or inconsistent match kind, truncated data and trailing bytes with
`Daachorse::FormatError`. The automaton itself is read with daachorse's
checked `deserialize`, which guarantees memory safety for any input. It does
not prove that the data is a well-formed automaton: crafted bytes can still
produce wrong matches or a search that never ends. Load only dumps you
produced yourself.

The format version is bumped whenever the header or the bundled daachorse
serialization changes, so a dump written by one version of this gem can be
loaded by any version that reports the same format version.

## Threads and the GVL

`Automaton.new` copies the patterns and then builds the automaton with the GVL
released, so other Ruby threads keep running during a long build.
`find_all`, `find_all_flat` and `find_overlapping` copy texts of 16 KiB or more
and search the copy with the GVL released. Shorter texts are searched in
place, because releasing the GVL costs more than the search.

`each_match` and `each_overlapping` keep the GVL, since they call the block for
every match. They search a private copy of the text, so a block may safely
modify the string it is iterating over.

An automaton is immutable after it is built and can be shared between threads.

## Benchmarks

Measured by the author on an Apple M1 Max, macOS, Ruby 3.4.9, release build of
this gem, with 200,000 random ASCII patterns of 4 to 16 characters drawn from
`a`–`z`, space, `-` and `.` (2.0 MB of pattern text), `:leftmost_longest`:

| Measurement                         | Value       |
|-------------------------------------|-------------|
| Build                               | 0.45 s      |
| `heap_bytes`                        | 18.5 MB     |
| States                              | 1,402,017   |
| Dump size                           | 18.5 MB     |
| `dump`                              | 9 ms        |
| `load` (best of 5)                  | 7 ms        |
| Process RSS growth after `load` only | 18.6 MB    |
| `find_all` over 1 MB of random text | 25 ms       |

Building needs far more memory than the finished automaton (the process RSS
grew by about 190 MB during the build above), which is one reason to build
once and `load` the dump everywhere else.

## Development

```sh
bundle install
bundle exec rake compile test
cargo fmt --all -- --check
cargo clippy --all-targets -- -D warnings
```

## License

Licensed under either of

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE))
- MIT license ([LICENSE-MIT](LICENSE-MIT))

at your option, the same terms as daachorse itself.
