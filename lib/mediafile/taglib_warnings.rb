# vim:et sw=2 ts=2

require 'set'
require 'tempfile'

module MediaFile
  # TagLib's C++ library writes its warnings straight to stderr, with no
  # sign of which file they are about, e.g.
  #
  #   TagLib: FLAC::File::scan() -- First block should be the stream_info metadata
  #
  # While a TagLib file is open, stderr (file descriptor 2) is pointed at a
  # temporary file. Afterwards each TagLib line is printed again, naming
  # the file:
  #
  #   TagLib warning for music/song.flac: FLAC::File::scan() -- First block ...
  #
  # Only one thread can redirect stderr at a time, so TagLib calls take
  # turns, using the same lock as the rest of MediaFile's shared state.
  module TagLibWarnings
    PREFIX = 'TagLib: '

    @capturing = false
    @log = nil

    class << self
      # Every distinct warning so far, as [path, message] pairs, in the
      # order they were first seen.
      def warnings
        @warnings ||= []
      end

      # Within the block, report warnings about path (a temp file, say) as
      # being about name instead. For the current thread only.
      def describe(path, name)
        names = (Thread.current[:mediafile_taglib_names] ||= {})
        names[path] = name
        yield
      ensure
        names.delete(path)
      end

      def capture(path)
        path = Thread.current[:mediafile_taglib_names]&.[](path) || path
        LOCK.synchronize do
          # A TagLib call made while another file is open is reported with
          # the outer file.
          return yield if @capturing

          @capturing = true
          @log ||= Tempfile.new(['mediafile-taglib', '.log'])
          # STDERR, not $stderr: TagLib writes to the process's real stderr
          # whatever $stderr has been set to.
          saved = STDERR.dup
          STDERR.flush
          STDERR.reopen(@log.path, 'w')
          begin
            yield
          ensure
            STDERR.flush
            STDERR.reopen(saved)
            saved.close
            @capturing = false
            report(path, File.read(@log.path))
          end
        end
      end

      private

      def seen
        @seen ||= Set.new
      end

      def report(path, text)
        text.each_line do |line|
          if line.start_with?(PREFIX)
            warning = [path, line.delete_prefix(PREFIX).strip]
            # A file is opened several times; say each thing once.
            next if seen.include?(warning)
            seen << warning
            warnings << warning
            $stderr.puts "TagLib warning for #{path}: #{warning.last}"
          else
            # Something else wrote to stderr meanwhile: pass it on as is.
            $stderr.write(line)
          end
        end
      end
    end

    # Prepended to taglib-ruby's FileOpenable, which every TagLib::*::File
    # and TagLib::FileRef uses for open.
    module Open
      def open(*args, &)
        TagLibWarnings.capture(args.first.to_s) { super }
      end
    end
  end
end

TagLib::FileOpenable.prepend(MediaFile::TagLibWarnings::Open)
