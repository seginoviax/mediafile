# frozen_string_literal: true

require_relative 'test_helper'

# The fingerprint tag written on every output.
class TestSourceTag < MediaFileTest
  %w[flac mp3 m4a wav].each do |ext|
    define_method("test_round_trips_on_#{ext}") do
      path = fixture(ext == 'wav' ? 'plain.wav' : "tagged.#{ext}")
      title = basic_tags(path)[:title]
      assert_nil MediaFile::SourceTag.read(path)
      MediaFile::SourceTag.write(path, 'abc')
      MediaFile::SourceTag.write(path, 'def') # replaces, does not add
      assert_equal 'def', MediaFile::SourceTag.read(path)
      assert_equal title, basic_tags(path)[:title], 'other tags must be left alone'
    end
  end

  { 'flac' => {}, 'mp3' => { flac: :mp3 }, 'm4a' => { m4a: :m4a }, 'wav' => { wav: :mp3 } }.each do |ext, table|
    define_method("test_every_output_records_its_source_from_#{ext}") do
      src = fixture(ext == 'wav' ? 'plain.wav' : "tagged.#{ext}")
      table = {} if table.values.first == table.keys.first
      mf = media(src)
      quietly { mf.copy(transcode_table: table) }
      assert_equal MediaFile::Fingerprint.of(src), MediaFile::SourceTag.read(mf.out_path(transcode_table: table))
    end
  end

  def test_reads_the_source_path_from_older_outputs
    path = fixture('tagged.flac')
    TagLib::FileRef.open(path) do |f|
      f.tag.comment = "MediaFile source: /music/old.flac\nTranscoded by MediaFile"
      f.save
    end
    assert_equal '/music/old.flac', MediaFile::SourceTag.read_comment_source(path)
  end
end

class TestSourceMd5 < MediaFileTest
  def test_source_md5_is_still_the_whole_file
    path = fixture('tagged.flac')
    assert_equal Digest::MD5.file(path).hexdigest, media(path).source_md5
    refute_equal media(path).source_md5, media(path).fingerprint
  end
end

class TestNameSuffix < MediaFileTest
  def test_suffix_goes_before_the_extension
    mf = media(fixture('tagged.flac'))
    assert mf.out_path.end_with?('/2_03-Hello_World.flac')
    mf.name_suffix = '~1234abcd'
    assert mf.out_path.end_with?('/2_03-Hello_World~1234abcd.flac')
    assert mf.out_path(transcode_table: { flac: :mp3 }).end_with?('/2_03-Hello_World~1234abcd.mp3')
  end
end

