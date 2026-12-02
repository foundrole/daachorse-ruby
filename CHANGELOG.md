# Changelog

All notable changes to this project are documented in this file. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the
project uses [Semantic Versioning](https://semver.org/).

## [0.1.0] - Unreleased

### Added

- `Daachorse::Automaton` binding daachorse 5.1.0 with the `:standard`,
  `:leftmost_longest` and `:leftmost_first` match kinds.
- ASCII case-insensitive matching that keeps byte offsets valid for the
  original text.
- Search methods: `each_match`, `find_all`, `find_all_flat`, `match?`, and for
  `:standard` automata `each_overlapping` and `find_overlapping`.
- `dump` / `Automaton.load` with a versioned header (dump format version 1).
- `heap_bytes` and `num_states`.
- The GVL is released while an automaton is built and while long texts are
  searched by `find_all`, `find_all_flat` and `find_overlapping`.
- Precompiled native gems for x86_64/aarch64 Linux (glibc and musl) and
  x86_64/arm64 macOS, Ruby 3.3 to 4.0.

[0.1.0]: https://github.com/foundrole/daachorse-ruby/releases/tag/v0.1.0
