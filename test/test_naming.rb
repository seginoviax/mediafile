# frozen_string_literal: true

require_relative 'test_helper'

# Unit tests for the string cleaning used to build folder and file names.
# These need no audio files.
class TestCleanString < Minitest::Test
  def clean(str)
    MediaFile::MediaFile.new('dummy.flac').send(:clean_string, str)
  end

  def test_capitalizes_words_and_joins_with_underscores
    assert_equal 'Hello_World', clean('hello world')
  end

  def test_collapses_runs_of_whitespace
    assert_equal 'Lots_Of_Space', clean('lots   of   space')
    assert_equal 'Tab_Here', clean("Tab\tHere")
  end

  def test_no_leading_or_trailing_underscores
    assert_equal 'Lots_Of_Space', clean('  lots of space  ')
    assert_equal 'Leading_Slash', clean('/leading slash')
    assert_equal 'Spaced_Paren', clean('( spaced paren )')
    assert_equal 'Under', clean('_under_')
  end

  def test_blank_after_cleaning_becomes_unknown
    assert_equal 'UNKNOWN', clean('   ')
    assert_equal 'UNKNOWN', clean('___')
    assert_equal 'UNKNOWN', clean('/ (!) /')
  end

  def test_empty_values_become_unknown
    assert_equal 'UNKNOWN', clean(nil)
    assert_equal 'UNKNOWN', clean('')
    assert_equal 'UNKNOWN', clean('...')
  end

  def test_removes_dots
    # Folder names ending in '.' break Windows.
    assert_equal 'Abc', clean('a.b.c')
    assert_equal 'Mr_Jones', clean('Mr. Jones.')
  end

  def test_replaces_path_separators
    refute_includes clean('AC/DC'), '/'
    refute_includes clean('back\\slash'), '\\'
    refute_includes clean('pipe|name'), '|'
  end

  def test_strips_punctuation
    assert_equal 'What_Why', clean('What? Why!')
    assert_equal 'Its_Live_2020', clean("it's (live) [2020]")
    assert_equal 'A_B', clean('a: b; "<>*$^=@')
  end

  def test_ampersand_becomes_and
    assert_equal 'Rock_And_Roll', clean('Rock & Roll')
    assert_equal 'Rock_And_Roll', clean('Rock&Roll')
  end

  def test_capitalizes_each_hyphenated_part
    assert_equal 'Rock-N-Roll', clean('rock-n-roll')
  end

  def test_keeps_non_ascii_letters
    assert_equal 'Beyoncé_Déjà', clean('beyoncé déjà')
  end
end

class TestToDuration < Minitest::Test
  def test_splits_seconds_into_days_hours_minutes_seconds
    assert_equal [0, 0, 0, 0], 0.to_duration
    assert_equal [0, 1, 2, 5], 3725.to_duration
    assert_equal [1, 1, 1, 1], 90_061.to_duration
  end

  def test_truncates_fractions
    assert_equal [0, 0, 1, 1], 61.9.to_duration
  end
end