# Different audio that would get the same destination path.
class TestCollisions < MediaFileTest
  PLAIN = 'Various/Great_Album/2_03-Hello_World.flac'

  def bulk(files, dest: @dest, **opts)
    MediaFile::BulkMediaCopy.new(files, destination_root: dest, **opts)
  end

  # Tagged like tagged.flac, so its name is the same, with different audio.
  def variant(as, index)
    fixture("#{Fixtures::TONES.fetch(index)}.flac", as: as)
  end

  def md5(path)
    MediaFile::Fingerprint.of(path)
  end

  def retag(path, **tags)
    TagLib::FileRef.open(path) do |f|
      tags.each { |k, v| f.tag.send("#{k}=", v) }
      f.save
    end
    path
  end

  def suffixed(path)
    PLAIN.sub('.flac', "~#{md5(path)[0, 8]}.flac")
  end

  # Output path => fingerprint recorded in it.
  def recorded(dest = @dest)
    all_files(dest).to_h { |f| [f, MediaFile::SourceTag.read(File.join(dest, f))] }
  end

  def run_copy(files, threads: 1, **opts)
    copier = bulk(files, **opts)
    result = nil
    out = quietly { result = copier.run(threads) }
    [copier, out, result]
  end

  def test_different_files_with_the_same_name_are_all_kept
    a = variant('a.flac', 0)
    b = variant('b.flac', 1)
    low, high = [a, b].sort_by { |f| md5(f) }

    copier, out, result = run_copy([a, b])

    assert result
    assert_equal({ PLAIN => md5(low), suffixed(high) => md5(high) }, recorded)
    assert_match(/Copied 2 files/, out)
    c = copier.collisions.fetch(File.join(@dest, PLAIN))
    assert_equal low, c.kept.source
    assert_equal [high], c.renamed.map(&:source)
    assert_match(/Different files with the same destination, renamed/, out)
    assert_includes out, "kept:    #{low}"
    assert_includes out, "renamed: #{high} => #{File.join(@dest, suffixed(high))}"
  end

  def test_names_do_not_depend_on_order_or_threads
    files = Fixtures::TONES.each_index.map { |i| variant("v#{i}.flac", i) }
    run_copy(files, threads: 1)
    other = File.join(@tmp, 'dest2')
    run_copy(files.reverse, threads: 4, dest: other)
    assert_equal 4, recorded.size
    assert_equal recorded, recorded(other)
  end

  def test_rerun_copies_nothing_new
    files = [variant('a.flac', 0), variant('b.flac', 1)]
    run_copy(files)
    before = recorded
    _copier, out, result = run_copy(files, threads: 2)
    assert result
    assert_equal before, recorded
    assert_match(/Copied 0 files.* 2 already at the destination\./, out)
  end

  def test_a_new_colliding_file_never_takes_an_existing_name
    first = variant('a.flac', 0)
    run_copy([first])
    assert_equal({ PLAIN => md5(first) }, recorded)

    # Whatever its hash, the newcomer gets the suffix.
    second = variant('b.flac', 1)
    copier, = run_copy([first, second])
    assert_equal({ PLAIN => md5(first), suffixed(second) => md5(second) }, recorded)
    assert_equal first, copier.collisions.values.first.kept.source
  end

  def test_file_already_there_from_another_source
    gone = variant('gone.flac', 0)
    gone_md5 = md5(gone)
    run_copy([gone])
    File.delete(gone)

    newcomer = variant('new.flac', 1)
    copier, out, = run_copy([newcomer])
    assert_equal({ PLAIN => gone_md5, suffixed(newcomer) => md5(newcomer) }, recorded)
    assert_nil copier.collisions.values.first.kept
    assert_includes out, 'kept:    (the file already there, from another source)'
  end

  def test_older_output_without_a_tag_is_assumed_to_match
    # Outputs from before the MD5 tag: no record of their source at all.
    src = variant('a.flac', 0)
    out_path = File.join(@dest, PLAIN)
    FileUtils.mkdir_p(File.dirname(out_path))
    FileUtils.cp(fixture('untagged.flac', as: 'old.flac'), out_path)

    copier, = run_copy([src])
    assert_equal [PLAIN], all_files
    assert_empty copier.collisions
  end

  def test_older_output_is_matched_by_the_source_in_its_comment
    a = variant('a.flac', 0)
    b = variant('b.flac', 1)
    # Make an old-style output that says it came from whichever of a and b
    # would not win on hash order.
    owner = [a, b].max_by { |f| md5(f) }
    out_path = File.join(@dest, PLAIN)
    FileUtils.mkdir_p(File.dirname(out_path))
    FileUtils.cp(fixture('untagged.flac', as: 'old.flac'), out_path)
    TagLib::FileRef.open(out_path) do |f|
      f.tag.comment = "MediaFile source: #{owner}\n"
      f.save
    end

    copier, = run_copy([a, b])
    other = ([a, b] - [owner]).first
    assert_equal owner, copier.collisions.values.first.kept.source
    assert_equal [PLAIN, suffixed(other)].sort, all_files
  end

  def test_identical_files_are_still_duplicates_not_collisions
    a = fixture('tagged.flac', as: 'a.flac')
    b = fixture('tagged.flac', as: 'b.flac')
    copier, out, = run_copy([a, b])
    assert_equal [PLAIN], all_files
    assert_empty copier.collisions
    assert_match(/Same file with multiple names detected/, out)
  end

  def test_retagging_a_source_does_not_make_a_second_copy
    src = variant('a.flac', 0)
    run_copy([src])
    before = recorded
    # Tags that are not part of the name, as ReplayGain or cover-art tools
    # would change them.
    retag(src, genre: 'Retagged', comment: 'x' * 5000)
    _copier, out, = run_copy([src])
    assert_equal before, recorded
    assert_match(/1 already at the destination/, out)
  end

  def test_same_audio_with_different_tags_on_one_path_is_a_duplicate
    a = fixture('tagged.flac', as: 'a.flac')
    b = retag(fixture('tagged.flac', as: 'b.flac'), genre: 'Other')
    copier, out, = run_copy([a, b])
    assert_equal [PLAIN], all_files
    assert_empty copier.collisions
    assert_match(/Same file with multiple names detected/, out)
  end

  def test_same_audio_on_different_paths_is_copied_to_each
    # The same track on an album and on a compilation.
    album = fixture('tagged.flac', as: 'album.flac')
    compilation = retag(fixture('tagged.flac', as: 'comp.flac'), album: 'Greatest Hits')
    copier, = run_copy([album, compilation])
    assert_equal [PLAIN, 'Various/Greatest_Hits/2_03-Hello_World.flac'], all_files
    assert_empty copier.collisions
  end
end

class TestMusicCpCollisions < MediaFileTest
  def test_music_cp_keeps_both_and_reports
    fixture('tone_a.flac', as: 'a.flac')
    fixture('tone_b.flac', as: 'b.flac')
    out, err, status = Open3.capture3(RbConfig.ruby, '-I', File.expand_path('../lib', __dir__),
                                      File.expand_path('../bin/music_cp', __dir__),
                                      '-y', '--no-progress', '-c', '-t', '2', '-d', @dest, '-f', @src)
    assert status.success?, "#{out}\n#{err}"
    assert_equal 2, all_files.size
    assert_match(/Different files with the same destination, renamed/, out)
  end
end
