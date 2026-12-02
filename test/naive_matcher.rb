# frozen_string_literal: true

# A slow reference implementation used to cross-check the automaton.
class NaiveMatcher
  def initialize(patterns, ascii_case_insensitive: false)
    @fold = ascii_case_insensitive
    @values = {}
    patterns.each_with_index do |pattern, index|
      @values[fold(pattern.b)] ||= index
    end
  end

  def overlapping(text)
    haystack = fold(text.b)
    hits = []
    @values.each do |pattern, value|
      start = 0
      while (found = haystack.index(pattern, start))
        hits << [found, found + pattern.bytesize, value]
        start = found + 1
      end
    end
    hits.sort
  end

  def leftmost(text, prefer:)
    hits = overlapping(text)
    result = []
    position = 0
    loop do
      candidates = hits.select { |start, _, _| start >= position }
      break if candidates.empty?

      leftmost_start = candidates.map(&:first).min
      at_start = candidates.select { |start, _, _| start == leftmost_start }
      chosen = if prefer == :longest
                 at_start.max_by { |_, finish, _| finish }
               else
                 at_start.min_by { |_, _, value| value }
               end
      result << chosen
      position = chosen[1]
    end
    result
  end

  private

  def fold(bytes)
    @fold ? bytes.tr("A-Z", "a-z") : bytes
  end
end
