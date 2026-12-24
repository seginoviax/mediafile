# frozen_string_literal: true

require_relative 'test_helper'

class TestFingerprint < MediaFileTest
  FP = MediaFile::Fingerprint

  def cover
    @cover ||= File.binread(File.join(Fixtures.root, 'cover.jpg'))
  end

  # Change tags that are not part of the audio, the way taggers do: a new
  # genre, a long comment (so the tag block grows), and cover art.
  def retag(path)
    case File.extname(path)
    when '.mp3'
      TagLib::MPEG::File.open(path) do |f|
        tag = f.id3v2_tag(true)
        tag.genre = 'Retagged'
        tag.comment = 'x' * 5000
        apic = TagLib::ID3v2::AttachedPictureFrame.new
        apic.mime_type = 'image/jpeg'
        apic.type = TagLib::ID3v2::AttachedPictureFrame::FrontCover
        apic.picture = cover
        tag.add_frame(apic)
        f.save(TagLib::MPEG::File::ID3v2)
      end
    when '.wav'
      TagLib::RIFF::WAV::File.open(path) do |f|
        f.id3v2_tag.genre = 'Retagged'
        f.id3v2_tag.comment = 'x' * 5000
        f.save
      end
    when '.flac'
      TagLib::FLAC::File.open(path) do |f|
        f.xiph_comment(true).genre = 'Retagged'
        f.xiph_comment.comment = 'x' * 5000
        f.save
      end
      Fixtures.embed_flac_cover(path, cover)
    when '.m4a'
      TagLib::MP4::File.open(path) do |f|
        f.tag.genre = 'Retagged'
        f.tag.comment = 'x' * 5000
        f.save
      end
    end
  end

  %w[tagged.flac tagged.mp3 tagged.m4a plain.wav].each do |name|
    define_method("test_retagging_keeps_the_fingerprint_of_#{name.tr('.', '_')}") do
      path = fixture(name)
      before = FP.of(path)
      whole = FP.whole_file(path)
      retag(path)
      refute_equal whole, FP.whole_file(path), 'the retag should have changed the file'
      assert_equal before, FP.of(path)
    end
  end

  def test_different_audio_gives_a_different_fingerprint
    prints = Fixtures::TONES.map { |t| FP.of(fixture("#{t}.flac")) }
    assert_equal prints.size, prints.uniq.size
  end

  def test_flac_matches_a_wav_of_the_same_audio
    assert_equal FP.of(fixture('plain.wav')), FP.of(fixture('tagged.flac'))
  end

  def test_flac_without_a_header_md5_uses_the_whole_file
    path = fixture('no_header_md5.flac')
    assert_equal Digest::MD5.file(path).hexdigest, FP.of(path)
  end

  def test_mp3_ignores_ape_and_id3v1_tags_at_the_end
    path = fixture('tagged.mp3')
    before = FP.of(path)
    TagLib::MPEG::File.open(path) do |f|
      f.id3v1_tag(true).title = 'Version one'
      f.save(TagLib::MPEG::File::AllTags)
    end
    assert_equal 'TAG', File.binread(path, 3, File.size(path) - 128)
    assert_equal before, FP.of(path), 'ID3v1'

    # Insert an APEv2 tag (taglib-ruby cannot write one) before the ID3v1.
    data = File.binread(path)
    File.binwrite(path, data[0...-128] + ape_tag('Title' => 'Ape') + data[-128..])
    assert_equal before, FP.of(path), 'APEv2 and ID3v1'
  end

  # A minimal APEv2 tag, with header and footer.
  def ape_tag(items)
    body = items.map { |k, v| [v.bytesize, 0].pack('V2') + k + "\0" + v }.join
    size = body.bytesize + 32
    has_header = 1 << 31
    block = ->(flags) { 'APETAGEX' + [2000, size, items.size, flags].pack('V4') + ("\0" * 8) }
    block.call(has_header | (1 << 29)) + body + block.call(has_header)
  end

  def test_unknown_or_damaged_files_use_the_whole_file
    corrupt = fixture('corrupt.flac')
    assert_equal Digest::MD5.file(corrupt).hexdigest, FP.of(corrupt)
    junk = File.join(@src, 'junk.mp3')
    File.binwrite(junk, 'not audio' * 100)
    _out, err = capture_io { assert_equal Digest::MD5.file(junk).hexdigest, FP.of(junk) }
    assert_match(/TagLib warning for #{Regexp.escape(junk)}: /, err)
    m4a = File.join(@src, 'junk.m4a')
    File.binwrite(m4a, "\x00\x00\x00\x08free" + ('x' * 50))
    assert_equal Digest::MD5.file(m4a).hexdigest, FP.of(m4a)
  end

  def test_unreadable_file_raises
    path = unreadable_fixture('tagged.mp3')
    assert_raises(Errno::EACCES) { FP.of(path) }
  end

  def test_md5sum_and_ruby_agree
    skip 'md5sum or head is not installed' unless MediaFile::MD5SUM && MediaFile::HEAD
    %w[tagged.mp3 tagged.m4a plain.wav].each do |name|
      path = fixture(name, as: "-n odd #{name}")
      ranges = FP.audio_ranges(path, name[/\w+$/].to_sym)
      assert_equal 1, ranges.size
      assert_equal FP.openssl_ranges(path, ranges), FP.md5sum_range(path, *ranges.first), name
      whole = [[0, File.size(path)]]
      assert_equal FP.openssl_ranges(path, whole), FP.md5sum_range(path, *whole.first), name
    end
  end
end
