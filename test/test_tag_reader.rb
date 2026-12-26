# frozen_string_literal: true

require_relative 'test_helper'

# Builders for tag layouts byte by byte, for cases TagLib does not write.
module TagBytes
  module_function

  def synchsafe(n)
    [(n >> 21) & 0x7f, (n >> 14) & 0x7f, (n >> 7) & 0x7f, n & 0x7f].pack('C4')
  end

  def unsync(data)
    data.b.gsub("\xFF".b, "\xFF\x00".b)
  end

  # An ID3v2 frame. flags are the two frame flag bytes.
  def frame(id, body, major: 4, flags: 0)
    size = major == 4 ? synchsafe(body.bytesize) : [body.bytesize].pack('N')
    id.b + size + [flags].pack('n') + body.b
  end

  # encoding 0: latin1, 1: UTF-16 with BOM, 2: UTF-16BE, 3: UTF-8
  def text(str, encoding)
    case encoding
    when 0 then str.encode('ISO-8859-1').b
    when 1 then "\xFF\xFE".b + str.encode('UTF-16LE').b
    when 2 then str.encode('UTF-16BE').b
    when 3 then str.encode('UTF-8').b
    end
  end

  def terminator(encoding)
    [1, 2].include?(encoding) ? "\0\0".b : "\0".b
  end

  def txxx(desc, value, encoding: 3, **opts)
    body = [encoding].pack('C') + text(desc, encoding) + terminator(encoding) + text(value, encoding)
    frame('TXXX', body, **opts)
  end

  def comm(value, encoding: 3, **opts)
    body = [encoding].pack('C') + 'eng'.b + text('', encoding) + terminator(encoding) + text(value, encoding)
    frame('COMM', body, **opts)
  end

  def id3v2(frames, major: 4, flags: 0, padding: 16)
    body = frames.join.b + ("\0".b * padding)
    "ID3".b + [major, 0, flags].pack('C3') + synchsafe(body.bytesize) + body
  end

  def atom(type, body)
    [8 + body.bytesize].pack('N') + type.b + body.b
  end

  def large_atom(type, body)
    [1].pack('N') + type.b + [16 + body.bytesize].pack('Q>') + body.b
  end

  # An m4a with our freeform tag and a comment.
  def m4a(md5:, comment:, meta_version: true, large_free: false)
    data = ->(value) { atom('data', [1, 0].pack('N2') + value.b) }
    freeform = atom('----', atom('mean', "\0\0\0\0com.apple.iTunes") +
                            atom('name', "\0\0\0\0#{MediaFile::SourceTag::KEY}") + data.call(md5))
    cmt = atom("\xA9cmt".b, data.call(comment))
    ilst = atom('ilst', freeform + cmt)
    hdlr = atom('hdlr', ("\0" * 8) + 'mdirappl' + ("\0" * 9))
    meta = atom('meta', (meta_version ? "\0\0\0\0" : '') + hdlr + ilst)
    moov = atom('moov', atom('mvhd', "\0" * 100) + atom('udta', meta))
    free = large_free ? large_atom('free', 'x' * 20) : atom('free', 'x' * 20)
    atom('ftyp', 'M4A ' + "\0\0\0\0") + free + atom('mdat', 'audio' * 50) + moov
  end

  def riff_chunk(id, body)
    body = body.b
    id.b + [body.bytesize].pack('V') + body + (body.bytesize.odd? ? "\0".b : ''.b)
  end

  def wav(chunks)
    fmt = riff_chunk('fmt ', [1, 1, 8000, 16_000, 2, 16].pack('v2V2v2'))
    body = 'WAVE'.b + fmt + riff_chunk('data', "\0" * 100) + chunks.join.b
    'RIFF'.b + [body.bytesize].pack('V') + body
  end
end

