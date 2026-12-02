# frozen_string_literal: true

require "bundler/gem_tasks"
require "minitest/test_task"
require "rb_sys/extensiontask"

Minitest::TestTask.create

GEMSPEC = Gem::Specification.load("daachorse.gemspec")

RbSys::ExtensionTask.new("daachorse", GEMSPEC) do |ext|
  ext.lib_dir = "lib/daachorse"
  ext.cross_compile = true
end

task default: %i[compile test]
