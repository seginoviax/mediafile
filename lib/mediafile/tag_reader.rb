# vim:et sw=2 ts=2

require 'mediafile'

module MediaFile
  # Reads the two things planning needs from a file already at the
  # destination: the MEDIAFILE_AUDIO_MD5 tag, and the comments (where older
  # outputs record "MediaFile source: <path>").
  #
  # This does not use TagLib. TagLib opens every file for writing, even
  # just to read it, and on a FAT drive mounted with "flush" each close of
  # a file opened for writing flushes the drive and sleeps for a tenth of a
  # second. TagLib calls also take turns (see TagLibWarnings). Reading
  # here opens the file read-only, so many files can be checked at once.
  #
  # Supported: ID3v2.3 and 2.4 (mp3, and the "id3 " chunk of a wav), the
  # RIFF INFO comment of a wav, flac Vorbis comments, and m4a ilst items.
  # Anything else gives no tags.
  module TagReader
    Tags = Struct.new(:audio_md5, :comments) do
      # The source path from an older output's comment, or nil.
      def comment_source
        comments.each do |comment|
          source = comment[SourceTag::COMMENT_SOURCE, 1]
          return source if source
        end
        nil
      end
    end

    NONE = Tags.new(nil, [].freeze).freeze
    # Larger than any tag block worth reading.
    MAX_BLOCK = 64 * 1024 * 1024
    MP4_COMMENT = "\xA9cmt".b
    MP4_FREEFORM = '----'.b

    module_function

    def read(path)
      File.open(path, 'rb') do |io|
        case SourceTag.type_of(path)
        when :mp3 then id3v2(read_id3v2(io, 0))
        when :wav then riff(io)
        when :flac then flac(io)
        when :m4a then mp4(io)
        end
      end || NONE
    end

    # --- ID3v2 -------------------------------------------------------

    def synchsafe(bytes)
      bytes.bytes.reduce(0) { |n, b| (n << 7) | (b & 0x7f) }
    end

    # [header, body] of the ID3v2 tag at offset, or nil.
    def read_id3v2(io, offset)
      io.seek(offset)
      head = io.read(10)
      return nil unless head&.bytesize == 10 && head.start_with?('ID3')
      size = synchsafe(head[6, 4])
      return nil if size > MAX_BLOCK
      body = io.read(size)
      [head, body] if body&.bytesize == size
    end

    def unsync(data)
      data.gsub("\xFF\x00".b, "\xFF".b)
    end

    def id3v2(tag)
      return nil unless tag
      head, data = tag
      major = head.getbyte(3)
      flags = head.getbyte(5)
      return nil unless [3, 4].include?(major)
      data = unsync(data) if major == 3 && flags.anybits?(0x80)
      pos = 0
      if flags.anybits?(0x40) # extended header
        pos = major == 3 ? data.byteslice(0, 4).unpack1('N') + 4 : synchsafe(data.byteslice(0, 4))
      end

      md5 = nil
      comments = []
      while pos + 10 <= data.bytesize
        id = data.byteslice(pos, 4)
        break unless id.match?(/\A[A-Z0-9]{4}\z/) # padding
        raw = data.byteslice(pos + 4, 4)
        size = major == 4 ? synchsafe(raw) : raw.unpack1('N')
        frame_flags = data.byteslice(pos + 8, 2).unpack1('n')
        body = data.byteslice(pos + 10, size)
        pos += 10 + size
        break unless body&.bytesize == size
        body = id3v2_frame_body(body, major, frame_flags)
        next unless body

        case id
        when 'TXXX'
          desc, value = split_text(body.getbyte(0), body.byteslice(1..))
          md5 ||= value if desc == SourceTag::KEY
        when 'COMM'
          # encoding, 3-byte language, description, text
          _desc, text = split_text(body.getbyte(0), body.byteslice(4..))
          comments << text if text
        end
      end
      Tags.new(md5, comments)
    end

    # The frame's data, or nil for frames that cannot be read here.
    def id3v2_frame_body(body, major, flags)
      if major == 4
        return nil if flags.anybits?(0x000C) # compressed or encrypted
        body = body.byteslice(1..) if flags.anybits?(0x0040) # group id
        body = body.byteslice(4..) if flags.anybits?(0x0001) # data length
        body = unsync(body) if flags.anybits?(0x0002)
      else
        return nil if flags.anybits?(0x00C0) # compressed or encrypted
        body = body.byteslice(1..) if flags.anybits?(0x0020) # group id
      end
      body if body && !body.empty?
    end

    ENCODINGS = {
      0 => ['ISO-8859-1', 1],
      1 => ['UTF-16', 2], # with a byte order mark
      2 => ['UTF-16BE', 2],
      3 => ['UTF-8', 1]
    }.freeze

    # The first two strings of an ID3v2 text field, as UTF-8.
    def split_text(encoding_byte, bytes)
      encoding, width = ENCODINGS[encoding_byte]
      return [nil, nil] unless encoding && bytes
      first, rest = split_at_terminator(bytes, width)
      second, = split_at_terminator(rest, width) if rest
      [decode(first, encoding), second && decode(second, encoding)]
    end

    def split_at_terminator(bytes, width)
      terminator = "\0".b * width
      i = 0
      while i + width <= bytes.bytesize
        return [bytes.byteslice(0, i), bytes.byteslice((i + width)..)] if bytes.byteslice(i, width) == terminator
        i += width
      end
      [bytes, nil]
    end

    def decode(bytes, encoding)
      bytes.dup.force_encoding(encoding).encode('UTF-8', invalid: :replace, undef: :replace)
    rescue EncodingError
      bytes.dup.force_encoding('UTF-8').scrub
    end

    # --- RIFF (wav) --------------------------------------------------

    def riff(io)
      riff, _size, wave = io.read(12)&.unpack('a4Va4')
      return nil unless riff == 'RIFF' && wave == 'WAVE'
      md5 = nil
      comments = []
      pos = 12
      size = io.size
      while pos + 8 <= size
        io.seek(pos)
        id, len = io.read(8).unpack('a4V')
        break if pos + 8 + len > size
        case id.downcase
        when 'id3 '
          tags = id3v2(read_id3v2(io, pos + 8))
          if tags
            md5 ||= tags.audio_md5
            comments.concat(tags.comments)
          end
        when 'list'
          comments.concat(riff_info_comments(io, pos + 8, len)) if len <= MAX_BLOCK
        end
        pos += 8 + len + (len & 1)
      end
      Tags.new(md5, comments)
    end

    def riff_info_comments(io, offset, len)
      io.seek(offset)
      data = io.read(len).to_s
      return [] unless data.start_with?('INFO')
      found = []
      pos = 4
      while pos + 8 <= data.bytesize
        id, size = data.byteslice(pos, 8).unpack('a4V')
        value = data.byteslice(pos + 8, size)
        found << value.delete("\0").force_encoding('UTF-8').scrub if id == 'ICMT' && value
        pos += 8 + size + (size & 1)
      end
      found
    end

    # --- flac --------------------------------------------------------

    def flac(io)
      # A flac file may start with an ID3v2 tag.
      start = 0
      if (tag = read_id3v2(io, 0))
        start = 10 + tag.last.bytesize
        start += 10 if tag.first.getbyte(5).anybits?(0x10) # footer
      end
      io.seek(start)
      return nil unless io.read(4) == 'fLaC'
      loop do
        header = io.read(4)
        break unless header&.bytesize == 4
        type = header.getbyte(0) & 0x7f
        len = ("\0".b + header.byteslice(1, 3)).unpack1('N')
        return vorbis_comments(io.read(len).to_s) if type == 4
        break if header.getbyte(0).anybits?(0x80) # last block
        io.seek(len, IO::SEEK_CUR)
      end
      NONE
    end

    def vorbis_comments(data)
      vendor = data.byteslice(0, 4)&.unpack1('V')
      return NONE unless vendor
      pos = 4 + vendor
      count = data.byteslice(pos, 4)&.unpack1('V').to_i
      pos += 4
      md5 = nil
      comments = []
      count.times do
        len = data.byteslice(pos, 4)&.unpack1('V')
        field = len && data.byteslice(pos + 4, len)
        break unless field&.bytesize == len
        pos += 4 + len
        key, value = field.split('='.b, 2)
        next unless value
        value = value.force_encoding('UTF-8').scrub
        case key.upcase
        when SourceTag::KEY then md5 ||= value
        when 'COMMENT', 'DESCRIPTION' then comments << value
        end
      end
      Tags.new(md5, comments)
    end

    # --- mp4 (m4a) ---------------------------------------------------

    # Yields [type, content_start, content_end] for each atom between start
    # and stop.
    def each_atom(io, start, stop)
      pos = start
      while pos + 8 <= stop
        io.seek(pos)
        size, type = io.read(8).unpack('Na4')
        header = 8
        if size == 1
          size = io.read(8)&.unpack1('Q>')
          header = 16
        elsif size.zero?
          size = stop - pos
        end
        break if size.nil? || size < header || pos + size > stop
        yield type, pos + header, pos + size
        pos += size
      end
    end

    def find_atom(io, start, stop, want)
      each_atom(io, start, stop) { |type, from, to| return [from, to] if type == want }
      nil
    end

    def mp4(io)
      moov = find_atom(io, 0, io.size, 'moov')
      return nil unless moov
      udta = find_atom(io, *moov, 'udta')
      meta = udta && find_atom(io, *udta, 'meta')
      return NONE unless meta
      meta_from, meta_to = meta
      # meta is usually a full atom, with 4 bytes of version and flags.
      io.seek(meta_from)
      meta_from += 4 unless io.read(8)&.byteslice(4, 4) == 'hdlr'
      ilst = find_atom(io, meta_from, meta_to, 'ilst')
      return NONE unless ilst

      md5 = nil
      comments = []
      each_atom(io, *ilst) do |type, from, to|
        next unless [MP4_FREEFORM, MP4_COMMENT].include?(type) && to - from <= MAX_BLOCK
        parts = {}
        each_atom(io, from, to) do |child, child_from, child_to|
          io.seek(child_from)
          parts[child] ||= io.read(child_to - child_from)
        end
        # data: 4 bytes type, 4 bytes locale, then the value. mean and
        # name: 4 bytes version and flags, then the string.
        value = parts['data']&.byteslice(8..)&.force_encoding('UTF-8')&.scrub
        next unless value
        if type == MP4_COMMENT
          comments << value
        elsif parts['name']&.byteslice(4..) == SourceTag::KEY
          md5 ||= value
        end
      end
      Tags.new(md5, comments)
    end
  end
end
