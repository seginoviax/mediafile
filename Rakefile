require 'rake/testtask'

Rake::TestTask.new(:test) do |t|
  t.description = 'Run the test suite (needs ffmpeg, flac, lame and sox)'
  t.libs << 'test'
  t.test_files = FileList['test/test_*.rb'] - ['test/test_helper.rb']
  t.warning = false
end

task default: %i[rubocop test]

lib = File.expand_path('../lib/', __FILE__)
$LOAD_PATH.unshift lib unless $LOAD_PATH.include?(lib)
require 'mediafile/version'

current_gem = "mediafile-#{MediaFile::VERSION}.gem"

file current_gem do
  sh 'gem build mediafile.gemspec'
end

desc "Build #{current_gem} (skipped if it already exists)"
task build_gem: current_gem

# Files packaged into the gem (see s.files in the gemspec).
gem_sources = FileList['mediafile.gemspec', 'lib/**/*', 'bin/*'].select { |f| File.file?(f) }

desc "Fail if #{current_gem} is older than any file it is built from"
task check_gem_fresh: :build_gem do
  newest = gem_sources.max_by { |f| File.mtime(f) }
  if File.mtime(current_gem) < File.mtime(newest)
    abort "#{current_gem} is older than #{newest} (modified #{File.mtime(newest)}).\n" \
          "Delete #{current_gem} and rebuild, or bump the version, before pushing."
  end
end

task :rubocop do
  sh 'bundle exec rubocop --only Lint,Bundler,Performance,Security'
end

namespace :test do
  desc 'Run rubocop with Lint, Bundler, Performance, and Security checks'
  task rubocop: :rubocop do
    sh 'echo RuboCop successful!'
  end
end

namespace :push do
  desc 'Push to rubygems'
  task rubygems: :check_gem_fresh do
    sh "gem push #{current_gem}"
  end
  desc 'Push to geminabox'
  task geminabox: :check_gem_fresh do
    sh "gem geminabox #{current_gem}"
  end
end
