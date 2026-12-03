# frozen_string_literal: true

require "bundler/setup"
require "daachorse"
require "ahocorasick-rust"

SEED = 20_261_203
TEXT_BYTES = 1_000_000
PATTERN_COUNTS = [1_000, 10_000, 100_000, 200_000].freeze
LETTERS = ("a".."z").to_a.freeze
REPEATS = 5

def random_word(random, min, max)
  Array.new(random.rand(min..max)) { LETTERS[random.rand(LETTERS.size)] }.join
end

def patterns_for(count)
  random = Random.new(SEED)
  Array.new(count) { random_word(random, 4, 16) }.uniq
end

def text_for(patterns)
  random = Random.new(SEED + 1)
  words = []
  size = 0
  while size < TEXT_BYTES
    word = (random.rand(10).zero? ? patterns[random.rand(patterns.size)] : random_word(random, 2, 12))
    words << word
    size += word.bytesize + 1
  end
  words.join(" ")
end

def rss_kb
  `ps -o rss= -p #{Process.pid}`.to_i
end

def best_ms(repeats = REPEATS)
  Array.new(repeats) do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000.0
  end.min
end

def in_child
  reader, writer = IO.pipe
  pid = fork do
    reader.close
    writer.write(Marshal.dump(yield))
    writer.close
    exit!(0)
  end
  writer.close
  result = Marshal.load(reader.read)
  Process.wait(pid)
  result
end

def measure_daachorse(patterns, text)
  in_child do
    GC.start
    before = rss_kb
    build = best_ms(1) { $automaton = Daachorse::Automaton.new(patterns, match_kind: :leftmost_longest) }
    GC.start
    rss = rss_kb - before
    automaton = $automaton
    dump = automaton.dump
    {
      build_ms: build,
      build_rss_mb: rss / 1024.0,
      rss_mb: loaded_rss_mb(dump),
      find_ms: best_ms { automaton.find_all(text) },
      matches: automaton.find_all(text).size,
      dump_mb: dump.bytesize / 1_000_000.0,
      load_ms: best_ms { Daachorse::Automaton.load(dump) }
    }
  end
end

def loaded_rss_mb(dump)
  in_child do
    GC.start
    before = rss_kb
    $loaded = Daachorse::Automaton.load(dump)
    GC.start
    (rss_kb - before) / 1024.0
  end
end

def measure_ahocorasick(patterns, text)
  in_child do
    GC.start
    before = rss_kb
    build = best_ms(1) { $automaton = AhoCorasickRust.new(patterns, match_kind: :leftmost_longest) }
    GC.start
    rss = rss_kb - before
    automaton = $automaton
    {
      build_ms: build,
      rss_mb: rss / 1024.0,
      find_ms: best_ms { automaton.lookup_with_positions(text) },
      matches: automaton.lookup_with_positions(text).size
    }
  end
end

def format_number(value)
  value >= 100 ? value.round.to_s : format("%.1f", value)
end

rows = PATTERN_COUNTS.map do |count|
  patterns = patterns_for(count)
  text = text_for(patterns)
  daac = measure_daachorse(patterns, text)
  aho = measure_ahocorasick(patterns, text)
  raise "match counts differ for #{count}: #{daac[:matches]} vs #{aho[:matches]}" unless daac[:matches] == aho[:matches]

  [count, daac, aho]
end

puts "Ruby #{RUBY_VERSION}, #{RUBY_PLATFORM}, daachorse #{Daachorse::VERSION}, " \
     "ahocorasick-rust #{Gem.loaded_specs['ahocorasick-rust'].version}, text #{TEXT_BYTES / 1_000_000} MB"
puts
puts "| Patterns | Matches | Build, ms | Memory held, MB | Search 1 MB, ms | Build peak, MB | Dump, MB | Load, ms |"
puts "|---:|---:|---:|---:|---:|---:|---:|---:|"
rows.each do |count, daac, aho|
  cells = %i[build_ms rss_mb find_ms build_rss_mb].map do |key|
    "#{format_number(daac[key])} / #{format_number(aho.fetch(key, aho[:rss_mb]))}"
  end
  puts "| #{count.to_s.reverse.scan(/\d{1,3}/).join(',').reverse} | #{daac[:matches]} | #{cells.join(' | ')} | " \
       "#{format_number(daac[:dump_mb])} / n/a | #{format_number(daac[:load_ms])} / n/a |"
end
