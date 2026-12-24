-- test_editing.lua
-- Unit tests for the timing and editing tools

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local MidiFile, Track, TempoMap = midi.MidiFile, midi.Track, midi.TempoMap
local on, off = event.NoteBeginEvent, event.NoteEndEvent

_ENV = unit.create_test_env(_ENV)

local function near(a, b)
  return math.abs(a - b) < 1e-9
end

-- 'start+duration:note' for each note
local function notes(track)
  local parts = {}
  for i, note in ipairs(track:get_notes()) do
    parts[i] = string.format(
      '%d+%d:%d', note.start, note.duration, note.note_number)
  end
  return table.concat(parts, ' ')
end

describe('Absolute ticks', function()
  local track = Track{on(10, 0, 60, 1), off(20, 0, 60, 0)}

  it('should be given by the iterator', function()
    local ticks = {}
    for tick, e in track:absolute_events() do
      table.insert(ticks, tick .. e.class.__name)
    end
    expect(table.concat(ticks, ' '))
      .to.be_equal_to('10NoteBeginEvent 30NoteEndEvent')
    expect(track:get_length()).to.be_equal_to(30)
  end)

  it('should build a track in stable order', function()
    local built = Track.from_absolute{
      {tick = 5, event = event.EndOfTrackEvent(0)},
      {tick = 30, event = off(0, 0, 60, 0)},
      {tick = 10, event = event.TextEvent(7, 'a')},
      {tick = 10, event = event.TextEvent(0, 'b')},
    }
    expect(built == Track{
      event.TextEvent(10, 'a'), event.TextEvent(0, 'b'),
      off(20, 0, 60, 0), event.EndOfTrackEvent(0),
    }).to.be_true()
  end)
end)

describe('Tempo map', function()
  it('should follow tempo changes', function()
    local map = TempoMap(100, {
      {tick = 400, tempo = 250000}, {tick = 200, tempo = 1000000},
      {tick = 400, tempo = 2000000},
    })
    for tick, seconds in pairs{
      [0] = 0, [100] = 0.5, [200] = 1, [300] = 2, [400] = 3, [450] = 4,
    } do
      expect(near(map:tick_to_seconds(tick), seconds)).to.be_true()
      expect(near(map:seconds_to_tick(seconds), tick)).to.be_true()
    end
    expect(map:get_bpm(0)).to.be_equal_to(120)
    expect(map:get_bpm(399)).to.be_equal_to(60)
    expect(map:get_tempo(400)).to.be_equal_to(2000000)
  end)

  it('should ignore tempo with SMPTE division', function()
    local map = TempoMap(midi.SmpteDivision(25, 40),
      {{tick = 0, tempo = 1}, {tick = 500, tempo = 9}})
    expect(near(map:tick_to_seconds(1000), 1)).to.be_true()
    expect(near(map:seconds_to_tick(2), 2000)).to.be_true()
    map = TempoMap(midi.SmpteDivision(29.97, 1))
    expect(near(map:tick_to_seconds(30000), 1001)).to.be_true()
  end)

  it('should give the duration of a file', function()
    local file = MidiFile{format = 1, ticks = 100, tracks = {
      Track{event.SetTempoEvent(100, 1000000)},
      Track{on(0, 0, 60, 1), off(200, 0, 60, 0)},
    }}
    expect(near(file:get_duration(), 1.5)).to.be_true()
    expect(MidiFile():get_duration()).to.be_equal_to(0)
  end)

  it('should treat the patterns of format 2 separately', function()
    local file = MidiFile{format = 2, ticks = 100, tracks = {
      Track{event.SetTempoEvent(0, 1000000)},
      Track{on(100, 0, 60, 1)},
    }}
    expect(near(file:get_duration(2), 0.5)).to.be_true()
    expect(pcall(file.get_duration, file)).to.be_false()
    expect(pcall(file.get_duration, file, 3)).to.be_false()
  end)
end)

describe('Notes', function()
  it('should pair events by channel and number, oldest first', function()
    local track = Track{
      on(0, 0, 60, 1), on(10, 0, 60, 2), on(0, 1, 60, 3),
      off(10, 0, 60, 9), on(10, 0, 60, 0), off(10, 1, 60, 0),
    }
    expect(notes(track)).to.be_equal_to('0+20:60 10+20:60 10+30:60')
    expect(track:get_notes()[1].release_velocity).to.be_equal_to(9)
  end)

  it('should end unterminated notes with the track', function()
    local track = Track{
      off(0, 0, 60, 0), on(5, 0, 60, 1), event.EndOfTrackEvent(10)}
    local note = track:get_notes()[1]
    expect(note.duration).to.be_equal_to(10)
    expect(note.is_terminated).to.be_false()
  end)
end)

