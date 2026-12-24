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
          write_id3v2(f.id3v2_tag(true), md5)
          f.save(TagLib::MPEG::File::ID3v2)
        end
      when :wav
        TagLib::RIFF::WAV::File.open(file) do |f|
          write_id3v2(f.id3v2_tag, md5)
          f.save
        end
      when :flac
        TagLib::FLAC::File.open(file) do |f|
          f.xiph_comment(true).add_field(KEY, md5, true)
          f.save
        end
      when :m4a
        TagLib::MP4::File.open(file) do |f|
          f.tag.item_map.insert(MP4_KEY, TagLib::MP4::Item.from_string_list([md5]))
          f.save
        end
      end
    end

    # The fingerprint recorded in file, or nil if there is none.
    def read(file)
      case type_of(file)
      when :mp3
        TagLib::MPEG::File.open(file) { |f| read_id3v2(f.id3v2_tag) }
      when :wav
        TagLib::RIFF::WAV::File.open(file) { |f| read_id3v2(f.id3v2_tag) }
      when :flac
        TagLib::FLAC::File.open(file) { |f| f.xiph_comment&.field_list_map&.dig(KEY)&.first }
      when :m4a
        TagLib::MP4::File.open(file) { |f| f.tag&.item_map&.[](MP4_KEY)&.to_string_list&.first }
      end
    end

    # The source path in the comment of an output made before the tag
    # existed, or nil.
    def read_comment_source(file)
      comment = TagLib::FileRef.open(file) { |f| f.null? ? nil : f.tag&.comment }
      comment&.[](COMMENT_SOURCE, 1)
    end

    def write_id3v2(tag, md5)
      tag.frame_list('TXXX').select { |f| f.description == KEY }.each { |f| tag.remove_frame(f) }
      frame = TagLib::ID3v2::UserTextIdentificationFrame.new(TagLib::String::UTF8)
      frame.description = KEY
      frame.text = md5
      tag.add_frame(frame)
    end

    def read_id3v2(tag)
      tag&.frame_list('TXXX')&.find { |f| f.description == KEY }&.field_list&.last
    end
  end
end
