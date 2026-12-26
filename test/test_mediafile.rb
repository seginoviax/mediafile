# frozen_string_literal: true

require_relative 'test_helper'

# Reading tags and working out where a file will be copied to.
class TestMediaFileTags < MediaFileTest
  EXPECTED = {
    title: 'Hello World', artist: 'Some Artist', album: 'Great Album',
    album_artist: 'Various', track: 3, year: 2020, disc_number: 2
  }.freeze

  def tags_of(mf)
    EXPECTED.keys.to_h { |k| [k, mf.send(k)] }
  end

  %w[flac mp3 m4a].each do |ext|
    define_method("test_reads_tags_from_#{ext}") do
      mf = media(fixture("tagged.#{ext}"))
      assert_equal EXPECTED, tags_of(mf)
      assert_equal ext.to_sym, mf.type
    end
  end

  def test_tag_readers_are_private
    mf = media(fixture('tagged.flac'))
    %i[album artist album_artist title genre year track comment disc_number disc_total].each do |reader|
      assert MediaFile::MediaFile.private_method_defined?(reader), "#{reader} should be private"
      assert_raises(NoMethodError) { mf.public_send(reader) }
    end
  end

  def test_public_api
    assert_equal %i[base_dir copy disposition fingerprint name name_suffix name_suffix= out_path source source_md5 to_s
                    type],
                 MediaFile::MediaFile.public_instance_methods(false).sort
  end

  def test_untagged_wav_has_empty_tags
    mf = media(fixture('plain.wav'))
    assert_nil mf.send(:title)
    assert_nil mf.send(:artist)
    assert_equal 0, mf.send(:track)
  end

  def test_album_artist_falls_back_to_artist
    mf = media(fixture('single_disc.flac'))
    assert_equal 'Some Artist', mf.send(:album_artist)
  end

  def test_force_album_artist_overrides_tags
    mf = media(fixture('tagged.flac'), force_album_artist: 'Forced')
    assert_equal 'Forced', mf.send(:album_artist)
  end

  def test_comment_records_the_source
    path = fixture('tagged.flac')
    assert_includes media(path).send(:comment), "MediaFile source: #{path}"
  end

  def test_type_is_lowercased_extension
    assert_equal :flac, media(fixture('tagged.flac', as: 'LOUD.FLAC')).type
  end

  def test_finds_cover_jpg_next_to_the_file
    with = media(File.join(fixture_dir('with_folder_cover'), 'song.flac'))
    without = media(fixture('tagged.flac'))
    assert_equal File.join(@src, 'with_folder_cover', 'cover.jpg'), with.instance_variable_get(:@cover)
    assert_nil without.instance_variable_get(:@cover)
  end

  def test_starts_pending
    assert_equal 'pending', media(fixture('tagged.flac')).disposition
  end
end

class TestMediaFileOutPath < MediaFileTest
  def out(name, as: File.basename(name), transcode_table: {}, **opts)
    media(fixture(name, as: as), **opts).out_path(transcode_table: transcode_table)
  end

  def test_multi_disc_name_includes_disc_and_track
    assert_equal File.join(@dest, 'Various', 'Great_Album', '2_03-Hello_World.flac'), out('tagged.flac')
  end

  def test_single_disc_album_leaves_out_the_disc
    assert_equal File.join(@dest, 'Some_Artist', 'Great_Album', '03-Hello_World.flac'), out('single_disc.flac')
  end

  def test_title_without_track
    assert_equal File.join(@dest, 'UNKNOWN', 'UNKNOWN', 'Only_A_Title.flac'), out('title_only.flac')
  end

  def test_no_tags_uses_the_file_name
    assert_equal File.join(@dest, 'UNKNOWN', 'UNKNOWN', 'My_Song.flac'),
                 out('untagged.flac', as: 'my song.flac')
  end

  def test_extension_follows_the_transcode_table
    assert out('tagged.flac', transcode_table: { flac: :mp3 }).end_with?('2_03-Hello_World.mp3')
    assert out('tagged.mp3', transcode_table: { flac: :mp3 }).end_with?('2_03-Hello_World.mp3')
  end

  def test_force_album_artist_changes_the_folder
    assert_equal File.join(@dest, 'Forced', 'Great_Album', '2_03-Hello_World.flac'),
                 out('tagged.flac', force_album_artist: 'Forced')
  end

  def test_base_dir_can_be_overridden
    mf = media(fixture('tagged.flac'))
    assert mf.out_path(base_dir: '/elsewhere').start_with?('/elsewhere/Various/')
  end
