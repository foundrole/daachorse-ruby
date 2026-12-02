# frozen_string_literal: true

require_relative "daachorse/version"

# Fast multi-pattern string search backed by the daachorse double-array
# Aho-Corasick automaton (https://github.com/daac-tools/daachorse).
module Daachorse
  # Base class of every error raised by this library.
  class Error < StandardError; end

  # Raised by Automaton.load when the input is not a valid dump.
  class FormatError < Error; end
end

begin
  ruby_version = RUBY_VERSION[/\A\d+\.\d+/]
  require_relative "daachorse/#{ruby_version}/daachorse"
rescue LoadError
  require_relative "daachorse/daachorse"
end

module Daachorse
  # A compiled set of byte-string patterns.
  #
  # Every pattern's value is its index in the array given to Automaton.new.
  # When a pattern occurs more than once, the first index wins. All offsets
  # are byte offsets into the searched string.
  class Automaton
    MATCH_KINDS = %i[standard leftmost_longest leftmost_first].freeze

    # Builds an automaton.
    #
    # patterns               - Array of non-empty Strings (compared as bytes).
    # match_kind:            - :standard, :leftmost_longest or :leftmost_first.
    # ascii_case_insensitive - fold ASCII letters A-Z to a-z in patterns and texts.
    def self.new(patterns, match_kind: :standard, ascii_case_insensitive: false)
      kind_id = MATCH_KINDS.index(match_kind)
      raise ArgumentError, "unknown match_kind #{match_kind.inspect}, expected one of #{MATCH_KINDS.inspect}" unless kind_id

      _build(patterns, kind_id, ascii_case_insensitive ? true : false)
    end

    # Restores an automaton from a String produced by #dump.
    # Raises Daachorse::FormatError when the bytes are not a valid dump.
    def self.load(bytes)
      _load(bytes)
    end

    # The match kind the automaton was built with.
    def match_kind
      MATCH_KINDS.fetch(_match_kind_id)
    end

    # Yields start, end and value of every match. Returns an Enumerator without a block.
    def each_match(text)
      return enum_for(:each_match, text) unless block_given?

      _each_match(text) { |start, finish, value| yield start, finish, value }
      self
    end

    # Yields every occurrence of every pattern, including overlapping ones.
    # Only available for match_kind: :standard.
    def each_overlapping(text)
      return enum_for(:each_overlapping, text) unless block_given?

      _each_overlapping(text) { |start, finish, value| yield start, finish, value }
      self
    end

    def inspect
      "#<#{self.class} match_kind=#{match_kind} ascii_case_insensitive=#{ascii_case_insensitive?} " \
        "num_states=#{num_states} heap_bytes=#{heap_bytes}>"
    end

    private_class_method :_build, :_load
    private :_each_match, :_each_overlapping, :_match_kind_id
  end
end
