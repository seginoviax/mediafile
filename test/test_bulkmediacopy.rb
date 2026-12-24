# frozen_string_literal: true

require_relative 'test_helper'

class TestBulkMediaCopy < MediaFileTest
  def bulk(files, **opts)
    MediaFile::BulkMediaCopy.new(files, destination_root: @dest, **opts)
  end

  def sources
    [fixture('tagged.flac'), fixture('tagged.mp3'), fixture('tagged.m4a', as: 'other.m4a'),
     fixture('plain.wav')]
  end

  def test_rejects_a_bad_source_argument
    err = assert_raises(RuntimeError) { bulk(42) }
    assert_match(/Should be String or Array/, err.message)
  end

  def test_accepts_a_single_path
    quietly { bulk(fixture('tagged.flac')).run(1) }
    assert_equal ['Various/Great_Album/2_03-Hello_World.flac'], all_files
  end

  def test_single_threaded_run_copies_everything
    out = quietly { bulk(sources).run(1) }
    # flac, mp3 and m4a share a name but not an extension.
    assert_equal(3, all_files.count { |f| f.start_with?('Various/') })
    assert_includes all_files, 'UNKNOWN/UNKNOWN/Plain.wav'
    assert_match(/Copied 4 files/, out)
  end

  def test_multi_threaded_run_transcodes_everything
    files = sources
    out = quietly { bulk(files, transcode: { flac: :mp3, wav: :mp3, m4a: :mp3 }).run(4) }
    assert_match(/Copied 4 files/, out)
    # flac, mp3 and m4a all want Various/Great_Album/2_03-Hello_World.mp3.
    # They are different files, so two of them get a suffix.
    assert_equal 'UNKNOWN/UNKNOWN/Plain.mp3', all_files.first
    assert_equal(3, all_files.count { |f| f.start_with?('Various/Great_Album/2_03-Hello_World') })
  end

  def test_identical_files_are_copied_once_and_reported
    a = fixture('tagged.flac', as: 'a.flac')
    b = fixture('tagged.flac', as: 'b.flac')
    out = quietly { bulk([a, b]).run(1) }
    assert_equal ['Various/Great_Album/2_03-Hello_World.flac'], all_files
    assert_match(/Same file with multiple names detected/, out)
    assert_includes out, a
    assert_includes out, b
    assert_match(/Copied 1 files/, out)
  end

  def test_progress_output
    out = quietly { bulk([fixture('tagged.flac')], progress: true).run(1) }
    assert_match(/\*copy\*/, out)
    assert_includes out, 'source file =>'
    assert_includes out, 'destination =>'
  end

  def test_progress_shows_transcode
    out = quietly { bulk([fixture('tagged.flac')], progress: true, transcode: { flac: :mp3 }).run(1) }
    assert_match(/\*transcode\*/, out)
  end

  def test_album_artist_applies_to_every_file
    quietly { bulk([fixture('tagged.flac'), fixture('single_disc.flac')], album_artist: 'Forced').run(1) }
    assert(all_files.all? { |f| f.start_with?('Forced/') }, all_files.inspect)
  end

  def test_a_failed_transcode_does_not_stop_the_run
    bad = fixture('corrupt.flac')
    files = [bad, fixture('tagged.flac')]
    copier = bulk(files, transcode: { flac: :mp3 })
    result = nil
    out = quietly { result = copier.run(1) }

    refute result
    assert_equal ['Various/Great_Album/2_03-Hello_World.mp3'], all_files
    assert_equal([bad], copier.failed.map { |mf, _e| mf.source })
    assert_match(/Copied 1 files/, out)
    assert_match(/1 files failed to transfer:\n  #{Regexp.escape(bad)}: Error transcoding/, out)
  end

  def test_a_failed_transcode_does_not_stop_a_multi_threaded_run
    bad = fixture('corrupt.flac')
    files = [bad, fixture('tagged.flac'), fixture('single_disc.flac'), fixture('plain.wav')]
    copier = bulk(files, transcode: { flac: :mp3, wav: :mp3 })
    result = nil
    out = quietly { result = copier.run(3) }

    refute result
    assert_equal 3, all_files.size
    assert_equal([bad], copier.failed.map { |mf, _e| mf.source })
    assert_match(/Copied 3 files/, out)
  end

  # Planning reads the whole file, for its checksum, before anything is copied.
  %w[1 3].each do |threads|
    define_method("test_an_unreadable_file_does_not_stop_the_run_with_#{threads}_threads") do
      bad = unreadable_fixture('tagged.m4a', as: 'aaa.m4a')
      files = [bad, fixture('tagged.flac'), fixture('plain.wav')]
      copier = bulk(files, progress: true)
      result = nil
      out = quietly { result = copier.run(threads.to_i) }

      refute result
      assert_equal ['UNKNOWN/UNKNOWN/Plain.wav', 'Various/Great_Album/2_03-Hello_World.flac'], all_files
      assert_equal([bad], copier.failed.map { |mf, _e| mf.source })
      assert_kind_of Errno::EACCES, copier.failed.first.last
      assert_match(/Copied 2 files/, out)
      assert_match(/1 files failed to transfer:\n  #{Regexp.escape(bad)}: Permission denied/, out)
    end
  end

  def test_run_returns_true_when_everything_copies
    copier = bulk([fixture('tagged.flac')])
    result = nil
    quietly { result = copier.run(1) }
    assert result
    assert_empty copier.failed
  end
end
