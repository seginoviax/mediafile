mediafile
=========

A Ruby gem for reading music file tags, plus `music_cp`, a command-line tool
that copies or transcodes a music collection into a clean, tag-based folder
layout.

Supported formats: **flac**, **mp3**, **m4a**, **wav**.

## Installation

```sh
gem install mediafile
```

Requires Ruby 3.1 or newer and the [TagLib](https://taglib.org/) C++ library
(used through `taglib-ruby`). On most systems install the TagLib development
package first, e.g. `taglib` / `libtag1-dev` / `taglib-devel`.

Transcoding shells out to external programs, which must be on your `$PATH`:

| Program  | Used for                          |
|----------|-----------------------------------|
| `flac`   | decoding and encoding FLAC        |
| `lame`   | encoding MP3                      |
| `sox`    | decoding MP3                      |
| `ffmpeg` | decoding M4A                      |

A warning is printed at startup if any of them are missing. Plain copying
(`--copy`) needs none of them.

`md5sum` and `head` are optional. When both are installed, the audio
fingerprints of the source files are worked out in parallel, which is much
faster on large libraries.

## music_cp

```sh
music_cp -r ~/Music/flac -d /media/player/Music
```

`music_cp` lists the files it found and the transcode table it will use, asks
for confirmation, then copies each file to:

```
<destination>/<Album_Artist>/<Album>/<NN>-<Title>.<ext>
```

Multi-disc albums are named `<disc>_<NN>-<Title>.<ext>`. Names are built from
the file's tags and cleaned up for portability (spaces become `_`,
punctuation is stripped, `&` becomes `and`, words are capitalized). When a tag
is missing, the original file name is used.

By default **FLAC and WAV files are transcoded to MP3** (`lame --preset
extreme`); everything else is copied as-is.

### Options

| Option | Description |
|---|---|
| `-f`, `--file FILE\|DIR` | File or directory to copy. Directories are scanned non-recursively. Comma-separated, may be repeated. |
| `-r`, `--recursive DIR` | Directory to scan recursively. Comma-separated, may be repeated. |
| `-d`, `--destination PATH` | Where to copy to (default `.`). Created if it doesn't exist. |
| `--transcode FROM=TO[,...]` | Transcode table, e.g. `flac=mp3,wav=flac`. Default `flac=mp3,wav=mp3`. |
| `-c`, `--copy` | Turn off transcoding; copy every file as-is. Can't be combined with `--transcode`. |
| `-x`, `--exclude PATTERN` | Skip files whose path matches the regex. Accepts `pattern` or `/pattern/flags`. Comma-separated, may be repeated. |
| `-t`, `--threads NUM` | Number of worker threads. Defaults to about half your CPU cores. |
| `--set-aa ALBUM_ARTIST` | Force the album artist on every copied track (and use it for the folder name). |
| `--[no-]progress` | Show per-file progress (default on). |
| `-y`, `--yes` | Don't ask for confirmation. |
| `-v`, `--[no-]verbose` | Verbose output. |
| `--debug` | Debug output (implies `--verbose`). |
| `-V`, `--version` | Print the version and exit. |
| `-h`, `--help` | Show help. |

### Examples

Copy a whole library to a player, transcoding lossless files to MP3:

```sh
music_cp -r ~/Music -d /media/player/Music
```

Copy without transcoding, skipping anything with "live" in the path
(case-insensitive):

```sh
music_cp -c -r ~/Music -d /backup/Music -x '/live/i'
```

Convert WAV rips to FLAC and leave everything else alone, unattended:

```sh
music_cp --transcode wav=flac -r ~/Rips -d ~/Music -y
```

Gather a compilation under one album artist:

```sh
music_cp -f ~/Downloads/soundtrack --set-aa "Various Artists" -d ~/Music
```

### Behaviour notes

- **Planned before copying.** Every source file's tags and audio fingerprint
  are read first, on all threads, and every destination is decided before
  anything is copied.
  The same set of files always gives the same names, whatever the thread count
  or the order the files are listed in.
- **Audio fingerprints.** A source is identified by an MD5 of its audio data
  only, not its tags, so retagging it (ReplayGain, cover art, MusicBrainz IDs,
  fixing the genre) does not make it a new file. Nothing is decoded: FLAC
  files store this MD5 in their header, and for WAV, M4A and MP3 only the
  bytes holding the audio are hashed. A FLAC and a WAV of the same audio get
  the same fingerprint. Files that can't be parsed fall back to an MD5 of the
  whole file.
- **Existing files are skipped.** Every output records its source's
  fingerprint in a `MEDIAFILE_AUDIO_MD5` tag. If a file at the destination came
  from the same audio it is left untouched, so re-running against the same
  destination only copies new files. Outputs from older versions, which have
  no such tag, are assumed to match.
- **Different audio is never dropped.** When sources with different audio
  would get the same name, one keeps the plain name and the others get `~` and
  the first 8 hex digits of their fingerprint added, e.g.
  `03-Intro~1a2b3c4d.mp3`. A file already
  at the destination always keeps its name; a newcomer gets the suffix. These
  renames are listed in a report at the end.
- **Safe writes.** Each file is written to a hidden `.<name>.<ext>` temp file
  and renamed into place when finished, so an interrupted run never leaves a
  half-written track.
- **Duplicate detection.** Sources with the same audio that would be copied to
  the same path are copied once and listed in a report at the end. The same
  audio tagged for different places, such as a track on both an album and a
  compilation, is copied to each.
- **Tags and cover art.** Tags are carried over when transcoding. A comment
  noting the source path (and transcode time) is added. Cover art is embedded
  from a `cover.jpg` next to the source file, or from the source file's own
  embedded front cover, unless the destination already has one.
- **Failures don't stop the run.** Files that can't be read, copied or
  transcoded are listed at the end, and `music_cp` exits with status 1.
- **TagLib warnings name their file.** Warnings from the TagLib library, such
  as `FLAC::File::scan() -- First block should be the stream_info metadata`,
  are printed as `TagLib warning for <file>: <message>`, once per file, and
  listed again at the end of the run. Warnings about a copy name the
  destination and its source.

## Library usage

```ruby
require 'mediafile'

# Copy a set of files with the same engine music_cp uses
copier = MediaFile::BulkMediaCopy.new(
  Dir.glob('/music/**/*.flac'),
  destination_root: '/media/player/Music',
  transcode: { flac: :mp3 },
  progress: true
)
copier.run 4 # number of threads

# Work with a single file
file = MediaFile::MediaFile.new('/music/song.flac', base_dir: '/out')
file.out_path(transcode_table: { flac: :mp3 }) # => "/out/Artist/Album/01-Title.mp3"
file.copy(transcode_table: { flac: :mp3 })
```

## Development

```sh
bundle install
bundle exec ruby -Ilib bin/music_cp --help
rake            # runs rubocop, then the tests
rake rubocop    # runs rubocop (Lint, Bundler, Performance, Security)
rake test       # runs the test suite
rake build_gem  # builds mediafile-<version>.gem
```

The tests use Minitest and live in `test/`. They make their own short,
tagged audio files at run time, so they need `ffmpeg`, `flac`, `lame` and
`sox` on your `PATH`; without them the tests are skipped. To run one file or
one test:

```sh
bundle exec ruby -Ilib -Itest test/test_music_cp.rb
bundle exec ruby -Ilib -Itest test/test_music_cp.rb -n test_exclude_pattern
```

## License

MIT. See [LICENSE](LICENSE).