class TestTagReader < MediaFileTest
  R = MediaFile::TagReader
  KEY = MediaFile::SourceTag::KEY

  def write(name, bytes)
    path = File.join(@src, name)
    File.binwrite(path, bytes)
    path
  end

  # MP3 bytes: an ID3v2 tag followed by something that is not a tag.
  def mp3(tag)
    tag + ("\xFF\xFB\x90\x00".b * 64)
  end

  def set_comment(path, comment)
    TagLib::FileRef.open(path) do |f|
      f.tag.comment = comment
      f.save
    end
  end

  # --- against what TagLib writes and reads ---------------------------

  %w[tagged.flac tagged.mp3 tagged.m4a plain.wav].each do |name|
    define_method("test_agrees_with_taglib_on_#{name.tr('.', '_')}") do
      path = fixture(name)
      set_comment(path, "MediaFile source: /music/#{name}\nTranscoded by MediaFile")
      MediaFile::SourceTag.write(path, '0123456789abcdef0123456789abcdef')
      taglib_comment = TagLib::FileRef.open(path) { |f| f.tag.comment }

      tags = R.read(path)
      assert_equal '0123456789abcdef0123456789abcdef', tags.audio_md5
      assert_includes tags.comments, taglib_comment
      assert_equal "/music/#{name}", tags.comment_source
    end
  end

  def test_copied_outputs_are_read_the_same_as_before
    { 'tagged.flac' => { flac: :mp3 }, 'tagged.m4a' => {}, 'plain.wav' => { wav: :flac } }.each do |name, table|
      src = fixture(name)
      mf = media(src)
      quietly { mf.copy(transcode_table: table) }
      tags = R.read(mf.out_path(transcode_table: table))
      assert_equal mf.fingerprint, tags.audio_md5, name
      assert_equal src, tags.comment_source, name
    end
  end

  def test_does_not_use_taglib
    path = fixture('tagged.flac')
    MediaFile::SourceTag.write(path, 'abc')
    calls = 0
    trace = TracePoint.new(:call) { |tp| calls += 1 if tp.method_id == :capture }
    trace.enable { R.read(path) }
    assert_equal 0, calls
  end

  def test_works_on_a_read_only_file
    path = fixture('tagged.mp3')
    MediaFile::SourceTag.write(path, 'abc')
    File.chmod(0o444, path)
    assert_equal 'abc', R.read(path).audio_md5
  end

  # --- ID3v2 layouts --------------------------------------------------

  def test_id3v2_4
    path = write('a.mp3', mp3(TagBytes.id3v2([TagBytes.txxx('OTHER', 'x'), TagBytes.txxx(KEY, 'md5'),
                                              TagBytes.comm('MediaFile source: /a.flac')])))
    tags = R.read(path)
    assert_equal 'md5', tags.audio_md5
    assert_equal '/a.flac', tags.comment_source
  end

  def test_id3v2_3_with_unsynchronisation
    # \xFF bytes in the tag are followed by an inserted \x00 on disk.
    frames = [TagBytes.txxx(KEY, "md5\u00FF\u00E0", encoding: 0, major: 3),
              TagBytes.comm("MediaFile source: /\u00FF.flac", encoding: 0, major: 3)]
    raw = TagBytes.id3v2(frames, major: 3)
    body = TagBytes.unsync(raw.byteslice(10..))
    tag = raw.byteslice(0, 5) + [0x80].pack('C') + TagBytes.synchsafe(body.bytesize) + body
    assert_includes tag, "\xFF\x00".b
    tags = R.read(write('u.mp3', mp3(tag)))
    assert_equal "md5\u00FF\u00E0", tags.audio_md5
    assert_equal "/\u00FF.flac", tags.comment_source
  end

  def test_id3v2_4_frame_unsynchronisation_and_data_length
    body = [3].pack('C') + "#{KEY}\0md5\u00FF".b
    framed = [body.bytesize].pack('N') + TagBytes.unsync(body) # data length indicator, then the data
    frame = 'TXXX'.b + TagBytes.synchsafe(framed.bytesize) + [0x0003].pack('n') + framed
    assert_equal "md5\u00FF", R.read(write('f.mp3', mp3(TagBytes.id3v2([frame])))).audio_md5
  end

  def test_utf16_text
    [1, 2].each do |encoding|
      path = write("utf16_#{encoding}.mp3",
                   mp3(TagBytes.id3v2([TagBytes.txxx(KEY, 'Déjà md5', encoding: encoding),
                                       TagBytes.comm('MediaFile source: /Beyoncé.flac', encoding: encoding)])))
      tags = R.read(path)
      assert_equal 'Déjà md5', tags.audio_md5, "encoding #{encoding}"
      assert_equal '/Beyoncé.flac', tags.comment_source, "encoding #{encoding}"
    end
  end

  def test_extended_headers
    { 3 => [6].pack('N') + ("\0" * 6), 4 => TagBytes.synchsafe(6) + "\x01\x00".b }.each do |major, ext|
      frames = [TagBytes.txxx(KEY, "md5-#{major}", major: major)]
      raw = TagBytes.id3v2(frames, major: major)
      body = ext.b + raw.byteslice(10..)
      tag = raw.byteslice(0, 5) + "\x40".b + TagBytes.synchsafe(body.bytesize) + body
      assert_equal "md5-#{major}", R.read(write("ext#{major}.mp3", mp3(tag))).audio_md5
    end
  end

  def test_compressed_frames_are_skipped
    frames = [TagBytes.txxx(KEY, 'zipped', flags: 0x0008), TagBytes.txxx(KEY, 'plain')]
    assert_equal 'plain', R.read(write('z.mp3', mp3(TagBytes.id3v2(frames)))).audio_md5
  end

  def test_id3v2_2_gives_no_tags
    tag = "ID3\x02\x00\x00".b + TagBytes.synchsafe(20) + ("TXX\x00\x00\x05\x00abcd" + ("\0" * 10)).b
    assert_equal R::NONE, R.read(write('old.mp3', mp3(tag)))
  end

  # --- other containers -----------------------------------------------

  %w[ID3\  id3\ ].each do |id|
    define_method("test_wav_#{id.strip}_chunk_and_info_comment") do
      id3 = TagBytes.id3v2([TagBytes.txxx(KEY, 'wav md5')])
      info = TagBytes.riff_chunk('LIST', 'INFO'.b + TagBytes.riff_chunk('ICMT', "MediaFile source: /w.wav\0"))
      tags = R.read(write('w.wav', TagBytes.wav([info, TagBytes.riff_chunk(id, id3)])))
      assert_equal 'wav md5', tags.audio_md5
      assert_equal '/w.wav', tags.comment_source
    end
  end

  def test_flac_after_an_id3v2_tag_and_lowercase_key
    path = fixture('tagged.flac')
    TagLib::FLAC::File.open(path) do |f|
      f.xiph_comment.add_field(KEY.downcase, 'lower', true)
      f.save
    end
    data = File.binread(path)
    path2 = write('id3first.flac', TagBytes.id3v2([TagBytes.txxx('X', 'y')]) + data)
    assert_equal 'lower', R.read(path2).audio_md5
  end

  def test_m4a_with_and_without_meta_version
    [true, false].each do |version|
      path = write("m#{version}.m4a", TagBytes.m4a(md5: 'm4a md5', comment: 'MediaFile source: /m.m4a',
                                                    meta_version: version))
      tags = R.read(path)
      assert_equal 'm4a md5', tags.audio_md5, "meta version #{version}"
      assert_equal '/m.m4a', tags.comment_source, "meta version #{version}"
    end
  end

  def test_m4a_after_a_64_bit_atom
    path = write('large.m4a', TagBytes.m4a(md5: 'big', comment: 'c', large_free: true))
    assert_equal 'big', R.read(path).audio_md5
  end

  # --- damaged files --------------------------------------------------

  def test_damaged_or_truncated_files_give_no_tags
    good = {
      'mp3' => mp3(TagBytes.id3v2([TagBytes.txxx(KEY, 'x')])),
      'm4a' => TagBytes.m4a(md5: 'x', comment: 'c'),
      'wav' => TagBytes.wav([TagBytes.riff_chunk('id3 ', TagBytes.id3v2([TagBytes.txxx(KEY, 'x')]))]),
      'flac' => File.binread(fixture('tagged.flac'))
    }
    rng = Random.new(1234)
    good.each do |ext, bytes|
      [bytes.byteslice(0, bytes.bytesize / 3), bytes.byteslice(0, 9), '', rng.bytes(500)].each_with_index do |broken, i|
        path = write("broken#{i}.#{ext}", broken)
        tags = R.read(path)
        assert_kind_of R::Tags, tags, "#{ext} case #{i}"
      end
    end
  end

  def test_unknown_type_gives_no_tags
    assert_equal R::NONE, R.read(write('x.ogg', 'OggS' * 10))
  end
end