describe('Formats', function()
  local file = MidiFile{format = 1, ticks = 96, tracks = {
    Track{event.SetTempoEvent(0, 400000), event.EndOfTrackEvent(50)},
    Track{on(0, 0, 60, 1), off(96, 0, 60, 0), event.EndOfTrackEvent(4)},
    Track{on(48, 3, 72, 1), off(96, 3, 72, 0), event.EndOfTrackEvent(0)},
  }}

  it('should merge tracks', function()
    local merged = file:to_format_0()
    expect(merged.format).to.be_equal_to(0)
    expect(merged.tracks[1] == Track{
      event.SetTempoEvent(0, 400000), on(0, 0, 60, 1), on(48, 3, 72, 1),
      off(48, 0, 60, 0), off(48, 3, 72, 0), event.EndOfTrackEvent(0),
    }).to.be_true()
    expect(#file.tracks).to.be_equal_to(3)
    expect(#MidiFile():to_format_0().tracks).to.be_equal_to(1)
  end)

  it('should split channels', function()
    local split = file:to_format_0():to_format_1()
    expect(split.format).to.be_equal_to(1)
    expect(#split.tracks).to.be_equal_to(3)
    expect(notes(split.tracks[2])).to.be_equal_to('0+96:60')
    expect(notes(split.tracks[3])).to.be_equal_to('48+96:72')
    expect(split.tracks[1]:get_length()).to.be_equal_to(144)
  end)

  it('should keep SMPTE division', function()
    local smpte = MidiFile{ticks = midi.SmpteDivision(25, 40)}
    expect(smpte:to_format_0().ticks == smpte.ticks).to.be_true()
  end)

  it('should reject format 2', function()
    local patterns = MidiFile{format = 2}
    expect(pcall(patterns.to_format_0, patterns)).to.be_false()
    expect(pcall(patterns.to_format_1, patterns)).to.be_false()
  end)
end)

describe('Transposing', function()
  local track = Track{
    on(0, 0, 60, 1), event.PolyphonicKeyPressureEvent(0, 0, 60, 5),
    on(0, 9, 38, 1),
  }

  it('should move notes but not percussion', function()
    expect(track:transpose(-2) == Track{
      on(0, 0, 58, 1), event.PolyphonicKeyPressureEvent(0, 0, 58, 5),
      on(0, 9, 38, 1),
    }).to.be_true()
    expect(track.events[1].note_number).to.be_equal_to(60)
    expect(track:transpose(1, {percussion = true}).events[3].note_number)
      .to.be_equal_to(39)
  end)

  it('should reject notes out of range', function()
    expect(pcall(track.transpose, track, 68)).to.be_false()
  end)

  it('should apply to every track of a file', function()
    local file = MidiFile{tracks = {track, track}}:transpose(12)
    expect(file.tracks[2].events[1].note_number).to.be_equal_to(72)
  end)
end)

describe('Quantizing', function()
  it('should move notes and keep their length', function()
    local track = Track{
      on(5, 0, 60, 1), event.TextEvent(6, 'x'), off(30, 0, 60, 0),
      on(56, 0, 62, 1), off(10, 0, 62, 0), event.EndOfTrackEvent(0),
    }
    local result = track:quantize(48)
    expect(notes(result)).to.be_equal_to('0+36:60 96+10:62')
    expect(result.events[2] == event.TextEvent(11, 'x')).to.be_true()
    expect(notes(track)).to.be_equal_to('5+36:60 97+10:62')
  end)

  it('should not let a note cut off the next', function()
    local track = Track{
      on(0, 0, 60, 1), off(100, 0, 60, 0), on(0, 0, 60, 1),
      off(40, 0, 60, 0),
    }
    expect(notes(track:quantize(96))).to.be_equal_to('0+96:60 96+40:60')
  end)

  it('should support strength and moving note ends', function()
    local track = Track{on(20, 0, 60, 1), off(10, 0, 60, 0)}
    expect(notes(track:quantize(100, {strength = 0.5})))
      .to.be_equal_to('10+10:60')
    expect(notes(track:quantize(100, {ends = true})))
      .to.be_equal_to('0+100:60')
  end)

  it('should reject an invalid grid', function()
    expect(pcall(Track().quantize, Track(), 0)).to.be_false()
    expect(pcall(Track().quantize, Track(), 1.5)).to.be_false()
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
