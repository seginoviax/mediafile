# vim:et sw=2 ts=2

require 'mediafile'
module MediaFile;
class BulkMediaCopy
  include ::MediaFile

  # Sources with different audio that would be copied to the same path.
  # kept is the MediaFile that keeps the plain name, or nil when the file
  # already at that path came from audio outside this run. renamed are the
  # MediaFiles given a suffix made from their audio fingerprint.
  Collision = Struct.new(:path, :kept, :renamed)

  # Hex digits of the fingerprint used to rename a colliding file.
  SUFFIX_LENGTH = 8

  # [MediaFile, exception] pairs for files that could not be copied.
  attr_reader :failed
  # Destination path => Collision, filled in by #run.
  attr_reader :collisions

  def initialize(source,
                 album_artist: nil,
                 destination_root: ".",
                 progress: false,
                 transcode: {},
                 verbose: false,
                 debug: false
                )
    source =
      case source
      when String
        [source]
      when Array
        source
      else
        raise "Bad value for required first arg 'source': '#{source.class}'. " \
              'Should be String or Array.'
      end

    @duplicates         = {}
    @collisions         = {}
    @destination_root   = destination_root
    @verbose            = verbose
    @debug              = debug
    @progress           = progress
    @album_artist       = album_artist
    @work               = get_work(source)
    @transcode          = transcode
    @count              = 0
    @copied             = 0
    @skipped            = 0
    @failed             = []
  end

  # Work out every destination, then copy every file, using up to max
  # threads for both. Returns true if every file was copied, false if any
  # failed (see #failed).
  def run(max=4)
    start = Time.new
    debug "Call run with max => '#{max}'"
    plan(max)
    @width = [@work.count.to_s.size, 2].max
    puts "%#{@width + 8}s, %#{@width + 8}s,%#{@width + 9}s :: Mode" % [
      "Remaining",
      "Workers",
      "Complete"
    ]
    puts "%#{@width}d ( 100%%), %#{@width}d (%4.1f%%), %#{@width}d ( 0.0%%) :: *wait*" % [
      @work.count,
      0,
      0,
      0
    ]
    parallel_each(@work, max) { |mediafile| copy mediafile }
    duration = Time.new - start
    puts "Copied #{@copied} files in #{ "%d:%d:%d:%d" % duration.to_duration} " +
      ("(~%.2f songs/second)." % [(@copied/duration)]) +
      (@skipped > 0 ? " #{@skipped} already at the destination." : '')
    report_duplicates
    report_collisions
    report_failures
    @failed.empty?
  end

  private

  def get_work(source)
    source.map { |s|
      MediaFile.new(
        s,
        base_dir: @destination_root,
        force_album_artist: @album_artist,
        verbose: @verbose,
        debug: @debug,
      )
    }
  end

  def dest(mediafile)
    mediafile.out_path(transcode_table: @transcode)
  end

  # Run the block for each item, on up to max threads.
  def parallel_each(items, max)
    @threads = nil
    if max <= 1 || items.size <= 1
      items.each { |item| yield item }
      return
    end
    queue = Queue.new
    items.each { |item| queue << item }
    queue.close
    @threads = Array.new([max, items.size].min) do
      Thread.new do
        while (item = queue.pop)
          yield item
        end
      end
    end
    @threads.each(&:join)
  end

  # Decide what to copy and where, before copying anything, so the result
  # does not depend on thread timing or the order files are listed in.
  def plan(max)
    info("Reading tags and fingerprints for #{@work.count} files.")
    parallel_each(@work, max) do |mediafile|
      mediafile.fingerprint
      dest(mediafile)
    rescue StandardError => e
      # e.g. an unreadable file.
      record_failure(mediafile, e)
    end
    unique = remove_duplicates(@work - @failed.map(&:first))
    resolve_collisions(unique, max)
    @work = unique.sort_by(&:source)
  end

  # Sources with the same audio and the same destination are copied once,
  # from the first source path. The same audio under different tags (the
  # same track on an album and on a compilation, say) is copied to each
  # destination.
  def remove_duplicates(files)
    files.group_by { |mediafile| [mediafile.fingerprint, dest(mediafile)] }.map do |key, group|
      group = group.sort_by(&:source)
      @duplicates[key] = group if group.size > 1
      group.first
    end
  end

  # Different audio that maps to the same path: one keeps the plain name
  # and the rest get "~" and the start of their fingerprint added.
  def resolve_collisions(files, max)
    groups = files.group_by { |mediafile| dest(mediafile) }
    existing = {}
    paths = groups.keys.select { |path| File.exist?(path) }
    parallel_each(paths, max) do |path|
      found = existing_source(path)
      lock { existing[path] = found }
    end
    groups.each do |path, group|
      group = group.sort_by(&:fingerprint)
      kept = keeper(group, existing[path])
      renamed = group - [kept]
      next if renamed.empty?
      renamed.each { |mediafile| mediafile.name_suffix = "~#{mediafile.fingerprint[0, SUFFIX_LENGTH]}" }
      @collisions[path] = Collision.new(path, kept, renamed)
    end
  end

  # What made the file already at path: [:md5, fingerprint] from its tag,
  # [:source, path] from the comment of older outputs, or :unknown.
  def existing_source(path)
    md5 = SourceTag.read(path)
    return [:md5, md5] if md5
    source = SourceTag.read_comment_source(path)
    source ? [:source, source] : :unknown
  rescue StandardError => e
    debug("Could not read tags from #{path}: #{e}")
    :unknown
  end

  # The file in group that keeps the plain name, or nil if none does.
  def keeper(group, existing)
    case existing
    in [:md5, md5]
      # The file there now came from one of these sources, or none of them.
      group.find { |mediafile| mediafile.fingerprint == md5 }
    in [:source, source]
      group.find { |mediafile| mediafile.source == source } || group.first
    else
      # Nothing there, or no record of where it came from: assume, as
      # before, that it is the first file's.
      group.first
    end
  end

  def copy(mediafile)
    lock {
      @count += 1
      if @progress
        left  = @work.count - @count
        left_perc = left == 0 ? left : left.to_f / @work.count * 100
        cur = @threads ? @threads.count(&:alive?) : 1
        cur_perc = cur == 0 ? cur : cur.to_f / @work.count * 100
        c = cur_perc == 100
        finished = @count.to_f / @work.count * 100
        f = @count == @work.count
        action = case
                 when File.exist?(dest(mediafile))
                   'target already exists'
                 when @transcode[mediafile.type]
                   'transcode'
                 else
                   'copy'
                 end
        print "%#{@width}d (%4.1f%%), %#{@width}d (%4.#{c ? 0 : 1}f%%), " \
          "%#{@width}d (%4.#{f ? 0 : 1}f%%) :: *%-s*\n    source file => %-s\n    " \
          "destination => %-s\n" % [
            left,
            left_perc,
            cur,
            cur_perc,
            @count,
            finished,
            action,
            (mediafile.source),
            dest(mediafile)
        ]
      end
      debug "#{mediafile.type} == #{@transcode[mediafile.type]}"
    }
    mediafile.copy transcode_table: @transcode
    lock { mediafile.disposition == 'pending' ? @skipped += 1 : @copied += 1 }
    true
  rescue StandardError => e
    # Record the failure and carry on with the other files; run lists
    # every failure at the end.
    record_failure(mediafile, e)
    false
  end

  def record_failure(mediafile, e)
    error("Failed to copy #{mediafile.source}: #{e.class}")
    debug("#{e.message}\n#{e.backtrace&.join("\n")}")
    lock { @failed << [mediafile, e] }
  end

  def banner(msg)
    puts
    puts msg
    puts "=" * msg.size
  end

  def report_duplicates
    return if @duplicates.empty?
    banner "*** Same file with multiple names detected ***"
    @duplicates.each do |(fingerprint, _dest), group|
      puts "#{fingerprint}:"
      group.each { |mediafile| puts "    #{mediafile.source} => #{dest(group.first)}" }
    end
    puts
  end

  def report_collisions
    return if @collisions.empty?
    banner "*** Different files with the same destination, renamed ***"
    @collisions.each_value do |c|
      puts "#{c.path}:"
      puts "    kept:    #{c.kept ? c.kept.source : '(the file already there, from another source)'}"
      c.renamed.each { |mediafile| puts "    renamed: #{mediafile.source} => #{dest(mediafile)}" }
    end
    puts
  end

  def report_failures
    return if @failed.empty?
    puts "#{@failed.size} files failed to transfer:"
    @failed.each do |mediafile, e|
      puts "  #{mediafile.source}: #{e.message.lines.first&.strip}"
    end
  end

end
end
