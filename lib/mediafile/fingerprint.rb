# vim:et sw=2 ts=2

require 'mediafile'

module MediaFile
  # An MD5 of a file's audio data only, so that changing its tags or cover
  # art does not change it. Nothing is decoded:
  #
  #   flac  the MD5 of the decoded samples stored in the STREAMINFO header,
  #         which also equals the fingerprint of a 16 or 24-bit wav of the
  #         same audio
  #   wav   the bytes of the RIFF "data" chunk
  #   m4a   the bytes of the top-level "mdat" atoms
  #   mp3   the bytes from the first audio frame to the end of the file,
  #         less any APEv2, Lyrics3v2 and ID3v1 tags at the end
  #
  # Anything that cannot be parsed (an unknown type, a flac without the
  # header MD5, a damaged file) falls back to the MD5 of the whole file.
  module Fingerprint
    ZERO_MD5 = "\0" * 16

    module_function

    def of(path, type = path[/(\w+)$/].downcase.to_sym)
      case type
      when :flac
        md5 = flac_header_md5(path)
        return md5 if md5
      else
        ranges = audio_ranges(path, type)
        return md5_ranges(path, ranges) if ranges
      end
      whole_file(path)
    end

    def whole_file(path)
      md5_ranges(path, [[0, File.size(path)]])
    end

    def audio_ranges(path, type)
      ranges = case type
               when :wav then riff_chunks(path, 'data')
               when :m4a then mp4_atoms(path, 'mdat')
               when :mp3 then mp3_audio(path)
               end
      ranges if ranges&.any? && ranges.all? { |_off, len| len.positive? }
    end

    def flac_header_md5(path)
      sig = TagLib::FLAC::File.open(path) do |f|
        f.valid? && f.audio_properties&.signature
      end
      sig.unpack1('H*') if sig.is_a?(String) && sig.bytesize == 16 && sig != ZERO_MD5
    end

    def riff_chunks(path, want)
      File.open(path, 'rb') do |io|
        riff, _size, wave = io.read(12)&.unpack('a4Va4')
        return nil unless riff == 'RIFF' && wave == 'WAVE'
        found = []
        pos = 12
        size = io.size
        while pos + 8 <= size
          io.seek(pos)
          id, len = io.read(8).unpack('a4V')
          return nil if pos + 8 + len > size # truncated, or RF64
          found << [pos + 8, len] if id == want
          pos += 8 + len + (len & 1)
        end
        found
      end
    end

    def mp4_atoms(path, want)
      File.open(path, 'rb') do |io|
        found = []
        pos = 0
        size = io.size
        while pos + 8 <= size
          io.seek(pos)
          len, type = io.read(8).unpack('Na4')
          header = 8
          if len == 1
            len = io.read(8)&.unpack1('Q>')
            header = 16
          elsif len.zero?
            len = size - pos
          end
          return nil if len.nil? || len < header || pos + len > size
          found << [pos + header, len - header] if type == want
          pos += len
        end
        found
      end
    end

    def mp3_audio(path)
      first = TagLib::MPEG::File.open(path) { |f| f.valid? ? f.first_frame_offset : -1 }
      return nil unless first.is_a?(Integer) && first >= 0
      stop = File.open(path, 'rb') { |io| mp3_audio_end(io) }
      [[first, stop - first]] if stop > first
    end

    # Where the audio ends: before the tags that can follow it, which are
    # (in file order) APEv2 or Lyrics3v2, then ID3v1.
    def mp3_audio_end(io)
      stop = io.size
      at = lambda do |offset, length|
        return '' if offset.negative?
        io.seek(offset)
        io.read(length).to_s
      end
      stop -= 128 if at.call(stop - 128, 3) == 'TAG'
      if at.call(stop - 9, 9) == 'LYRICS200'
        len = at.call(stop - 15, 6)
        stop -= len.to_i + 15 if len.match?(/\A\d{6}\z/)
      end
      footer = at.call(stop - 32, 32)
      if footer.start_with?('APETAGEX')
        _version, size, _items, flags = footer[8, 16].unpack('V4')
        stop -= size
        stop -= 32 if flags[31] == 1 # there is also a header
      end
      stop
    end

    # MD5 of the given [offset, length] byte ranges of path, in order.
    def md5_ranges(path, ranges)
      if MD5SUM && HEAD && ranges.size == 1
        md5sum_range(path, *ranges.first)
      else
        openssl_ranges(path, ranges)
      end
    end

    # Hash in a separate process, so several files can be hashed at once:
    # Ruby's MD5 holds the interpreter lock. The file is passed on stdin,
    # already at the right offset, so no file name reaches a command line.
    def md5sum_range(path, offset, length)
      File.open(path, 'rb') do |file|
        if offset.zero? && length == file.size
          return checked_md5sum(path) { IO.popen([MD5SUM], in: file, err: File::NULL, &:read) }
        end
        file.sysseek(offset)
        reader, writer = IO.pipe
        head = spawn(HEAD, '-c', length.to_s, in: file, out: writer, err: File::NULL)
        writer.close
        out = checked_md5sum(path) { IO.popen([MD5SUM], in: reader, err: File::NULL, &:read) }
        reader.close
        _pid, status = Process.wait2(head)
        raise "head failed reading #{path}: #{status}" unless status.success?
        out
      end
    end

    def checked_md5sum(path)
      out = yield
      raise "md5sum failed for #{path}: #{$?}" unless $?.success?
      out[/\A\h{32}/] or raise "Unexpected md5sum output for #{path}: #{out.inspect}"
    end

    def openssl_ranges(path, ranges)
      digest = OpenSSL::Digest.new('MD5')
      File.open(path, 'rb') do |io|
        buf = +''
        ranges.each do |offset, length|
          io.seek(offset)
          left = length
          while left.positive? && io.read([left, 1 << 20].min, buf)
            digest.update(buf)
            left -= buf.bytesize
          end
        end
      end
      digest.hexdigest
    end
  end
end
