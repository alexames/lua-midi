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

describe('Signature maps', function()
  local function time(time_delta, numerator, denominator)
    return event.TimeSignatureEvent(time_delta,
      {numerator = numerator, denominator = denominator})
  end
  local function key(time_delta, sharps_flats, is_minor)
    return event.KeySignatureEvent(time_delta,
      {sharps_flats = sharps_flats, is_minor = is_minor})
  end

  -- 'tick:numerator/denominator' for each change
  local function changes(map)
    local parts = {}
    for i, change in ipairs(map.changes) do
      parts[i] = string.format('%d:%d/%d', change.tick,
        change.event.numerator, change.event.denominator)
    end
    return table.concat(parts, ' ')
  end

  it('should start with 4/4 and C major', function()
    local file = MidiFile{tracks = {Track{time(10, 3, 4), key(0, -2, true)}}}
    expect(file:get_time_signature_map():get(9) == time(0, 4, 4))
      .to.be_true()
    expect(file:get_key_signature_map():get(9) == key(0, 0, false))
      .to.be_true()
    expect(MidiFile():get_time_signature_map():get(5) == time(0, 4, 4))
      .to.be_true()
  end)

  it('should find the signature in effect', function()
    local file = MidiFile{tracks = {
      Track{time(0, 3, 4), time(30, 6, 8), key(5, 1), time(5, 2, 2)},
      Track{on(0, 0, 60, 1), time(20, 5, 4), time(10, 7, 8)},
    }}
    local map = file:get_time_signature_map()
    expect(changes(map)).to.be_equal_to('0:3/4 20:5/4 30:7/8 40:2/2')
    for tick, numerator in pairs{
      [0] = 3, [19] = 3, [20] = 5, [29.5] = 5, [30] = 7, [39] = 7, [40] = 2,
      [1000] = 2,
    } do
      expect(map:get(tick).numerator).to.be_equal_to(numerator)
    end
    local keys = file:get_key_signature_map()
    expect(keys:get(34).sharps_flats).to.be_equal_to(0)
    expect(keys:get(35).sharps_flats).to.be_equal_to(1)
  end)

  it('should not follow later changes to the file', function()
    local signature = time(0, 3, 4)
    local map = MidiFile{tracks = {Track{signature}}}:get_time_signature_map()
    signature:set_time_signature(5, 4)
    expect(map:get(0).numerator).to.be_equal_to(3)
  end)

  it('should treat the patterns of format 2 separately', function()
    local file = MidiFile{format = 2, tracks = {
      Track{time(0, 3, 4)}, Track{key(0, 2)}}}
    expect(file:get_time_signature_map(1):get(0).numerator)
      .to.be_equal_to(3)
    expect(file:get_time_signature_map(2):get(0).numerator)
      .to.be_equal_to(4)
    expect(file:get_key_signature_map(2):get(0).sharps_flats)
      .to.be_equal_to(2)
    expect(pcall(file.get_time_signature_map, file)).to.be_false()
    expect(pcall(file.get_key_signature_map, file, 3)).to.be_false()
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

describe('Changing resolution', function()
  it('should round absolute ticks', function()
    local track = Track()
    for _ = 1, 30 do table.insert(track.events, on(1, 0, 60, 1)) end
    local file = MidiFile{format = 0, ticks = 3, tracks = {track}}
    local result = file:change_resolution(4)
    expect(result.ticks).to.be_equal_to(4)
    expect(result.tracks[1]:get_length()).to.be_equal_to(40)
    expect(near(result:get_duration(), file:get_duration())).to.be_true()
    expect(file.ticks).to.be_equal_to(3)
    expect(track.events[1].time_delta).to.be_equal_to(1)
  end)

  it('should be exact between multiples', function()
    local file = MidiFile{format = 0, ticks = 96, tracks = {Track{
      on(7, 0, 60, 1), off(5, 0, 60, 0), event.EndOfTrackEvent(3)}}}
    expect(file:change_resolution(480):change_resolution(96) == file)
      .to.be_true()
  end)

  it('should reject invalid resolutions and SMPTE division', function()
    local file = MidiFile{ticks = 96}
    expect(pcall(file.change_resolution, file, 0)).to.be_false()
    expect(pcall(file.change_resolution, file, 1.5)).to.be_false()
    file:set_smpte_timing(25, 40)
    expect(pcall(file.change_resolution, file, 96)).to.be_false()
    expect(pcall(Track().scale_ticks, Track(), 0)).to.be_false()
  end)
end)

describe('Slicing', function()
  local function cc(time_delta, number, value)
    return event.ControllerChangeEvent(time_delta, 0, number, value)
  end
  local EndOfTrack = event.EndOfTrackEvent

  -- Compares a track, less its End of Track event, with the given events
  local function check(track, ...)
    local expected = Track{...}
    table.insert(expected.events, track.events[#track.events])
    expect(tostring(track)).to.be_equal_to(tostring(expected))
    expect(track == expected).to.be_true()
  end

  local crossing = Track{
    on(0, 0, 60, 1), on(10, 0, 61, 1), off(5, 0, 61, 0), off(5, 0, 60, 9),
    on(5, 0, 62, 1), off(10, 0, 62, 0), on(5, 0, 63, 1), EndOfTrack(20),
  }

  it('should cut notes at the edges', function()
    local part = crossing:slice(15, 30)
    expect(notes(part)).to.be_equal_to('0+5:60 10+5:62')
    expect(part:get_length()).to.be_equal_to(15)
    expect(notes(crossing:slice(10, 45)))
      .to.be_equal_to('0+10:60 0+5:61 15+10:62 30+5:63')
    expect(notes(crossing)).to.be_equal_to('0+20:60 10+5:61 25+10:62 40+20:63')
  end)

  it('should drop notes crossing the edges when asked to', function()
    local options = {notes = 'drop'}
    expect(notes(crossing:slice(5, 30, options))).to.be_equal_to('5+5:61')
    expect(notes(crossing:slice(10, 35, options)))
      .to.be_equal_to('0+5:61 15+10:62')
  end)

  it('should give the whole track by default', function()
    expect(crossing:slice(0) == crossing).to.be_true()
    expect(crossing:slice(0, 1000) == crossing).to.be_true()
    expect(crossing:slice(41):get_notes()[1].is_terminated).to.be_false()
  end)

  it('should allow empty parts', function()
    check(crossing:slice(10, 10))
    check(crossing:slice(500))
    check(Track():slice(5, 9))
  end)

  it('should repeat the settings in effect', function()
    local track = Track{
      event.SequenceNameEvent(0, 'Lead'),
      event.SetTempoEvent(0, 400000), event.TextEvent(0, 'gone'),
      cc(0, 7, 90), event.ProgramChangeEvent(0, 0, 5), cc(1, 7, 100),
      event.PitchWheelChangeEvent(0, 0, 9000), cc(0, 123, 0),
      event.SystemExclusiveEvent(0, {1}), cc(9, 1, 3), EndOfTrack(5),
    }
    check(track:slice(10),
      event.SequenceNameEvent(0, 'Lead'), event.SetTempoEvent(0, 400000),
      event.ProgramChangeEvent(0, 0, 5), cc(0, 7, 100),
      event.PitchWheelChangeEvent(0, 0, 9000), cc(0, 1, 3))
    check(track:slice(10, nil, {state = false}), cc(0, 1, 3))
  end)

  it('should not repeat a tempo that is replaced at the start', function()
    local track = Track{
      event.SetTempoEvent(0, 400000), event.SetTempoEvent(10, 300000)}
    check(track:slice(10), event.SetTempoEvent(0, 300000))
  end)

  it('should keep a program with the bank it was chosen from', function()
    local track = Track{
      cc(0, 32, 2), cc(0, 0, 1), event.ProgramChangeEvent(0, 0, 5),
      cc(0, 0, 3), EndOfTrack(10),
    }
    check(track:slice(5), cc(0, 32, 2), cc(0, 0, 1),
      event.ProgramChangeEvent(0, 0, 5), cc(0, 0, 3))
  end)

  it('should repeat parameters and the selection', function()
    local track = Track(midi.rpn_events(0, 0, 0, 1536))
    for _, e in ipairs{
      cc(0, 99, 1), cc(0, 98, 2), cc(0, 6, 3), cc(10, 38, 4),
    } do table.insert(track.events, e) end
    local part = track:slice(5)
    check(part,
      cc(0, 101, 0), cc(0, 100, 0), cc(0, 6, 12), cc(0, 38, 0),
      cc(0, 99, 1), cc(0, 98, 2), cc(0, 6, 3), cc(0, 38, 0),
      cc(0, 101, 127), cc(0, 100, 127), cc(0, 99, 1), cc(0, 98, 2),
      cc(5, 38, 4))
    local changes = midi.parameter_changes(part)
    expect(changes[#changes].value).to.be_equal_to(388)
    -- Deselected at the end
    track = Track(midi.rpn_events(0, 0, 0, 1536))
    table.insert(track.events, EndOfTrack(10))
    check(track:slice(5), cc(0, 101, 0), cc(0, 100, 0), cc(0, 6, 12),
      cc(0, 38, 0), cc(0, 101, 127), cc(0, 100, 127))
  end)

  it('should repeat the number of a parameter that is sent in parts',
  function()
    local track = Track{
      cc(0, 101, 0), cc(0, 99, 1), cc(0, 98, 2), cc(10, 100, 5), cc(0, 6, 3)}
    local part = track:slice(5)
    check(part, cc(0, 101, 0), cc(0, 99, 1), cc(0, 98, 2), cc(5, 100, 5),
      cc(0, 6, 3))
    expect(midi.parameter_changes(part)[1].parameter).to.be_equal_to(5)
    -- The parameters that are repeated change the numbers too.
    track = Track{
      cc(0, 99, 1), cc(0, 98, 2), cc(0, 6, 3), cc(0, 99, 4),
      cc(0, 101, 0), cc(0, 100, 1), cc(0, 6, 9), cc(10, 98, 5), cc(0, 6, 6)}
    part = track:slice(5)
    check(part,
      cc(0, 99, 1), cc(0, 98, 2), cc(0, 6, 3), cc(0, 38, 0),
      cc(0, 101, 0), cc(0, 100, 1), cc(0, 6, 9), cc(0, 38, 0),
      cc(0, 99, 4), cc(0, 98, 2), cc(0, 101, 0), cc(0, 100, 1),
      cc(5, 98, 5), cc(0, 6, 6))
    local changes = midi.parameter_changes(part)
    expect(changes[#changes].parameter).to.be_equal_to(4 * 128 + 5)
  end)

  it('should not select a parameter after Reset All Controllers', function()
    local track = Track{
      cc(0, 99, 1), cc(0, 98, 2), cc(0, 6, 3), cc(0, 101, 0), cc(0, 121, 0),
      cc(10, 98, 5), cc(0, 6, 6)}
    local part = track:slice(5)
    check(part, cc(0, 99, 1), cc(0, 98, 2), cc(0, 6, 3), cc(0, 38, 0),
      cc(0, 121, 0), cc(5, 98, 5), cc(0, 6, 6))
    expect(#midi.parameter_changes(part))
      .to.be_equal_to(#midi.parameter_changes(track))
    -- Only the high byte of a number was sent since.
    track = Track{
      cc(0, 101, 0), cc(0, 100, 1), cc(0, 6, 3), cc(0, 121, 0),
      cc(0, 101, 0), cc(10, 6, 6)}
    part = track:slice(5)
    check(part, cc(0, 101, 0), cc(0, 100, 1), cc(0, 6, 3), cc(0, 38, 0),
      cc(0, 121, 0), cc(0, 101, 0), cc(5, 6, 6))
    expect(#midi.parameter_changes(part))
      .to.be_equal_to(#midi.parameter_changes(track))
  end)

  it('should repeat the parameter numbers of each channel and port',
  function()
    local function port(number)
      return event.PortChannelPrefixEvent(0, {number})
    end
    local function on(channel, delta, number, value)
      return event.ControllerChangeEvent(delta, channel, number, value)
    end
    local part = Track{
      on(1, 0, 101, 0), on(1, 0, 100, 0), on(2, 0, 101, 0), on(2, 0, 100, 1),
      port(1), on(1, 0, 99, 3), on(1, 0, 98, 4),
      on(1, 10, 6, 5), port(0), on(1, 0, 6, 12), on(2, 0, 6, 64)}:slice(5)
    local changes = {}
    for _, change in ipairs(midi.parameter_changes(part)) do
      table.insert(changes, ('%d/%d: %s %d = %d'):format(
        change.port, change.channel, change.is_registered and 'RPN' or 'NRPN',
        change.parameter, change.value))
    end
    expect(table.concat(changes, ', ')).to.be_equal_to(
      '1/1: NRPN 388 = 640, 0/1: RPN 0 = 1536, 0/2: RPN 1 = 8192')
  end)

  it('should not make up the high byte of a parameter', function()
    local track = Track{
      cc(0, 101, 0), cc(0, 100, 0), cc(0, 38, 50), cc(10, 7, 100)}
    check(track:slice(5), cc(0, 101, 0), cc(0, 100, 0), cc(0, 38, 50),
      cc(0, 101, 0), cc(0, 100, 0), cc(5, 7, 100))
    -- It stays as it is when the low byte is sent again.
    track = Track{
      cc(0, 101, 0), cc(0, 100, 0), cc(0, 6, 12), cc(1, 38, 50),
      cc(10, 7, 100)}
    check(track:slice(5), cc(0, 101, 0), cc(0, 100, 0), cc(0, 6, 12),
      cc(0, 38, 50), cc(0, 101, 0), cc(0, 100, 0), cc(6, 7, 100))
    -- A step can need it.
    track = Track{
      cc(0, 101, 0), cc(0, 100, 0), cc(0, 38, 127), cc(0, 96, 0),
      cc(10, 7, 100)}
    check(track:slice(5), cc(0, 101, 0), cc(0, 100, 0), cc(0, 6, 1),
      cc(0, 38, 0), cc(0, 101, 0), cc(0, 100, 0), cc(5, 7, 100))
  end)

  it('should repeat a high byte of 0 where it was sent', function()
    local function on_1(number, value)
      return event.ControllerChangeEvent(0, 1, number, value)
    end
    check(Track{
      cc(0, 101, 0), cc(0, 100, 0), cc(0, 6, 0), cc(0, 38, 50),
      cc(0, 100, 1), cc(0, 38, 127), on_1(101, 0), on_1(100, 0), on_1(38, 7),
      cc(10, 7, 100),
    }:slice(5),
      cc(0, 101, 0), cc(0, 100, 0), cc(0, 6, 0), cc(0, 38, 50),
      cc(0, 101, 0), cc(0, 100, 1), cc(0, 38, 127),
      on_1(101, 0), on_1(100, 0), on_1(38, 7),
      cc(0, 101, 0), cc(0, 100, 1), on_1(101, 0), on_1(100, 0), cc(5, 7, 100))
    -- Reset All Controllers does not change the values of parameters.
    check(Track{
      cc(0, 101, 0), cc(0, 100, 0), cc(0, 6, 12), cc(0, 121, 0),
      cc(0, 101, 0), cc(0, 100, 0), cc(0, 38, 5), cc(10, 7, 100),
    }:slice(5),
      cc(0, 121, 0), cc(0, 101, 0), cc(0, 100, 0), cc(0, 6, 12), cc(0, 38, 5),
      cc(0, 101, 0), cc(0, 100, 0), cc(5, 7, 100))
  end)

  it('should take settings from all tracks of a file', function()
    local file = MidiFile{format = 1, ticks = 96, tracks = {
      Track{event.SetTempoEvent(0, 400000),
            event.ProgramChangeEvent(5, 0, 1), EndOfTrack(20)},
      Track{event.ProgramChangeEvent(0, 0, 2), on(8, 0, 60, 1),
            off(8, 0, 60, 0)},
    }}
    local part = file:slice(10, 20)
    expect(part.ticks).to.be_equal_to(96)
    check(part.tracks[1], event.SetTempoEvent(0, 400000),
      event.ProgramChangeEvent(0, 0, 1))
    check(part.tracks[2], on(0, 0, 60, 1), off(6, 0, 60, 0))
    -- The patterns of format 2 are independent
    file.format = 2
    check(file:slice(10, 20).tracks[2], event.ProgramChangeEvent(0, 0, 2),
      on(0, 0, 60, 1), off(6, 0, 60, 0))
  end)

  it('should keep the order of settings of a shared channel', function()
    local file = MidiFile{format = 1, ticks = 96, tracks = {
      Track{cc(5, 0, 1), cc(5, 7, 80), EndOfTrack(9)},
      Track{event.ProgramChangeEvent(0, 0, 2), cc(1, 7, 90), EndOfTrack(9)},
    }}
    local part = file:slice(10)
    check(part.tracks[1], event.ProgramChangeEvent(0, 0, 2), cc(0, 7, 90),
      cc(0, 0, 1), cc(0, 7, 80))
    check(part.tracks[2])
  end)

  it('should leave out settings that a reset has undone', function()
    local reset = midi.sysex.gm_reset
    for _, channel in ipairs{0, 15} do
      local function program(number)
        return event.ProgramChangeEvent(0, channel, number)
      end
      local function control(number, value)
        return event.ControllerChangeEvent(0, channel, number, value)
      end
      local function check_after(events, ...)
        local track = Track{
          event.SequenceNameEvent(0, 'a'), event.SetTempoEvent(0, 400000),
          program(5), control(7, 90), control(101, 0), control(100, 1),
          control(6, 3), control(0, 8),
          event.PitchWheelChangeEvent(0, channel, 5),
          event.ChannelPressureChangeEvent(0, channel, 5)}
        track.events:extend(events)
        table.insert(track.events, EndOfTrack(20))
        check(track:slice(20), event.SequenceNameEvent(0, 'a'),
          event.SetTempoEvent(0, 400000), ...)
      end
      check_after{reset(10)}
      -- Also by one right at the start, which is part of the new track
      check_after({reset(20)}, reset(0))
      -- What was sent before it is not known any more: the bank, the number
      -- of a parameter, and the high byte of its value.
      check_after({reset(10), program(6), control(100, 1), control(6, 4)},
        program(6), control(100, 1))
      check_after(
        {reset(10), control(101, 0), control(100, 1), control(38, 4)},
        control(101, 0), control(100, 1), control(38, 4),
        control(101, 0), control(100, 1))
    end
  end)

  it('should keep settings if a reset is not for most devices', function()
    local gs, volume = midi.sysex.gs_reset().data, cc(0, 7, 5)
    for number, is_common in pairs{
      [0x00] = false, [0x0F] = false, [0x10] = true, [0x11] = false,
      [0x7F] = true,
    } do
      local data = {}
      for i, byte in ipairs(gs) do data[i] = i == 2 and number or byte end
      local track = Track{volume, event.SystemExclusiveEvent(5, data),
        EndOfTrack(5)}
      if is_common then
        check(track:slice(10))
      else
        check(track:slice(10), volume)
      end
    end
    for _, reset in ipairs{midi.sysex.gm_reset(5), midi.sysex.gm_off(5),
        midi.sysex.gm2_reset(5), midi.sysex.xg_reset(5),
        event.SystemResetEvent(5)} do
      check(Track{volume, reset, EndOfTrack(5)}:slice(10))
    end
    check(Track{volume, midi.sysex.master_volume(5, 1), EndOfTrack(5)}
      :slice(10), volume)
  end)

  it('should not make up the high byte of a parameter', function()
    -- It was not sent, but a step made one for a moment.
    check(Track{cc(0, 101, 0), cc(0, 100, 0), cc(0, 38, 127), cc(0, 96, 0),
        cc(0, 97, 0), EndOfTrack(5)}:slice(5),
      cc(0, 101, 0), cc(0, 100, 0), cc(0, 38, 127), cc(0, 101, 0),
      cc(0, 100, 0))
  end)

  it('should only take resets of the same port into account', function()
    local port = event.PortChannelPrefixEvent
    local file = MidiFile{format = 1, ticks = 96, tracks = {
      Track{port(0, 1), cc(0, 7, 5), midi.sysex.gs_reset(10), EndOfTrack(9)},
      Track{cc(0, 7, 6), event.SystemResetEvent(20), EndOfTrack(9)},
      Track{port(0, 1), cc(0, 10, 7), on(20, 0, 60, 1), off(5, 0, 60, 0)},
    }}
    local part = file:slice(15)
    check(part.tracks[1])
    check(part.tracks[2], cc(0, 7, 6), event.SystemResetEvent(5))
    check(part.tracks[3], port(5, 1), on(0, 0, 60, 1), off(5, 0, 60, 0))
    -- The settings before a reset at the start would be sent after it here.
    file.tracks[1], file.tracks[2] = file.tracks[2], file.tracks[1]
    file.tracks[2].events[3].time_delta = 20
    part = file:slice(20)
    check(part.tracks[1], event.SystemResetEvent(0))
    check(part.tracks[2], port(0, 1), midi.sysex.gs_reset(0))
    check(part.tracks[3], port(0, 1), on(0, 0, 60, 1), off(5, 0, 60, 0))
    -- The bank and the parameter that are selected on another port stay.
    local selected = Track{port(0, 1), cc(0, 0, 3), cc(0, 101, 0),
      cc(0, 100, 0), port(5, 0), event.SystemResetEvent(0), port(0, 1),
      event.ProgramChangeEvent(0, 0, 4), cc(0, 6, 5), EndOfTrack(5)}
    check(selected:slice(10), port(0, 1), cc(0, 0, 3),
      event.ProgramChangeEvent(0, 0, 4), cc(0, 101, 0), cc(0, 100, 0),
      cc(0, 6, 5), cc(0, 38, 0), cc(0, 101, 0), cc(0, 100, 0))
  end)

  it('should keep ports', function()
    local port = event.PortChannelPrefixEvent
    local track = Track{port(0, 1), cc(0, 7, 5), on(10, 0, 60, 1),
      off(5, 0, 60, 0)}
    check(track:slice(5), port(0, 1), cc(0, 7, 5), on(5, 0, 60, 1),
      off(5, 0, 60, 0))
  end)

  it('should reject invalid arguments', function()
    local track = Track()
    expect(pcall(track.slice, track, -1)).to.be_false()
    expect(pcall(track.slice, track, 1.5)).to.be_false()
    expect(pcall(track.slice, track, 5, 4)).to.be_false()
    expect(pcall(track.slice, track, 0, 1, {notes = 'x'})).to.be_false()
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
