# frozen_string_literal: true

require_relative "lib/daachorse/version"

Gem::Specification.new do |spec|
  spec.name = "daachorse"
  spec.version = Daachorse::VERSION
  spec.authors = ["FoundRole"]
  spec.email = ["argus@foundrole.com"]

  spec.summary = "Fast multi-pattern search with a serializable double-array Aho-Corasick automaton"
  spec.description = "Ruby bindings for the daachorse Rust crate: compact double-array Aho-Corasick " \
                     "automata with standard, leftmost-longest and leftmost-first matching, ASCII " \
                     "case folding, and a dump/load format for sharing a built automaton between processes."
  spec.homepage = "https://github.com/foundrole/daachorse-ruby"
  spec.licenses = ["MIT", "Apache-2.0"]
  spec.required_ruby_version = ">= 3.2.0"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir[
    "lib/**/*.rb",
    "sig/**/*.rbs",
    "ext/**/*.{rb,rs,toml}",
    "Cargo.toml",
    "Cargo.lock",
    "README.md",
    "CHANGELOG.md",
    "LICENSE-MIT",
    "LICENSE-APACHE"
  ]
  spec.require_paths = ["lib"]
  spec.extensions = ["ext/daachorse/extconf.rb"]

  spec.add_dependency "rb_sys", "~> 0.9.130"
end
