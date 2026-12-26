# vim:et sw=2 ts=2

require 'mediafile'

module MediaFile
  # Records which source an output was made from, as the source's audio
  # fingerprint (see Fingerprint) in a custom tag, so a later run can tell
  # whether a file already at the destination came from the same audio or
  # from a different one.
  module SourceTag
    KEY = 'MEDIAFILE_AUDIO_MD5'
    MP4_KEY = "----:com.apple.iTunes:#{KEY}"
    # Outputs from versions before the tag existed only have this line in
    # their comment.
    COMMENT_SOURCE = /^MediaFile source: (.+)$/

    module_function

    def type_of(file)
      file[/(\w+)$/].downcase.to_sym
    end

    def write(file, md5)
      case type_of(file)
      when :mp3
        TagLib::MPEG::File.open(file) do |f|
          set_id3v2(f.id3v2_tag(true), md5)
          f.save(TagLib::MPEG::File::ID3v2)
        end
      when :wav
        TagLib::RIFF::WAV::File.open(file) do |f|
          set_id3v2(f.id3v2_tag, md5)
          f.save
        end
      when :flac
        TagLib::FLAC::File.open(file) do |f|
          set_xiph(f.xiph_comment(true), md5)
          f.save
        end
      when :m4a
        TagLib::MP4::File.open(file) do |f|
          set_mp4(f.tag, md5)
          f.save
        end
      end
    end

    # Set the tag on an open file's tag, replacing any there; the caller
    # saves. For setting it along with other tags in one save.
    def set_id3v2(tag, md5)
      tag.frame_list('TXXX').select { |f| f.description == KEY }.each { |f| tag.remove_frame(f) }
      frame = TagLib::ID3v2::UserTextIdentificationFrame.new(TagLib::String::UTF8)
      frame.description = KEY
      frame.text = md5
      tag.add_frame(frame)
    end

    def set_xiph(xiph, md5)
      xiph.add_field(KEY, md5, true)
    end

    def set_mp4(tag, md5)
      tag.item_map.insert(MP4_KEY, TagLib::MP4::Item.from_string_list([md5]))
    end

    # The fingerprint recorded in file, or nil if there is none. Read
    # without TagLib, read-only (see TagReader).
    def read(file)
      TagReader.read(file).audio_md5
    end

    # The source path in the comment of an output made before the tag
    # existed, or nil.
    def read_comment_source(file)
      TagReader.read(file).comment_source
    end
  end
end
