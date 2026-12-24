# frozen_string_literal: true

require_relative 'test_helper'

class TestTagLibWarnings < MediaFileTest
  W = MediaFile::TagLibWarnings

  def open_corrupt(path)
    TagLib::FLAC::File.open(path, &:valid?)
  end

  def test_names_the_file
    path = fixture('corrupt.flac', as: 'broken one.flac')
    _out, err = capture_io { open_corrupt(path) }
    assert_includes err, "TagLib warning for #{path}: FLAC::File::scan()"
    assert_includes W.warnings.map(&:first), path
  end

  def test_each_warning_once_per_file
    a = fixture('corrupt.flac', as: 'a.flac')
    b = fixture('corrupt.flac', as: 'b.flac')
    _out, err = capture_io do
      3.times { open_corrupt(a) }
      open_corrupt(b)
    end
    assert_equal 1, err.scan("TagLib warning for #{a}: FLAC::File::scan()").size
    assert_equal 1, err.scan("TagLib warning for #{b}: FLAC::File::scan()").size
  end

  def test_good_files_say_nothing
    _out, err = capture_io { TagLib::FileRef.open(fixture('tagged.mp3')) { |f| f.tag.title } }
    assert_empty err
  end

  def test_other_stderr_output_is_passed_on
    path = fixture('tagged.flac')
    _out, err = capture_io do
      TagLib::FLAC::File.open(path) do
        STDERR.write("not from TagLib\n")
        STDERR.flush
      end
    end
    assert_equal "not from TagLib\n", err
  end

  def test_stderr_is_restored_after_an_exception
    path = fixture('tagged.flac')
    assert_raises(RuntimeError) { TagLib::FLAC::File.open(path) { raise 'boom' } }
    # fd 2 must be the real stderr again, not the capture file.
    refute_equal File.stat(W.instance_variable_get(:@log).path).ino, STDERR.stat.ino
  end

  def test_no_raw_taglib_lines_reach_the_real_stderr
    path = fixture('corrupt.flac')
    lib = File.expand_path('../lib', __dir__)
    code = 'require "mediafile"; TagLib::FLAC::File.open(ARGV[0], &:valid?); ' \
           'TagLib::FileRef.open(ARGV[0]) { |f| f.tag }'
    _out, err, status = Open3.capture3(RbConfig.ruby, '-W0', '-I', lib, '-e', code, path)
    assert status.success?, err
    refute_match(/^TagLib: /, err)
    assert_match(/^TagLib warning for #{Regexp.escape(path)}: /, err)
  end

  def test_threads_report_their_own_files
    paths = Array.new(6) { |i| fixture('corrupt.flac', as: "t#{i}.flac") }
    _out, err = capture_io do
      paths.map { |p| Thread.new { 5.times { open_corrupt(p) } } }.each(&:join)
    end
    paths.each { |p| assert_includes err, "TagLib warning for #{p}: FLAC::File::scan()" }
    assert_equal paths.size, err.lines.grep(/FLAC::File::scan/).size
  end

  def test_run_lists_warnings_at_the_end
    bad = fixture('corrupt.flac', as: 'zz.flac')
    good = fixture('tagged.flac')
    out = quietly do
      MediaFile::BulkMediaCopy.new([bad, good], destination_root: @dest).run(2)
    end
    assert_match(/^TagLib warnings for 2 files:\n  #{Regexp.escape(bad)}:\n    FLAC::File::scan\(\)/, out)
    # The copy, named by where it ends up rather than by its temp file.
    copy = File.join(@dest, 'UNKNOWN', 'UNKNOWN', 'Zz.flac')
    assert_includes out, "  #{copy} (from #{bad}):\n"
    refute_includes out, '.Zz.flac'
  end

  def test_describe_names_the_temp_file_for_this_thread_only
    path = fixture('corrupt.flac', as: '.temp.flac')
    other = fixture('corrupt.flac', as: '.temp2.flac')
    _out, err = capture_io do
      W.describe(path, 'final.flac') do
        W.describe(other, 'final2.flac') do
          # Another thread opening the same file is not renamed.
          Thread.new { open_corrupt(other) }.join
        end
        open_corrupt(path)
      end
    end
    assert_includes err, 'TagLib warning for final.flac: '
    assert_includes err, "TagLib warning for #{other}: "
    refute_includes err, 'final2.flac'
    assert_empty Thread.current[:mediafile_taglib_names]
  end
end
