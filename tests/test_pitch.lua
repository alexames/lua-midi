-- test_pitch.lua
-- Unit tests for the names of notes and keys and for transposing

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local Track = midi.Track
local on, off = event.NoteBeginEvent, event.NoteEndEvent
local END = event.EndOfTrackEvent

_ENV = unit.create_test_env(_ENV)

local function fails(fn, ...)
  return not pcall(fn, ...)
end

describe('Note names', function()
  it('should be given in either spelling', function()
    for number, name in pairs{
      [0] = 'C-1', [11] = 'B-1', [21] = 'A0', [60] = 'C4', [61] = 'C#4',
      [127] = 'G9',
    } do
      expect(midi.note_name(number)).to.be_equal_to(name)
    end
    expect(midi.note_name(61, {flats = true})).to.be_equal_to('Db4')
    expect(midi.note_name(60, {middle_c_octave = 3})).to.be_equal_to('C3')
    expect(midi.note_name(midi.percussion.acoustic_bass_drum))
      .to.be_equal_to('B1')
    expect(fails(midi.note_name, 128)).to.be_true()
  end)

  it('should be the counterpart of note numbers', function()
    for _, options in ipairs{{}, {flats = true}, {middle_c_octave = 5}} do
      for number = 0, 127 do
        expect(midi.note_number(midi.note_name(number, options), options))
          .to.be_equal_to(number)
      end
    end
  end)

  it('should be parsed', function()
    for name, number in pairs{
      c4 = 60, eb3 = 51, bb3 = 58, ['B#3'] = 60, Cb4 = 59, ['F##5'] = 79,
      Bbb3 = 57,
    } do
      expect(midi.note_number(name)).to.be_equal_to(number)
    end
    for _, name in ipairs{
      '', 'C', 'H4', 'C#b4', 'C4 ', 'Cb-1', 'G#9', '4', 'C--1', 'C99999',
      'C1537228672809129301',
    } do
      expect(fails(midi.note_number, name)).to.be_true()
    end
    expect(fails(midi.note_number, 60)).to.be_true()
  end)
end)

describe('Key names', function()
  it('should be given', function()
    expect(midi.key_name(0)).to.be_equal_to('C major')
    expect(midi.key_name(0, true)).to.be_equal_to('A minor')
    expect(midi.key_name(-7, false)).to.be_equal_to('Cb major')
    expect(midi.key_name(7, false)).to.be_equal_to('C# major')
    expect(midi.key_name(-7, true)).to.be_equal_to('Ab minor')
    expect(midi.key_name(7, true)).to.be_equal_to('A# minor')
    expect(fails(midi.key_name, 8)).to.be_true()
  end)

  it('should be parsed', function()
    for sharps_flats = -7, 7 do
      for _, is_minor in ipairs{true, false} do
        local name = midi.key_name(sharps_flats, is_minor)
        local key = event.KeySignatureEvent(0, midi.parse_key(name))
        expect(key.sharps_flats).to.be_equal_to(sharps_flats)
        expect(key.is_minor).to.be_equal_to(is_minor)
      end
    end
    expect(midi.parse_key('eb Minor').sharps_flats).to.be_equal_to(-6)
    for _, name in ipairs{'C', 'G# major', 'H minor', 'C dorian', ''} do
      expect(fails(midi.parse_key, name)).to.be_true()
    end
  end)
end)

describe('Transposing', function()
  local track = Track{
    on(1, 0, 2, 1), on(0, 0, 60, 1), off(4, 0, 2, 0), off(1, 0, 60, 0),
    on(1, 0, 125, 1), off(1, 0, 125, 0), END(3),
  }

  local function numbers(semitones, out_of_range)
    local result = track:transpose(semitones, {out_of_range = out_of_range})
    local parts = {}
    for i, note in ipairs(result:get_notes()) do
      parts[i] = note.start .. ':' .. note.note_number
    end
    expect(result:get_length()).to.be_equal_to(track:get_length())
    return table.concat(parts, ' ')
  end

  it('should treat notes out of range as asked', function()
    expect(fails(track.transpose, track, 5)).to.be_true()
    expect(fails(track.transpose, track, -5, {out_of_range = 'error'}))
      .to.be_true()
    expect(numbers(5, 'octave')).to.be_equal_to('1:7 1:65 7:118')
    expect(numbers(-5, 'octave')).to.be_equal_to('1:9 1:55 7:120')
    expect(numbers(200, 'octave')).to.be_equal_to('1:118 1:116 7:121')
    expect(numbers(5, 'clamp')).to.be_equal_to('1:7 1:65 7:127')
    expect(numbers(-5, 'clamp')).to.be_equal_to('1:0 1:55 7:120')
    expect(numbers(5, 'drop')).to.be_equal_to('1:7 1:65')
    expect(numbers(-5, 'drop')).to.be_equal_to('1:55 7:120')
    expect(numbers(200, 'drop')).to.be_equal_to('')
    expect(fails(track.transpose, track, 0, {out_of_range = 'x'}))
      .to.be_true()
    for _, semitones in ipairs{0.5, 1e17, -1e17, math.huge, '1'} do
      expect(fails(track.transpose, track, semitones,
        {out_of_range = 'octave'})).to.be_true()
    end
  end)

  it('should not leave a prefix without its text', function()
    local result = Track{
      event.PrefixAssignmentEvent(0, 3), on(0, 0, 120, 1), off(1, 0, 120, 0),
      event.TextEvent(0, 'a'), END(0),
    }:transpose(20, {out_of_range = 'drop'})
    expect(result == Track{event.TextEvent(1, 'a'), END(0)}).to.be_true()
  end)

  it('should transpose key signatures when asked to', function()
    local function transposed(sharps_flats, semitones)
      return Track{
        event.KeySignatureEvent(0, {sharps_flats = sharps_flats}),
      }:transpose(semitones, {key_signatures = true}).events[1].sharps_flats
    end
    expect(transposed(0, 2)).to.be_equal_to(2)
    expect(transposed(0, -2)).to.be_equal_to(-2)
    expect(transposed(0, 1)).to.be_equal_to(-5)
    expect(transposed(0, 6)).to.be_equal_to(6)
    expect(transposed(-1, 1)).to.be_equal_to(-6)
    expect(transposed(-7, 12)).to.be_equal_to(-7)
    expect(transposed(7, 1)).to.be_equal_to(2)
    local key = Track{event.KeySignatureEvent(0, {sharps_flats = 1})}
    expect(key:transpose(2) == key).to.be_true()
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
