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

  STARTS = %w[transcode copy].freeze
  FINISHES = %w[done failed skipped].freeze

  # [queued, active, done, mode] for every progress row.
  def progress_rows(out)
    out.scan(/^ *(\d+) \( *[\d.]+%\), +(\d+) \( *[\d.]+%\), +(\d+) \( *[\d.]+%\) :: \*([^*]+)\*/)
       .map { |q, a, d, mode| [q.to_i, a.to_i, d.to_i, mode] }
  end

  def test_progress_counts_add_up_and_done_means_finished
    files = Fixtures::TONES.map { |t| fixture("#{t}.flac") } + [fixture('plain.wav'), fixture('corrupt.flac')]
    out = quietly { bulk(files, progress: true, transcode: { flac: :mp3, wav: :mp3 }).run(3) }
    rows = progress_rows(out)
    total = files.size

    assert_equal [total, 0, 0, 'wait'], rows.first
    rows.each { |q, a, d, _mode| assert_equal total, q + a + d, rows.inspect }
    assert(rows.all? { |_q, a, _d, _m| a <= 3 }, 'never more active than threads')
    starts = rows.count { |*, mode| STARTS.include?(mode) }
    finishes = rows.count { |*, mode| FINISHES.include?(mode) }
    assert_equal total, starts
    assert_equal total, finishes
    assert_equal [0, 0, total], rows.last.first(3)
    assert_equal(1, rows.count { |*, mode| mode == 'failed' })
    # Done goes up by one exactly when a file finishes.
    rows.each_cons(2) do |(_, _, d1, _), (_, _, d2, mode)|
      assert_equal(FINISHES.include?(mode) ? d1 + 1 : d1, d2)
    end
  end

  def test_progress_marks_files_already_there_as_skipped
    quietly { bulk([fixture('tagged.flac')]).run(1) }
    out = quietly { bulk([fixture('tagged.flac')], progress: true).run(1) }
    modes = progress_rows(out).map(&:last)
    assert_equal ['wait', 'target already exists', 'skipped'], modes
  end

  def test_finish_rows_show_the_time_taken
    out = quietly { bulk([fixture('tagged.flac')], progress: true).run(1) }
    assert_match(/:: \*done\* in \d+\.\ds\n    source file => .*tagged\.flac$/, out)
  end

  def test_no_progress_rows_without_progress
    out = quietly { bulk([fixture('tagged.flac')]).run(1) }
    assert_empty progress_rows(out)
    refute_includes out, 'Queued'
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

  def test_planning_start_and_end_are_reported
    out = quietly { bulk([fixture('tagged.flac')]).run(4) }
    assert_match(/^Planning 1 files on 1 thread: reading tags and audio fingerprints\.$/, out)
    assert_match(/^Planning complete in \d+\.\ds: 1 to copy\.$/, out)
    assert_operator out.index('Planning complete'), :<, out.index('Copied')
  end

  def test_planning_summary_counts_what_it_found
    tones = Fixtures::TONES.first(2).map { |t| fixture("#{t}.flac") } # renamed
    dupes = [fixture('single_disc.flac', as: 'x.flac'), fixture('single_disc.flac', as: 'y.flac')]
    files = tones + dupes + [fixture('corrupt.flac', as: 'zz.flac'), unreadable_fixture('plain.wav')]
    quietly { bulk([fixture('tagged.mp3')]).run(1) } # already there
    out = quietly { bulk(files + [File.join(@src, 'tagged.mp3')]).run(3) }
    assert_match(/^Planning 7 files on 3 threads: /, out)
    assert_match(/^Planning complete in \d+\.\ds: 4 to copy, 1 already at the destination, 1 duplicate, 1 renamed, 1 failed\.$/, out)
  end

  def test_run_returns_true_when_everything_copies
    copier = bulk([fixture('tagged.flac')])
    result = nil
    quietly { result = copier.run(1) }
    assert result
    assert_empty copier.failed
  end
end
