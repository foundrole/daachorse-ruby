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
text = "café menu"
start, finish, = Daachorse::Automaton.new(["menu"]).find_all(text).first
[start, finish]                       # => [6, 10], although "menu" is the 6th to 9th character
text.byteslice(start, finish - start) # => "menu"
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

Compared with [ahocorasick-rust](https://rubygems.org/gems/ahocorasick-rust)
2.4.0, which wraps the Rust `aho-corasick` crate. Both use
`:leftmost_longest` and find the same matches.

Setup: Apple M1 Max, macOS, Ruby 3.4.9, daachorse 0.1.0. Patterns are random
lowercase words of 4 to 16 letters. The text is 1 MB of random words, and every
tenth word is one of the patterns. Times are the best of 5 runs. Memory is the
growth of the process RSS, each measured in a fresh process.

### 200,000 patterns

| Measurement | daachorse | ahocorasick-rust |
|---|---:|---:|
| Memory held by the automaton | **36.9 MB** | 81.5 MB |
| Search 1 MB, all 25,804 matches with offsets | **18.2 ms** | 45.0 ms |
| Build | **425 ms** | 548 ms |
| Memory peak while building | 200 MB | **81.5 MB** |
| Save to bytes / dump size | **yes**, 19.1 MB | no |
| Load a saved automaton | **8.1 ms** | not possible, rebuild instead |

### By number of patterns

| Patterns | Memory held, MB<br>daachorse / ahocorasick-rust | Search 1 MB, ms<br>daachorse / ahocorasick-rust | Build, ms<br>daachorse / ahocorasick-rust | Load, ms<br>daachorse |
|---:|---:|---:|---:|---:|
| 1,000 | 0.5 / 1.3 | 6.9 / 11.2 | 3.9 / 2.5 | 0.1 |
| 10,000 | 2.5 / 6.8 | 8.6 / 14.7 | 13.0 / 10.2 | 0.4 |
| 100,000 | 19.1 / 48.0 | 10.2 / 32.1 | 171 / 172 | 4.0 |
| 200,000 | 36.9 / 81.5 | 18.2 / 45.0 | 425 / 548 | 8.1 |

What this means:

- With many patterns, daachorse holds about 2.2 times less memory and searches
  2.5 to 3 times faster.
- Building needs more memory than the finished automaton: 200 MB at the peak
  for 200,000 patterns. Build once, `dump`, and `load` the bytes in every other
  process. A load takes milliseconds and holds only the 36.9 MB.
- With a thousand patterns or fewer, both are fast enough that the choice does
  not matter.

The search columns compare `find_all` with `lookup_with_positions`, the call in
each gem that returns every match with its offsets. Reproduce with:

```sh
bundle install
bundle exec rake compile
bundle exec ruby -Ilib bench/compare.rb
```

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
