# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path('../lib', __dir__)

require 'minitest/autorun'
require 'etc'
require 'fileutils'
require 'open3'
require 'rbconfig'
require 'tmpdir'

# Requiring mediafile prints mkmf's "checking for ..." lines; keep the test
# output clean.
begin
  saved_stdout = $stdout.dup
  $stdout.reopen(File::NULL)
  require 'mediafile'
ensure
  $stdout.reopen(saved_stdout)
end

# Builds short, tagged audio files once per test run, so the suite does not
# depend on any music checked into the repo. Every test gets fresh copies.
module Fixtures
  TOOLS = %w[ffmpeg flac lame sox].freeze
  # Fixtures tagged like tagged.flac, with different audio.
  TONES = %w[tone_a tone_b tone_c tone_d].freeze

  # ffmpeg's name for a tag, where it differs from the key in TAGS.
  FFMPEG_KEYS = { year: 'date' }.freeze

  TAGS = {
    title: 'Hello World',
    artist: 'Some Artist',
    album: 'Great Album',
    album_artist: 'Various',
    track: 3,
    disc: 2,
    year: 2020,
    genre: 'Rock'
  }.freeze

  module_function

  def root
    @root ||= build
  end

  def path(name)
    File.join(root, name)
  end

  def missing_tools
    TOOLS.reject do |tool|
      ENV['PATH'].split(File::PATH_SEPARATOR).any? { |d| File.executable?(File.join(d, tool)) }
    end
  end

  def run!(*cmd)
    out, status = Open3.capture2e(*cmd)
    raise "Fixture command failed: #{cmd.join(' ')}\n#{out}" unless status.success?
  end

  def ffmpeg_tags(tags)
    tags.flat_map do |k, v|
      key = FFMPEG_KEYS.fetch(k, k.to_s)
      ['-metadata', "#{key}=#{v}"]
    end
  end

  def sine(seconds = 1, frequency: 440)
    ['-f', 'lavfi', '-i', "sine=frequency=#{frequency}:duration=#{seconds}"]
  end

  def build
    dir = Dir.mktmpdir('mediafile-fixtures')
    Minitest.after_run { FileUtils.rm_rf(dir) }
    ff = %w[ffmpeg -v error -y]

    cover = File.join(dir, 'cover.jpg')
    run!(*ff, '-f', 'lavfi', '-i', 'color=red:s=32x32', '-frames:v', '1', cover)

    wav = File.join(dir, 'plain.wav')
    run!(*ff, *sine, wav)

    run!(*ff, *sine, *ffmpeg_tags(TAGS), File.join(dir, 'tagged.flac'))
    embed_flac_cover(File.join(dir, 'tagged.flac'), File.binread(cover))

    run!(*ff, *sine, *ffmpeg_tags(TAGS.except(:disc, :album_artist)),
         '-metadata', 'DISCNUMBER=1', '-metadata', 'DISCTOTAL=1',
         File.join(dir, 'single_disc.flac'))

    run!(*ff, *sine, '-metadata', 'title=Only A Title', File.join(dir, 'title_only.flac'))
    run!(*ff, *sine, File.join(dir, 'untagged.flac'))

    run!('lame', '--silent', '--id3v2-only',
         '--tt', TAGS[:title], '--ta', TAGS[:artist], '--tl', TAGS[:album],
         '--tn', TAGS[:track].to_s, '--ty', TAGS[:year].to_s,
         '--tv', "TPE2=#{TAGS[:album_artist]}", '--tv', "TPOS=#{TAGS[:disc]}",
         wav, File.join(dir, 'tagged.mp3'))

    run!(*ff, *sine, '-i', cover, '-map', '0:a', '-map', '1:v',
         '-c:a', 'aac', '-c:v', 'mjpeg', '-disposition:v', 'attached_pic',
         *ffmpeg_tags(TAGS.except(:genre)), File.join(dir, 'tagged.m4a'))

    # A tagged flac without embedded art, next to a cover.jpg.
    FileUtils.mkdir_p(File.join(dir, 'with_folder_cover'))
    run!(*ff, *sine, *ffmpeg_tags(TAGS.merge(album: 'Folder Album')),
         File.join(dir, 'with_folder_cover', 'song.flac'))
    FileUtils.cp(cover, File.join(dir, 'with_folder_cover', 'cover.jpg'))

    # Same tags as tagged.flac, different audio: they all want the same
    # destination path.
    TONES.each_with_index do |name, i|
      run!(*ff, *sine(frequency: 500 + (100 * i)), *ffmpeg_tags(TAGS), File.join(dir, "#{name}.flac"))
    end

    # The same audio as tagged.flac, with no header MD5.
    run!('flac', '-s', '-f', '--no-md5-sum', '-o', File.join(dir, 'no_header_md5.flac'), wav)

    # Not audio at all: every decoder must fail on it.
    File.binwrite(File.join(dir, 'corrupt.flac'), 'fLaC' + ('x' * 4096))

    dir
  end

  def embed_flac_cover(file, data)
    TagLib::FLAC::File.open(file) do |f|
      pic = TagLib::FLAC::Picture.new
      pic.type = TagLib::FLAC::Picture::FrontCover
      pic.mime_type = 'image/jpeg'
      pic.data = data
      f.add_picture(pic)
      f.save
    end
  end
