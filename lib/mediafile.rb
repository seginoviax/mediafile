# vim:et sw=2 ts=2

require 'fileutils'
require 'mkmf'
require 'digest/md5'
require 'openssl'
require 'timeout'
require 'taglib'
require 'monitor'
require 'tempfile'
require 'mediafile/version'

module MakeMakefile::Logging
  @logfile = File::NULL
end

class Numeric
  def to_duration
    [60,60,24].reduce([self.to_i]) do |m,o|
      m.unshift(m.shift.divmod(o)).flatten
    end
  end
end

# This is the MediaFile module.
module MediaFile

  autoload :MediaFile,      'mediafile/mediafile.rb'
  autoload :BulkMediaCopy,  'mediafile/bulkmediacopy.rb'
  autoload :SourceTag,      'mediafile/source_tag.rb'
  autoload :Fingerprint,    'mediafile/fingerprint.rb'
  autoload :TagReader,      'mediafile/tag_reader.rb'

  missing = %i{ sox flac ffmpeg lame }.select do |cmd|
    !find_executable("#{cmd}")
  end
  if missing && missing.any?
    warn "The following executables weren't found in your $PATH: #{missing}\n" +
         "Transcoding may not work in all cases."
  end

  # Optional. A separate process per file lets checksums run in parallel;
  # Ruby's own MD5 holds the interpreter lock, so threads do not help it.
  MD5SUM = find_executable('md5sum')
  HEAD = find_executable('head')

  # One reentrant lock shared by every MediaFile and BulkMediaCopy, so
  # output and shared state stay consistent when copying with threads.
  # TagLib calls take it too (see TagLibWarnings).
  LOCK = Monitor.new

  private

  def safe_print(message = '')
    lock {
      print block_given? ? yield : message + "\n"
    }
  end

  def lock(&)
    LOCK.synchronize(&)
  end

  def debug(msg = '')
    safe_print("DEBUG: #{caller_locations(1, 2)[0].label} >> #{msg}") if @debug
  end

  def info(msg = '')
    safe_print("INFO: #{caller_locations(1, 2)[0].label} >> #{msg}") if @verbose
  end

  def error(msg = '')
    safe_print("ERROR: #{caller_locations(1, 2)[0].label} >> #{msg}")
  end

end

require 'mediafile/taglib_warnings'
