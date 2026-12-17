# frozen_string_literal: true

require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "lib" << "test"
  t.test_files = FileList["test/**/*_test.rb"]
  t.warning = true
end

begin
  require "rubocop/rake_task"
  RuboCop::RakeTask.new(:rubocop)
rescue LoadError
  desc "Run RuboCop (not installed)"
  task :rubocop do
    abort "RuboCop is not available: run `bundle install`"
  end
end

task default: %i[test rubocop]