end

# Shared setup: a scratch directory per test, with helpers to copy fixtures
# into it and to read tags back from output files.
class MediaFileTest < Minitest::Test
  def setup
    missing = Fixtures.missing_tools
    skip "Missing programs needed by the tests: #{missing.join(', ')}" if missing.any?
    @tmp = Dir.mktmpdir('mediafile-test')
    @src = File.join(@tmp, 'src')
    @dest = File.join(@tmp, 'dest')
    FileUtils.mkdir_p(@src)
  end

  def teardown
    teardown_unreadable if @src && File.directory?(@src)
    FileUtils.rm_rf(@tmp) if @tmp
  end

  # Copy a fixture into this test's source dir. Returns the new path.
  def fixture(name, as: File.basename(name))
    target = File.join(@src, as)
    FileUtils.mkdir_p(File.dirname(target))
    FileUtils.cp(Fixtures.path(name), target)
    target
  end

  # Copy a fixture directory (e.g. one with a cover.jpg) into the source dir.
  def fixture_dir(name)
    FileUtils.cp_r(Fixtures.path(name), @src)
    File.join(@src, name)
  end

  # Copy a fixture and make it unreadable. Root can read it anyway, so
  # tests that use this are skipped when run as root.
  def unreadable_fixture(name, as: File.basename(name))
    skip 'Cannot make a file unreadable for root' if Process.uid.zero?
    path = fixture(name, as: as)
    File.chmod(0o000, path)
    path
  end

  def teardown_unreadable
    Dir.glob(File.join(@src, '**', '*')).each { |f| File.chmod(0o644, f) if File.file?(f) }
  end

  def media(path, **opts)
    MediaFile::MediaFile.new(path, base_dir: @dest, **opts)
  end

  # Run a block with stdout silenced; returns what it printed.
  def quietly(&)
    out, _err = capture_io(&)
    out
  end

  def all_files(dir = @dest)
    Dir.glob('**/*', File::FNM_DOTMATCH, base: dir)
       .reject { |f| File.directory?(File.join(dir, f)) }
       .sort
  end

  def mp3_frame(file, id)
    TagLib::MPEG::File.open(file) do |f|
      f.id3v2_tag&.frame_list(id)&.first&.to_s
    end
  end

  def mp3_has_cover?(file)
    TagLib::MPEG::File.open(file) do |f|
      f.id3v2_tag.frame_list('APIC').any?
    end
  end

  def basic_tags(file)
    TagLib::FileRef.open(file) do |f|
      t = f.tag
      { title: t.title, artist: t.artist, album: t.album, track: t.track, year: t.year }
    end
  end
end
