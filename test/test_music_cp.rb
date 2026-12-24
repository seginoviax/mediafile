# frozen_string_literal: true

require_relative 'test_helper'

# Runs bin/music_cp as a separate process, the way a user would.
class TestMusicCp < MediaFileTest
  BIN = File.expand_path('../bin/music_cp', __dir__)
  LIB = File.expand_path('../lib', __dir__)

  def music_cp(*args, stdin: '')
    out, err, status = Open3.capture3(RbConfig.ruby, '-I', LIB, BIN, *args, stdin_data: stdin)
    [out, err, status]
  end

  def copy!(*args)
    out, err, status = music_cp('-y', '--no-progress', '-d', @dest, *args)
    assert status.success?, "music_cp failed (#{status.exitstatus}):\n#{out}\n#{err}"
    out
  end

  def test_version
    out, _err, status = music_cp('--version')
    assert status.success?
    assert_equal MediaFile::VERSION, out.lines.last.strip
  end

  def test_help_lists_options
    _out, err, = music_cp('--help')
    %w[--file --recursive --destination --transcode --copy --threads --set-aa --yes].each do |opt|
      assert_includes err, opt
    end
  end

  def test_default_thread_count_matches_cpu_count
    _out, err, = music_cp('--help')
    reserved = (Etc.nprocessors / 4).clamp(1, 4)
    assert_match(/Default: #{[Etc.nprocessors - reserved, 1].max}$/, err)
  end

  def test_copy_and_transcode_conflict
    _out, err, status = music_cp('--copy', '--transcode', 'flac=mp3', '-f', @src)
    refute status.success?
    assert_match(/--copy and --transcode are conflicting/, err)
  end

  def test_bad_option
    _out, err, status = music_cp('--no-such-option')
    refute status.success?
    assert_match(/invalid option: --no-such-option/, err)
  end

  def test_no_files
    _out, err, = music_cp('-y', '-f', @src)
    assert_match(/No file specified/, err)
    refute_path_exists @dest
  end

  def test_missing_path_is_reported
    _out, err, = music_cp('-y', '-f', File.join(@tmp, 'nope'))
    assert_match(/is not a file or a directory/, err)
  end

  def test_answering_no_cancels
    fixture('tagged.flac')
    out, _err, status = music_cp('-d', @dest, '-f', @src, stdin: "n\n")
    assert status.success?
    assert_match(/User cancel/, out)
    refute_path_exists @dest
  end

  def test_answering_yes_proceeds
    fixture('tagged.flac')
    out, _err, status = music_cp('--no-progress', '-d', @dest, '-f', @src, stdin: "\n")
    assert status.success?
    assert_match(/Complete\./, out)
    assert_equal ['Various/Great_Album/2_03-Hello_World.mp3'], all_files
  end

  def test_default_converts_flac_and_wav_to_mp3
    fixture('tagged.flac')
    fixture('plain.wav')
    fixture('tagged.m4a', as: 'other.m4a')
    copy!('-f', @src)
    assert_equal ['UNKNOWN/UNKNOWN/Plain.mp3', 'Various/Great_Album/2_03-Hello_World.m4a',
                  'Various/Great_Album/2_03-Hello_World.mp3'], all_files
  end

  def test_copy_option_turns_off_conversion
    fixture('tagged.flac')
    copy!('-c', '-f', @src)
    assert_equal ['Various/Great_Album/2_03-Hello_World.flac'], all_files
  end

  def test_custom_transcode_table
    fixture('plain.wav')
    copy!('--transcode', 'wav=flac', '-f', @src)
    assert_equal ['UNKNOWN/UNKNOWN/Plain.flac'], all_files
  end

  def test_flat_scan_skips_subfolders
    fixture('tagged.flac')
    fixture('single_disc.flac', as: 'sub/single.flac')
    copy!('-c', '-f', @src)
    assert_equal ['Various/Great_Album/2_03-Hello_World.flac'], all_files
  end

  def test_recursive_scan_includes_subfolders
    fixture('tagged.flac')
    fixture('single_disc.flac', as: 'sub/single.flac')
    copy!('-c', '-r', @src)
    assert_equal ['Some_Artist/Great_Album/03-Hello_World.flac',
                  'Various/Great_Album/2_03-Hello_World.flac'], all_files
  end

  def test_single_file_argument
    path = fixture('tagged.flac')
    fixture('single_disc.flac')
    copy!('-c', '-f', path)
    assert_equal ['Various/Great_Album/2_03-Hello_World.flac'], all_files
  end

  def test_exclude_pattern
    fixture('tagged.flac')
    fixture('single_disc.flac')
    copy!('-c', '-x', 'single', '-f', @src)
    assert_equal ['Various/Great_Album/2_03-Hello_World.flac'], all_files
  end

  def test_exclude_pattern_with_regexp_flags
    fixture('tagged.flac')
    fixture('single_disc.flac')
    copy!('-c', '-x', '/SINGLE/i', '-f', @src)
    assert_equal ['Various/Great_Album/2_03-Hello_World.flac'], all_files
  end

  def test_excluding_everything
    fixture('tagged.flac')
    _out, err, = music_cp('-y', '-x', 'flac', '-f', @src)
    assert_match(/Perhaps you excluded too many/, err)
  end

  def test_set_album_artist
    fixture('tagged.flac')
    copy!('-c', '--set-aa', 'Forced', '-f', @src)
    assert_equal ['Forced/Great_Album/2_03-Hello_World.flac'], all_files
  end

  def test_single_and_multiple_threads_give_the_same_result
    fixture('tagged.flac')
    fixture('single_disc.flac')
    fixture('plain.wav')
    copy!('-t', '1', '-f', @src)
    one = all_files
    @dest = File.join(@tmp, 'dest_threads')
    copy!('-t', '3', '-f', @src)
    assert_equal one, all_files
    assert_equal 3, one.size
  end

  def test_failed_file_does_not_stop_the_others
    fixture('corrupt.flac')
    fixture('tagged.flac')
    fixture('plain.wav')
    out, _err, status = music_cp('-y', '--no-progress', '-t', '1', '-d', @dest, '-f', @src)
    assert_equal 1, status.exitstatus
    assert_equal ['UNKNOWN/UNKNOWN/Plain.mp3', 'Various/Great_Album/2_03-Hello_World.mp3'], all_files
    assert_match(/1 files failed to transfer:\n  .*corrupt\.flac: Error transcoding/, out)
    assert_match(/Complete, with errors\./, out)
  end

  def test_unreadable_file_does_not_stop_the_others
    unreadable_fixture('tagged.m4a', as: 'aaa.m4a')
    fixture('plain.wav')
    out, _err, status = music_cp('-y', '-t', '1', '-d', @dest, '-f', @src)
    assert_equal 1, status.exitstatus
    assert_equal ['UNKNOWN/UNKNOWN/Plain.mp3'], all_files
    assert_match(/1 files failed to transfer:\n  .*aaa\.m4a: Permission denied/, out)
    assert_match(/Complete, with errors\./, out)
  end

  def test_rerun_skips_existing_files
    fixture('tagged.flac')
    copy!('-f', @src)
    out = File.join(@dest, 'Various/Great_Album/2_03-Hello_World.mp3')
    before = File.mtime(out)
    copy!('-f', @src)
    assert_equal before, File.mtime(out)
  end
end
