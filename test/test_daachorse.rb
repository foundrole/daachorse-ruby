# frozen_string_literal: true

require "test_helper"
require_relative "naive_matcher"

class TestDaachorse < Minitest::Test
  KINDS = Daachorse::Automaton::MATCH_KINDS

  def test_version
    refute_nil Daachorse::VERSION
  end

  def test_standard_reports_non_overlapping_matches
    automaton = Daachorse::Automaton.new(%w[bcd ab a])

    assert_equal :standard, automaton.match_kind
    assert_equal [[0, 1, 2], [1, 4, 0]], automaton.find_all("abcd")
  end

  def test_standard_overlapping_reports_every_occurrence
    automaton = Daachorse::Automaton.new(%w[bcd ab a])

    assert_equal [[0, 1, 2], [0, 2, 1], [1, 4, 0]], automaton.find_overlapping("abcd")
    assert_equal [[0, 1, 2], [0, 2, 1], [1, 4, 0]], automaton.each_overlapping("abcd").to_a
  end

  def test_leftmost_longest_prefers_longest_pattern
    automaton = Daachorse::Automaton.new(%w[ab a abcd], match_kind: :leftmost_longest)

    assert_equal [[0, 4, 2]], automaton.find_all("abcd")
  end

  def test_leftmost_first_prefers_earliest_pattern
    automaton = Daachorse::Automaton.new(%w[ab a abcd], match_kind: :leftmost_first)

    assert_equal [[0, 2, 0]], automaton.find_all("abcd")
  end

  def test_overlapping_requires_standard_kind
    automaton = Daachorse::Automaton.new(%w[a], match_kind: :leftmost_longest)

    assert_raises(Daachorse::Error) { automaton.find_overlapping("a") }
    assert_raises(Daachorse::Error) { automaton.each_overlapping("a") { nil } }
  end

  def test_each_match_yields_triples_and_returns_self
    automaton = Daachorse::Automaton.new(%w[he she hers], match_kind: :leftmost_longest)
    seen = []

    returned = automaton.each_match("ushers") { |start, finish, value| seen << [start, finish, value] }

    assert_same automaton, returned
    assert_equal [[1, 4, 1]], seen
  end

  def test_each_match_without_block_returns_enumerator
    automaton = Daachorse::Automaton.new(%w[a b])

    enumerator = automaton.each_match("ab")

    assert_kind_of Enumerator, enumerator
    assert_equal [[0, 1, 0], [1, 2, 1]], enumerator.to_a
  end

  def test_each_match_propagates_break_and_exceptions
    automaton = Daachorse::Automaton.new(%w[a])

    assert_equal :stopped, automaton.each_match("aaa") { break :stopped }
    assert_raises(RuntimeError) { automaton.each_match("aaa") { raise "boom" } }
  end

  def test_each_match_is_safe_when_block_mutates_text
    automaton = Daachorse::Automaton.new(%w[a])
    text = +"aaaa"
    hits = []

    automaton.each_match(text) do |start, finish, value|
      text.replace("x" * 100_000)
      hits << [start, finish, value]
    end

    assert_equal [[0, 1, 0], [1, 2, 0], [2, 3, 0], [3, 4, 0]], hits
  end

  def test_find_all_flat
    automaton = Daachorse::Automaton.new(%w[foo bar], match_kind: :leftmost_longest)

    assert_equal [0, 3, 0, 4, 7, 1], automaton.find_all_flat("foo bar")
  end

  def test_match_predicate
    KINDS.each do |kind|
      automaton = Daachorse::Automaton.new(%w[needle], match_kind: kind)

      assert automaton.match?("haystack with a needle"), kind
      refute automaton.match?("haystack"), kind
      refute automaton.match?(""), kind
    end
  end

  def test_offsets_are_bytes_in_multibyte_text
    automaton = Daachorse::Automaton.new(%w[Köln], match_kind: :leftmost_longest)
    text = "Grüße aus Köln"

    start, finish, = automaton.find_all(text).first

    assert_equal [12, 17], [start, finish]
    assert_equal "Köln", text.byteslice(start, finish - start)
  end

  def test_ascii_case_insensitive_folds_ascii_only
    automaton = Daachorse::Automaton.new(["Straße", "ABC", "é"],
                                         match_kind: :leftmost_longest, ascii_case_insensitive: true)
    text = "Ärger STRAßE … aBc É é"

    hits = automaton.find_all(text)

    assert automaton.ascii_case_insensitive?
    assert_equal [0, 1, 2], hits.map(&:last)
    assert_equal %w[STRAßE aBc é], hits.map { |start, finish, _| text.byteslice(start, finish - start) }
    assert_equal "Ärger STRAßE … aBc É é", text
  end

  def test_case_sensitive_by_default
    automaton = Daachorse::Automaton.new(%w[abc])

    refute automaton.ascii_case_insensitive?
    refute automaton.match?("ABC")
  end

  def test_duplicate_patterns_keep_first_index
    automaton = Daachorse::Automaton.new(%w[x dup y dup], match_kind: :leftmost_longest)

    assert_equal [[0, 3, 1]], automaton.find_all("dup")
  end

  def test_duplicates_after_case_folding_keep_first_index
    automaton = Daachorse::Automaton.new(%w[Go GO go], ascii_case_insensitive: true)

    assert_equal [[0, 2, 0]], automaton.find_all("gO")
  end

  def test_invalid_arguments
    assert_raises(ArgumentError) { Daachorse::Automaton.new(["a", ""]) }
    assert_raises(ArgumentError) { Daachorse::Automaton.new([]) }
    assert_raises(ArgumentError) { Daachorse::Automaton.new(%w[a], match_kind: :longest) }
    assert_raises(TypeError) { Daachorse::Automaton.new([:a]) }
    assert_raises(TypeError) { Daachorse::Automaton.new(%w[a]).find_all(nil) }
    assert_raises(TypeError) { Daachorse::Automaton.allocate }
  end

  def test_stats
    automaton = Daachorse::Automaton.new(%w[abc abd])

    assert_operator automaton.num_states, :>=, 5
    assert_operator automaton.heap_bytes, :>, 0
    assert_match(/match_kind=standard/, automaton.inspect)
  end

  def test_dump_and_load_round_trip
    patterns = %w[he she his hers Hers]
    text = "ushers and HIS hers"

    KINDS.product([false, true]).each do |kind, fold|
      original = Daachorse::Automaton.new(patterns, match_kind: kind, ascii_case_insensitive: fold)
      bytes = original.dump
      loaded = Daachorse::Automaton.load(bytes)

      assert_equal Encoding::BINARY, bytes.encoding
      assert_equal "DAAC".b, bytes.byteslice(0, 4)
      assert_equal kind, loaded.match_kind
      assert_equal fold, loaded.ascii_case_insensitive?
      assert_equal original.find_all(text), loaded.find_all(text)
      assert_equal original.num_states, loaded.num_states
      assert_equal bytes, loaded.dump
      assert_equal original.find_overlapping(text), loaded.find_overlapping(text) if kind == :standard
    end
  end

  def test_load_rejects_bad_headers
    bytes = Daachorse::Automaton.new(%w[ab cd], match_kind: :leftmost_longest).dump

    {
      "empty" => "",
      "magic" => "XAAC".b + bytes.byteslice(4..),
      "version" => patch(bytes, 4, 2),
      "flags" => patch(bytes, 5, 0b10),
      "match kind" => patch(bytes, 6, 3),
      "match kind mismatch" => patch(bytes, 6, 2),
      "standard header on leftmost body" => patch(bytes, 6, 0),
      "reserved" => patch(bytes, 7, 1),
      "trailing byte" => bytes + "\0".b
    }.each do |label, corrupt|
      assert_raises(Daachorse::FormatError, label) { Daachorse::Automaton.load(corrupt) }
    end
  end

  def test_load_rejects_every_truncation
    KINDS.each do |kind|
      bytes = Daachorse::Automaton.new(%w[alpha beta gamma], match_kind: kind).dump

      (0...bytes.bytesize).each do |length|
        assert_raises(Daachorse::FormatError, "#{kind} truncated to #{length}") do
          Daachorse::Automaton.load(bytes.byteslice(0, length))
        end
      end
    end
  end

  def test_load_requires_a_string
    assert_raises(TypeError) { Daachorse::Automaton.load(nil) }
  end

  def test_long_texts_released_from_gvl_match_short_path
    automaton = Daachorse::Automaton.new(%w[needle hay], match_kind: :leftmost_longest)
    text = ("hay " * 20_000) + "needle"

    results = Array.new(4) { Thread.new { automaton.find_all(text) } }.map(&:value)

    assert_equal 20_001, results.first.size
    assert_equal [80_000, 80_006, 0], results.first.last
    assert(results.all? { |hits| hits == results.first })
  end

  def test_cross_check_against_naive_matcher
    random = Random.new(20_261_203)
    alphabet = %w[a b c A B Ä é]

    300.times do |round|
      patterns = Array.new(random.rand(1..12)) { Array.new(random.rand(1..4)) { alphabet.sample(random: random) }.join }
      text = Array.new(random.rand(0..80)) { alphabet.sample(random: random) }.join
      fold = round.odd?
      naive = NaiveMatcher.new(patterns, ascii_case_insensitive: fold)
      context = "patterns=#{patterns.inspect} text=#{text.inspect} fold=#{fold}"

      standard = Daachorse::Automaton.new(patterns, ascii_case_insensitive: fold)
      assert_equal naive.overlapping(text), standard.find_overlapping(text).sort, context
      assert_standard_semantics(standard.find_all(text), naive.overlapping(text), context)

      longest = Daachorse::Automaton.new(patterns, match_kind: :leftmost_longest, ascii_case_insensitive: fold)
      assert_equal naive.leftmost(text, prefer: :longest), longest.find_all(text), context

      first = Daachorse::Automaton.new(patterns, match_kind: :leftmost_first, ascii_case_insensitive: fold)
      assert_equal naive.leftmost(text, prefer: :first), first.find_all(text), context

      [standard, longest, first].each do |automaton|
        assert_equal automaton.find_all(text).flatten, automaton.find_all_flat(text), context
        assert_equal !automaton.find_all(text).empty?, automaton.match?(text), context
      end
    end
  end

  private

  def patch(bytes, offset, value)
    copy = bytes.dup
    copy.setbyte(offset, value)
    copy
  end

  def assert_standard_semantics(hits, all_occurrences, context)
    position = 0
    hits.each do |start, finish, value|
      assert_includes all_occurrences, [start, finish, value], context
      assert_operator start, :>=, position, context
      earlier = all_occurrences.select { |s, f, _| s >= position && f < finish }
      assert_empty earlier, "a match ending earlier was skipped: #{context}"
      position = finish
    end
    remaining = all_occurrences.select { |s, _, _| s >= position }
    assert_empty remaining, "matches after the last reported one were dropped: #{context}"
  end
end