end

# Copying and transcoding single files.
class TestMediaFileCopy < MediaFileTest
  def test_plain_copy_keeps_format_and_tags
    mf = media(fixture('tagged.flac'))
    quietly { mf.copy }
    out = File.join(@dest, 'Various', 'Great_Album', '2_03-Hello_World.flac')
    assert_equal ['Various/Great_Album/2_03-Hello_World.flac'], all_files
    assert_equal 'copied', mf.disposition
    assert_equal 'Hello World', basic_tags(out)[:title]
  end

  def test_copy_records_the_source_in_the_comment
    src = fixture('tagged.flac')
    mf = media(src)
    quietly { mf.copy }
    comment = TagLib::FileRef.open(mf.out_path) { |f| f.tag.comment }
    assert_includes comment, "MediaFile source: #{src}"
  end

  def test_flac_to_mp3_keeps_tags_and_cover
    mf = media(fixture('tagged.flac'))
    quietly { mf.copy(transcode_table: { flac: :mp3 }) }
    out = mf.out_path(transcode_table: { flac: :mp3 })

    assert_equal 'transcoded', mf.disposition
    assert_equal ['Various/Great_Album/2_03-Hello_World.mp3'], all_files
    assert_equal({ title: 'Hello World', artist: 'Some Artist', album: 'Great Album', track: 3, year: 2020 },
                 basic_tags(out))
    assert_equal 'Various', mp3_frame(out, 'TPE2')
    assert_equal '2', mp3_frame(out, 'TPOS')
    assert mp3_has_cover?(out), 'expected the embedded flac cover to be carried over'
  end

  def test_m4a_to_mp3
    mf = media(fixture('tagged.m4a'))
    quietly { mf.copy(transcode_table: { m4a: :mp3 }) }
    out = mf.out_path(transcode_table: { m4a: :mp3 })
    assert_equal 'Hello World', basic_tags(out)[:title]
    assert mp3_has_cover?(out)
  end

  def test_wav_to_mp3_titles_the_file_after_its_name
    mf = media(fixture('plain.wav', as: 'my_song.wav'))
    quietly { mf.copy(transcode_table: { wav: :mp3 }) }
    assert_equal ['UNKNOWN/UNKNOWN/My_Song.mp3'], all_files
    assert_equal 'my song', basic_tags(File.join(@dest, 'UNKNOWN/UNKNOWN/My_Song.mp3'))[:title]
  end

  def test_wav_to_flac
    mf = media(fixture('plain.wav'))
    quietly { mf.copy(transcode_table: { wav: :flac }) }
    out = File.join(@dest, 'UNKNOWN', 'UNKNOWN', 'Plain.flac')
    assert_path_exists out
    assert_equal 'fLaC', File.binread(out, 4)
  end

  def test_m4a_to_flac_keeps_tags_and_cover
    mf = media(fixture('tagged.m4a'))
    quietly { mf.copy(transcode_table: { m4a: :flac }) }
    out = mf.out_path(transcode_table: { m4a: :flac })
    assert_equal File.join(@dest, 'Various', 'Great_Album', '2_03-Hello_World.flac'), out
    assert_equal({ title: 'Hello World', artist: 'Some Artist', album: 'Great Album', track: 3, year: 2020 },
                 basic_tags(out))
    TagLib::FLAC::File.open(out) do |f|
      assert_equal ['Various'], f.xiph_comment.field_list_map['ALBUMARTIST']
      assert_equal ['2'], f.xiph_comment.field_list_map['DISCNUMBER']
      assert(f.picture_list.any? { |p| p.type == TagLib::FLAC::Picture::FrontCover })
    end
  end

  def test_folder_cover_is_embedded
    mf = media(File.join(fixture_dir('with_folder_cover'), 'song.flac'))
    quietly { mf.copy(transcode_table: { flac: :mp3 }) }
    assert mp3_has_cover?(mf.out_path(transcode_table: { flac: :mp3 }))
  end

  def test_force_album_artist_is_written
    mf = media(fixture('tagged.flac'), force_album_artist: 'Forced')
    quietly { mf.copy(transcode_table: { flac: :mp3 }) }
    out = mf.out_path(transcode_table: { flac: :mp3 })
    assert_equal File.join(@dest, 'Forced', 'Great_Album', '2_03-Hello_World.mp3'), out
    assert_equal 'Forced', mp3_frame(out, 'TPE2')
  end

  # The forced album artist replaces the source's, rather than being added
  # alongside it, whatever the output format.
  def test_force_album_artist_replaces_the_album_artist
    [['tagged.flac', { flac: :mp3 }], ['tagged.mp3', {}], ['tagged.flac', {}], ['tagged.m4a', {}]].each do |name, table|
      mf = media(fixture(name), force_album_artist: 'Forced')
      quietly { mf.copy(transcode_table: table) }
      out = mf.out_path(transcode_table: table)
      assert_equal ['Forced'], album_artists(out), "#{name} #{table}"
    end
  end

  def test_existing_destination_is_not_overwritten
    mf = media(fixture('tagged.flac'))
    out = mf.out_path
    FileUtils.mkdir_p(File.dirname(out))
    File.write(out, 'already here')
    quietly { mf.copy }
    assert_equal 'already here', File.read(out)
    assert_equal 'pending', mf.disposition
  end

  def test_failed_transcode_raises_and_leaves_nothing_behind
    mf = media(fixture('corrupt.flac'))
    err = assert_raises(RuntimeError) { quietly { mf.copy(transcode_table: { flac: :mp3 }) } }
    assert_match(/Error transcoding .*corrupt\.flac/, err.message)
    assert_empty all_files
  end

  def test_no_temp_files_are_left
    mf = media(fixture('tagged.flac'))
    quietly { mf.copy(transcode_table: { flac: :mp3 }) }
    assert_empty(all_files.select { |f| File.basename(f).start_with?('.') })
  end

  # Opening a file for writing is slow on some drives, so every tag goes
  # on in one TagLib open of the output.
  def test_each_output_is_opened_by_taglib_once
    opens = Hash.new(0)
    counter = Module.new do
      define_method(:capture) do |path, &blk|
        opens[path] += 1
        super(path, &blk)
      end
    end
    MediaFile::TagLibWarnings.singleton_class.prepend(counter)
    cases = [['tagged.flac', { flac: :mp3 }, 'Forced'], ['tagged.flac', {}, 'Forced'], ['tagged.m4a', {}, nil],
             [File.join(fixture_dir('with_folder_cover'), 'song.flac'), {}, nil], ['plain.wav', { wav: :mp3 }, nil],
             ['plain.wav', {}, nil]]
    cases.each_with_index do |(name, table, aa), i|
      src = File.absolute_path?(name) ? name : fixture(name)
      mf = MediaFile::MediaFile.new(src, base_dir: File.join(@dest, i.to_s), force_album_artist: aa)
      opens.clear
      quietly { mf.copy(transcode_table: table) }
      outputs = opens.reject { |path, _| path == src || path.start_with?(File.dirname(src)) }
      assert_equal [1], outputs.values, "#{name} #{table}: #{outputs}"
    end
  ensure
    # A prepended module cannot be removed; make it pass through.
    counter&.send(:define_method, :capture) { |path, &blk| super(path, &blk) }
  end

  def album_artists(file)
    case file
    when /\.mp3$/
      TagLib::MPEG::File.open(file) { |f| f.id3v2_tag.frame_list('TPE2').map(&:to_s) }
    when /\.flac$/
      TagLib::FLAC::File.open(file) do |f|
        map = f.xiph_comment.field_list_map
        %w[ALBUMARTIST ALBUM\ ARTIST ALBUM_ARTIST].flat_map { |k| map[k] || [] }.uniq
      end
    when /\.m4a$/
      TagLib::MP4::File.open(file) { |f| f.tag.item_map['aART'].to_string_list }
    end
  end

  def test_wav_cover_notice_only_shows_when_verbose
    quiet = quietly { media(fixture('plain.wav')).copy(transcode_table: { wav: :mp3 }) }
    refute_match(/cover art/i, quiet)

    # A new destination: one process never copies to the same path twice.
    loud_dest = File.join(@tmp, 'dest2')
    loud = quietly do
      MediaFile::MediaFile.new(fixture('plain.wav'), base_dir: loud_dest, verbose: true)
                          .copy(transcode_table: { wav: :mp3 })
    end
    assert_match(/INFO: .*Cover art is not supported for wav files/, loud)
    refute_match(/ERROR/, loud)
  end
end
