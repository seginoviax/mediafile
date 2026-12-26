# vim:et sw=2 ts=2

require 'mediafile'

module MediaFile
class MediaFile
  include ::MediaFile

  attr_reader :source, :type, :name, :base_dir, :disposition

  def initialize(full_path,
                 base_dir: '.',
                 force_album_artist: nil,
                 verbose: false,
                 debug: false)
    @base_dir = base_dir
    @destinations = Hash.new{ |k,v| k[v] = {} }
    @force_album_artist = force_album_artist
    @name     = File.basename( full_path, File.extname( full_path ) )
    @source   = full_path
    @type     = full_path[/(\w+)$/].downcase.to_sym
    @verbose  = verbose
    @debug    = debug
    @noop     = false
    @cover = File.join(
      File.dirname(full_path),
      'cover.jpg')
    @cover = nil unless File.exist?(@cover)
    @disposition = 'pending'
  end

  # MD5 of the whole source file, tags included, as lowercase hex.
  def source_md5
    @source_md5 ||= Fingerprint.whole_file(@source)
  end

  # MD5 of the source's audio data only, so retagging does not change it.
  # See Fingerprint.
  def fingerprint
    @fingerprint ||= Fingerprint.of(@source, @type)
  end

  # Text added to the end of the file name, before the extension. Used to
  # tell apart different files that would otherwise get the same name.
  attr_reader :name_suffix

  def name_suffix=(suffix)
    @name_suffix = suffix
    @newname = nil
    @destinations.clear
  end

  def out_path(base_dir: @base_dir, transcode_table: {})
    @destinations[base_dir][transcode_table] ||= File.join(
      base_dir,
      relative_path,
      new_file_name,
    ) << ".#{transcode_table[@type] || @type}"
  end

  def copy(dest: @base_dir, transcode_table: {})
    destination = out_path base_dir: dest, transcode_table: transcode_table
    debug "destination is '#{destination}'"
    if /\/\.[a-zA-Z0-9]+$/.match?(destination)
      raise "This is the error you've been looking for!\n '#{@source}' => '#{destination}'"
    end
    temp_dest = tmp_path base_dir: dest, typ: transcode_table[@type]
    debug "temp dest is '#{temp_dest}'"

    lock {
      if File.exist?(destination) || File.exist?(temp_dest)
        @noop = true
        info("File already exists at destination: #{@source} => #{destination}")
      end
    }
    return if @noop

    really_copy(temp_dest, destination, transcode_table)
  end

  def really_copy(temp_dest, destination, transcode_table)
    debug("Create parent directories at '#{File.dirname destination}'.")
    FileUtils.mkdir_p File.dirname destination
    FileUtils.touch temp_dest
    if transcode_table.has_key?(@type)
      transcode(transcode_table, temp_dest)
      @disposition = 'transcoded'
    else
      FileUtils.cp(@source, temp_dest)
      @disposition = 'copied'
    end
    # Warnings about the temp file are about the file it becomes.
    TagLibWarnings.describe(temp_dest, "#{destination} (from #{@source})") do
      tag_output(temp_dest)
    end
    FileUtils.mv temp_dest, destination
  ensure
    FileUtils.rm_f temp_dest
  end
  private :really_copy

  def to_s
    "#{@source}"
  end

  # Define private readers that load the tags on first use.
  def self.tags(*args)
    args.each do |arg|
      define_method arg do
        read_tags
        instance_variable_get "@#{arg}"
      end
    end
    private(*args)
  end

  private

  tags :album, :artist, :album_artist,
       :title, :genre, :year, :track,
       :comment, :disc_number, :disc_total

  def set_decoder()
    case @type
    when :flac
      %W{flac -c -s -d #{@source}}
    when :mp3
      #%W{lame --decode #{@source} -}
      %W{sox #{@source} -t wav -}
    when :m4a
      %W{ffmpeg -i #{@source} -f wav -}
    when :wav
      %W{cat #{@source}}
    else
      raise "Unknown type '#{@type}'.  Cannot set decoder"
    end
  end

  def set_encoder(to,destination)
    @comment += "\nTranscoded by MediaFile on #{Time.now}"
    encoder = case to
              when :flac
                %W{flac -7 -V -s -f -o #{destination}} +
                  (@artist ?  ["-T", "artist=#{@artist}"]       : [] ) +
                  (@title  ?  ["-T", "title=#{@title}"]         : [] ) +
                  (@album  ?  ["-T", "album=#{@album}"]         : [] ) +
                  (@track > 0 ? ["-T", "tracknumber=#{@track}"] : [] ) +
                  (@year   ?  ["-T", "date=#{@year}"]           : [] ) +
                  (@genre  ?  ["-T", "genre=#{@genre}"]         : [] ) +
                  ["-T", "comment=#{@comment}"] +
                  (@album_artist ? ["-T", "albumartist=#{@album_artist}"] : [] ) +
                  (@disc_number ? ["-T", "discnumber=#{@disc_number}"] : [] ) +
                  ["-"]
                  #raise "Please don't transcode to flac.  It is broken right now"
              when :mp3
                %W{lame --preset extreme -h --id3v2-only} +
                  (@title  ?  ["--tt", @title] : [] ) +
                  (@artist ?  ["--ta", @artist]: [] ) +
                  (@album  ?  ["--tl", @album] : [] ) +
                  (@track > 0 ? ["--tn", @track.to_s]: [] ) +
                  (@year   ?  ["--ty", @year.to_s ] : [] ) +
                  (@genre  ?  ["--tg", @genre ]: [] ) +
                  ["--tc", @comment] +
                  (@album_artist ? ["--tv", "TPE2=#{@album_artist}"] : [] ) +
                  (@disc_number ? ["--tv", "TPOS=#{@disc_number}"] : [] ) +
                  ["-", destination]
              when :wav
                %W{dd of=#{destination}}
              else
                raise "Unknown target '#{to}'.  Cannot set encoder."
              end
    debug "Encoder set to '#{encoder}'"
    encoder
  end

  def transcode(trans , destination)
    to = trans[@type]
    if to == @type
      error "Attempting to transcode to the same format #{@source} from #{@type} to #{to}"
    end
    FileUtils.mkdir_p File.dirname destination

    decoder = set_decoder

    encoder = set_encoder(to, destination)

    info "Decoder: '#{decoder.join(' ')}'\nEncoder: '#{encoder.join(' ')}'"

    pipes = Hash[[:encoder,:decoder].zip IO.pipe]
    #readable, writeable = IO.pipe
    errlogs = {
      decoder: Tempfile.new(['mediafile-decoder', '.err']),
      encoder: Tempfile.new(['mediafile-encoder', '.err'])
    }
    errlogs.each_value(&:close)
    pids = {
      spawn(*decoder, :out=>pipes[:decoder], :err=>errlogs[:decoder].path) => :decoder,
      spawn(*encoder, :in =>pipes[:encoder], :err=>errlogs[:encoder].path) => :encoder,
    }
    tpids = pids.keys
    err = []
    begin
      Timeout::timeout(60 * ( File.size(@source) / 1024 / 1024 /2 ) ) do
        while tpids.any? do
          sleep 0.2
          tpids.delete_if do |pid|
            ret = false
            _p, stat = Process.wait2 pid, Process::WNOHANG
            if stat
              pipes[pids[pid]].close unless pipes[pids[pid]].closed?
              ret = true
            end
            if stat and stat.exitstatus and stat.exitstatus != 0
              err << [ pids[pid], stat ]
            end
            ret
          end
        end
      end
    rescue Timeout::Error
      error "Timeout exceeded!\n" << tpids.map { |p|
        Process.kill 15, p
        Process.kill 9, p
        "#{p} #{Process.wait2( p )[1]}"
      }.join(", ")
      FileUtils.rm [destination]
      raise
    end
    if err.any?
      msg = "Error transcoding #{@source}: " + err.map { |it, stat|
        stderr = File.read(errlogs[it].path).strip
        "#{it} EOT:#{stat.exitstatus} #{stat}" +
          (stderr.empty? ? '' : "\n#{it} stderr:\n#{stderr}")
      }.join(" and ")
      error "###\n#{msg}\n###\n"
      raise msg
    end
  ensure
    errlogs&.each_value(&:unlink)
  end

  # directory names cannot end with a '.'
  # it breaks windows (really!)

  def relative_path
    @relpath ||= (
      read_tags
      File.join(
        [@album_artist, @album].map { |word|
          debug word
          clean_string word
        }
      )
    )
  end

  def new_file_name
    # this doesn't include the extension.
    @newname ||= (
      read_tags
      case
      when (@disc_number && (@track > 0) && @title) && !(@disc_total && @disc_total == 1)
        ("%1d_%02d-" % [@disc_number, @track]) + clean_string(@title)
      when (@track > 0 && @title)
        ("%02d-" % @track) + clean_string(@title)
      when @title && @title != ""
        clean_string(@title)
      else
        clean_string(@name)
      end + @name_suffix.to_s
    )
  end

  def clean_string(my_string)
    my_string ||= ""
    t = my_string.gsub(
      /\.+|\.+$/,""
    ).gsub(
      /\/+|\\|\||\s+/, '_'
    ).gsub(
      /[,:;)\]\[('"@$^*<>?!=]/,""
    ).gsub(
      /_?[&]_?/,"_and_"
    ).split('_').map{ |c|
      c.split('-').map{ |d|
        next if d[/_/]
        debug("capitalize: '#{d}'")
        d.capitalize
      }.join('-')
    }.join('_').gsub(
      /^[.]/, ''
    ).squeeze('_').gsub(/\A_+|_+\z/, '')
    t = "UNKNOWN" if t == ""
    debug("clean_string: '#{my_string} => '#{t}'")
    t
  end

  def tmp_file_name
    "." + new_file_name
  end

  def tmp_path(base_dir: @base_dir, typ: nil)
    typ ||= @type
    File.join(
      base_dir,
      relative_path,
      tmp_file_name,
    ) << ".#{typ}"
  end

  # Set every tag on an output in one TagLib open and one save: the album
  # artist (with --set-aa), the comment and title, the front cover if it
  # has none, and the source fingerprint. Opening a file for writing can be
  # slow: on a FAT drive mounted with "flush" every close sleeps for a
  # tenth of a second, and TagLib holds Ruby's interpreter lock meanwhile.
  def tag_output(file)
    typ = file[/(\w+)$/].downcase.to_sym
    debug("Tagging #{file} (#{typ})")
    # Read the cover before opening the output, so that the source and the
    # output are never open at once.
    cover = get_cover_data
    case typ
    when :mp3
      TagLib::MPEG::File.open(file) do |f|
        next unless output_valid?(f, file)
        tag = f.id3v2_tag(true)
        if @force_album_artist
          # Replace the album artist the encoder or the source put there.
          tag.remove_frames('TPE2')
          frame = TagLib::ID3v2::TextIdentificationFrame.new('TPE2', TagLib::String::UTF8)
          frame.text = @force_album_artist
          tag.add_frame(frame)
        end
        set_comment_and_title(tag)
        add_id3v2_cover(tag, cover) if cover && !id3v2_front_cover?(tag)
        SourceTag.set_id3v2(tag, fingerprint)
        f.save(TagLib::MPEG::File::ID3v2)
      end
    when :flac
      TagLib::FLAC::File.open(file) do |f|
        next unless output_valid?(f, file)
        if @force_album_artist
          xiph = f.xiph_comment(true)
          ['ALBUMARTIST', 'ALBUM ARTIST', 'ALBUM_ARTIST'].each { |t| xiph.add_field(t, @force_album_artist) }
        end
        set_comment_and_title(f.tag)
        add_flac_cover(f, cover) if cover && f.picture_list.none? { |p| p.type == TagLib::FLAC::Picture::FrontCover }
        SourceTag.set_xiph(f.xiph_comment(true), fingerprint)
        f.save
      end
    when :m4a
      TagLib::MP4::File.open(file) do |f|
        next unless output_valid?(f, file)
        if @force_album_artist
          f.tag.item_map.insert('aART', TagLib::MP4::Item.from_string_list([@force_album_artist]))
        end
        set_comment_and_title(f.tag)
        add_mp4_cover(f.tag, cover) if cover && !mp4_jpeg_cover?(f.tag)
        SourceTag.set_mp4(f.tag, fingerprint)
        f.save
      end
    when :wav
      TagLib::RIFF::WAV::File.open(file) do |f|
        next unless output_valid?(f, file)
        set_comment_and_title(f.tag)
        error "Unsupported file type 'wav'.  Not adding cover art from '#{@cover}'." if cover
        SourceTag.set_id3v2(f.id3v2_tag, fingerprint)
        f.save
      end
    else
      error "Unsupported file type '#{typ}'.  Not tagging '#{file}'."
    end
  end

  def output_valid?(taglib_file, path)
    return true if !taglib_file.respond_to?(:valid?) || taglib_file.valid?
    debug("TagLib cannot read #{path}; not tagging it.")
    false
  end

  # The title is only set if the output has none.
  def set_comment_and_title(tag)
    return unless tag
    tag.comment = @comment.to_s
    tag.title = (@title || @name.tr('_', ' ')) if tag.title.to_s.empty?
  end

  def id3v2_front_cover?(tag)
    tag.frame_list('APIC').any? { |p| p.type == TagLib::ID3v2::AttachedPictureFrame::FrontCover }
  end

  def add_id3v2_cover(tag, cover)
    apic = TagLib::ID3v2::AttachedPictureFrame.new
    apic.mime_type = 'image/jpeg'
    apic.description = 'Cover'
    apic.type = TagLib::ID3v2::AttachedPictureFrame::FrontCover
    apic.picture = cover
    tag.add_frame(apic)
  end

  def add_flac_cover(file, cover)
    pic = TagLib::FLAC::Picture.new
    pic.type = TagLib::FLAC::Picture::FrontCover
    pic.mime_type = 'image/jpeg'
    pic.description = 'Cover'
    pic.width = 90
    pic.height = 90
    pic.data = cover
    info("Adding cover art tag to #{file.name}.")
    file.add_picture(pic)
  end

  def mp4_jpeg_cover?(tag)
    !!tag.item_map['covr']&.to_cover_art_list&.find { |p| p.format == TagLib::MP4::CoverArt::JPEG }
  end

  # Replaces any covr item, as before.
  def add_mp4_cover(tag, cover)
    art = TagLib::MP4::CoverArt.new(TagLib::MP4::CoverArt::JPEG, cover)
    tag.item_map.insert('covr', TagLib::MP4::Item.from_cover_art_list([art]))
  end

  def get_cover_data
    info("Getting cover art from #{@source}.")
    #  This is bad maybe
    @cover ? File.open(@cover, 'rb') { |c| c.read } :
    case @type
    when :m4a
      TagLib::MP4::File.open(@source) do |f|
        p = f.tag.item_map['covr']&.to_cover_art_list&.first
        p.data if p
      end
    when :flac
      TagLib::FLAC::File.open(@source) do |f|
        info("Geting cover art from #{@source}.")
        p = f.picture_list.find { |i| i.type == TagLib::FLAC::Picture::FrontCover }
        p.data if p
      end
    when :mp3
      TagLib::MPEG::File.open(@source) do |f|
        tag = f.id3v2_tag
        if tag
          p = tag.frame_list('APIC').first
          p.picture if p
        end
      end
    when :wav
      info "Cover art is not supported for wav files.  Not adding cover art from '#{@cover}' for '#{@source}'."
      false
    else
      error "Unsupported file type '#{@type}'.  Not adding cover art from '#{@cover}' for '#{@source}'."
      false
    end
  end

  def read_tags
    return if @red
    @album = nil
    @artist= nil
    @title = nil
    @genre = nil
    @year = nil
    @track = 0
    @comment = "MediaFile source: #{@source}\n"
    TagLib::FileRef.open(@source) do |file|
      unless file.null?
        tag = file.tag
        @album  = tag.album   if tag.album && tag.album != ""
        @artist = tag.artist  if tag.artist && tag.artist != ""
        @title  = tag.title   if tag.title && tag.title != ""
        @genre  = tag.genre   if tag.genre && tag.genre != ""
        @comment+= tag.comment if tag.comment && tag.comment != ""
        @track  = tag.track   if tag.track && tag.track != "" \
                && tag.track != 4294967295 # I suspect this is a bug in the m4a lib
        @year   = tag.year    if tag.year && tag.year != "" && tag.year.to_s.size == 4
        # ensure year is only 4 digits
      end
    end
    @album_artist = @artist
    case @type
    when :m4a
      TagLib::MP4::File.open(@source) do |file|
        @disc_number = file.tag.item_map["disk"] ?
                       file.tag.item_map["disk"].to_int_pair[0] :
                       nil
        @album_artist = file.tag.item_map["aART"] ?
                        file.tag.item_map["aART"].to_string_list[0] :
                        @album_artist
      end
    when :flac
      TagLib::FLAC::File.open(@source) do |file|
        tag = file.xiph_comment
        if tag
          [
            [:@album_artist, ['ALBUMARTIST', 'ALBUM ARTIST', 'ALBUM_ARTIST'], :to_s ],
            [:@disc_number,  ['DISCNUMBER'], :to_i ],
            [:@disc_total,   ['DISCTOTAL'], :to_i ]
          ].each do |field,list,func|
            val = list.collect{ |i| tag.field_list_map[i] }.find { |i| i }
            instance_variable_set(field, val[0].send(func)) if val
          end
        end
      end
    when :mp3
      TagLib::MPEG::File.open(@source) do |file|
        tag = file.id3v2_tag
        if tag
          [[:@album_artist, 'TPE2', :to_s], [:@disc_number, 'TPOS', :to_i]].each do |field,list,func|
            if tag.frame_list(list).first and tag.frame_list(list).first.to_s.size > 0
              instance_variable_set(field, "#{tag.frame_list(list).first}".send(func) )
            end
          end
        end
      end
    end
    if @force_album_artist
      @album_artist = @force_album_artist
    else
      @album_artist ||= @artist
    end
    debug("album:'#{@album}', artist:'#{@artist}'" +
      " title:'#{@title}'  genre:'#{@genre}'  year:'#{@year}'")
    @red = true
  end
end
end

