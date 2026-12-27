-- test_track_editing.lua
-- Unit tests for inserting, filtering, joining and repeating

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local MidiFile, Track = midi.MidiFile, midi.Track
local on, off = event.NoteBeginEvent, event.NoteEndEvent
local END, text = event.EndOfTrackEvent, event.TextEvent
local port, prefix = event.PortChannelPrefixEvent, event.PrefixAssignmentEvent
local tempo = event.SetTempoEvent

_ENV = unit.create_test_env(_ENV)

local function expect_track(track, expected)
  expect(tostring(track)).to.be_equal_to(tostring(expected))
end

describe('Inserting', function()
  local track = Track{on(0, 0, 60, 1), off(10, 0, 60, 0), END(5)}

  it('should keep other events in place', function()
    local added = text(0, 'a')
    expect_track(track:insert(10, added), Track{
      on(0, 0, 60, 1), off(10, 0, 60, 0), text(0, 'a'), END(5)})
    expect_track(track:insert(4, {text(1, 'a'), text(2, 'b')}), Track{
      on(0, 0, 60, 1), text(5, 'a'), text(2, 'b'), off(3, 0, 60, 0), END(5)})
    expect_track(track:insert(20, added), Track{
      on(0, 0, 60, 1), off(10, 0, 60, 0), text(10, 'a'), END(0)})
    expect(added.time_delta).to.be_equal_to(0)
    expect(track:get_length()).to.be_equal_to(15)
    expect(track:insert(3, {}) == track).to.be_true()
    expect(#track:insert(3, midi.rpn_events(0, 0, 0, 256)).events)
      .to.be_equal_to(9)
  end)

  it('should use the port in effect unless one is given', function()
    local ported = Track{port(0, 1), on(0, 0, 60, 1), off(10, 0, 60, 0)}
    expect_track(ported:insert(5, on(0, 0, 61, 1)), Track{
      port(0, 1), on(0, 0, 60, 1), on(5, 0, 61, 1), off(5, 0, 60, 0), END(0)})
    expect_track(ported:insert(5, {port(0, 2), on(0, 0, 61, 1)}), Track{
      port(0, 1), on(0, 0, 60, 1), port(5, 2), on(0, 0, 61, 1),
      port(5, 1), off(0, 0, 60, 0), END(0)})
  end)

  it('should find the port next to a prefix', function()
    local track = Track{prefix(5, 3), event.SystemExclusiveEvent(0, {1}),
      port(0, 1), END(10)}
    local notes = track:insert(9, on(0, 0, 60, 1)):get_notes()
    expect(notes[1].port).to.be_equal_to(1)
  end)

  it('should accept a track', function()
    expect_track(Track{text(1, 'a'), END(5)}:insert(2, track),
      Track{text(1, 'a'), on(1, 0, 60, 1), off(10, 0, 60, 0), END(5)})
  end)

  it('should keep a prefix with its text', function()
    expect_track(track:insert(0, {prefix(0, 3), text(0, 'a')}), Track{
      on(0, 0, 60, 1), prefix(0, 3), text(0, 'a'), off(10, 0, 60, 0), END(5)})
  end)

  it('should reject invalid ticks', function()
    for _, tick in ipairs{-1, 0.5, math.huge, '1'} do
      expect(pcall(track.insert, track, tick, text(0, ''))).to.be_false()
    end
  end)
end)

describe('Filtering', function()
  it('should keep ticks and length', function()
    local track = Track{
      text(1, 'a'), on(2, 0, 60, 1), text(3, 'b'), off(4, 0, 60, 0), END(5)}
    local ticks = {}
    local result = track:filter(function(e, tick)
      table.insert(ticks, tick)
      return e.class == event.TextEvent
    end)
    expect(table.concat(ticks, ' ')).to.be_equal_to('1 3 6 10')
    expect_track(result, Track{text(1, 'a'), text(5, 'b'), END(9)})
    expect_track(track:filter(function() return false end), Track{END(15)})
  end)

  it('should only change the routing if its events are removed', function()
    local track = Track{
      port(0, 1), on(0, 0, 60, 1), prefix(0, 2), text(0, 'a'), END(0)}
    expect_track(track:filter(function() return true end), track)
    expect_track(track:filter(function(e)
      return e.class ~= event.PortChannelPrefixEvent
        and e.class ~= event.PrefixAssignmentEvent
    end), Track{on(0, 0, 60, 1), text(0, 'a'), END(0)})
  end)

  it('should apply to the tracks of a file', function()
    local file = MidiFile{tracks = {Track{text(1, 'a')}, Track{text(2, 'b')}}}
    local result = file:filter(function(_, _, index) return index == 2 end)
    expect_track(result.tracks[1], Track{END(1)})
    expect_track(result.tracks[2], Track{text(2, 'b'), END(0)})
  end)
end)

describe('Joining tracks', function()
  it('should put them one after the other', function()
    expect_track(Track.concatenate{
      Track{on(1, 0, 60, 1), off(1, 0, 60, 0), END(1)},
      Track{on(2, 0, 62, 1), off(1, 0, 62, 0)},
    }, Track{
      on(1, 0, 60, 1), off(1, 0, 60, 0), on(3, 0, 62, 1), off(1, 0, 62, 0),
      END(0)})
    expect_track(Track.concatenate{}, Track{END(0)})
  end)

  it('should end notes and restore the port', function()
    expect_track(Track.concatenate{
      Track{port(0, 1), on(0, 0, 60, 1), END(4)},
      Track{on(0, 0, 60, 2), off(1, 0, 60, 0)},
    }, Track{
      port(0, 1), on(0, 0, 60, 1), off(4, 0, 60, 0),
      port(0, 0), on(0, 0, 60, 2), off(1, 0, 60, 0), END(0)})
  end)

  it('should repeat a track', function()
    local track = Track{
      event.SetSequenceNumberEvent(0, 1), on(0, 0, 60, 1), off(2, 0, 60, 0)}
    expect_track(track:loop(3), Track{
      event.SetSequenceNumberEvent(0, 1),
      on(0, 0, 60, 1), off(2, 0, 60, 0), on(0, 0, 60, 1), off(2, 0, 60, 0),
      on(0, 0, 60, 1), off(2, 0, 60, 0), END(0)})
    for _, count in ipairs{0, 1.5, -1, math.huge, '2'} do
      expect(pcall(track.loop, track, count)).to.be_false()
    end
  end)
end)

describe('Joining files', function()
  local function file(format, ticks, ...)
    return MidiFile{format = format, ticks = ticks, tracks = {...}}
  end

  it('should keep the timing of every file', function()
    local a = file(1, 100, Track{tempo(0, 1000000), END(100)},
      Track{on(0, 0, 60, 1), off(50, 0, 60, 0)})
    local b = file(1, 200, Track{END(400)})
    local joined = MidiFile.concatenate{a, b, a}
    expect(joined.ticks).to.be_equal_to(100)
    expect(#joined.tracks).to.be_equal_to(2)
    expect(joined:get_length()).to.be_equal_to(400)
    expect(joined:get_duration())
      .to.be_equal_to(2 * a:get_duration() + b:get_duration())
    expect(joined.tracks[2]:get_notes()[2].start).to.be_equal_to(300)
  end)

  it('should keep the signatures of every file', function()
    local a = file(0, 100, Track{
      event.TimeSignatureEvent(0, {numerator = 3}),
      event.KeySignatureEvent(0, {sharps_flats = 2}), END(150)})
    local b = file(0, 100, Track{END(400)})
    local joined = MidiFile.concatenate{a, b, a}
    expect(joined.format).to.be_equal_to(0)
    local times = joined:get_time_signature_map()
    local keys = joined:get_key_signature_map()
    for tick, expected in pairs{[149] = '3 2', [150] = '4 0', [550] = '3 2'} do
      expect(times:get(tick).numerator .. ' ' .. keys:get(tick).sharps_flats)
        .to.be_equal_to(expected)
    end
    -- The second time starts a measure, so it needs a time signature.
    expect(#b:loop(2):get_time_signature_map().changes).to.be_equal_to(2)
  end)

  it('should finish each file before starting the next', function()
    local shared = file(1, 100,
      Track{on(0, 0, 60, 9), off(50, 0, 60, 0), END(50)},
      Track{on(50, 0, 60, 8), off(50, 0, 60, 0),
        event.ControllerChangeEvent(0, 0, 123, 0)})
    local result = shared:loop(3)
    local count = 0
    for i, track in ipairs(result.tracks) do
      for _, note in ipairs(track:get_notes()) do
        count = count + 1
        expect(note.is_terminated).to.be_true()
        expect(note.duration).to.be_equal_to(50)
      end
    end
    expect(count).to.be_equal_to(6)
    local kinds = {}
    for tick, e in result:to_format_0().tracks[1]:absolute_events() do
      if tick == 100 then table.insert(kinds, e.class.__name) end
    end
    expect(table.concat(kinds, ' ')).to.be_equal_to('TimeSignatureEvent '
      .. 'NoteEndEvent ControllerChangeEvent NoteBeginEvent')
  end)

  it('should not hold notes with a pedal', function()
    local pedal = event.ControllerChangeEvent
    local function kinds_at_seam(a)
      local kinds = {}
      for tick, e in a:loop(2):to_format_0().tracks[1]:absolute_events() do
        if tick == 100 and e.channel then
          table.insert(kinds, e.class.__name)
        end
      end
      return table.concat(kinds, ' ')
    end
    local hand = Track{on(50, 0, 60, 9), off(50, 0, 60, 0)}
    expect(kinds_at_seam(file(1, 100,
      Track{pedal(0, 0, 64, 127), pedal(90, 0, 64, 0), END(10)}, hand)))
      .to.be_equal_to('NoteEndEvent ControllerChangeEvent')
    expect(kinds_at_seam(file(1, 100, Track{END(100)},
      Track{on(50, 0, 60, 9), off(50, 0, 60, 0), pedal(0, 0, 64, 127)})))
      .to.be_equal_to('NoteEndEvent ControllerChangeEvent')
  end)

  it('should keep system messages in order', function()
    local function sent(midi_file)
      local result = {}
      for tick, e in midi_file.tracks[1]:absolute_events() do
        if e.channel or e.class == event.SystemExclusiveEvent then
          e = e:clone()
          e.time_delta = tick
          table.insert(result, tostring(e))
        end
      end
      return table.concat(result, ' ')
    end
    local function reset(ticks, id)
      return event.SystemExclusiveEvent(ticks, {id})
    end
    local volume = event.ControllerChangeEvent(100, 0, 7, 0)
    for _, a in ipairs{
      file(1, 100, Track{END(100)}, Track{volume, reset(0, 1)}),
      file(1, 100, Track{reset(0, 1), END(100)}, Track{volume}),
      file(1, 100, Track{on(0, 0, 60, 1), off(50, 0, 60, 0), reset(50, 1)},
        Track{on(50, 0, 60, 1), off(50, 0, 60, 0), reset(0, 2)}),
      file(1, 100, Track{event.ProgramChangeEvent(0, 0, 4), END(100)},
        Track{on(100, 0, 60, 1)}),
    } do
      expect(sent(a:loop(3):to_format_0()))
        .to.be_equal_to(sent(a:to_format_0():loop(3)))
    end
    -- Notes that end before a reset do not add tracks.
    local a = file(1, 100, Track{reset(0, 1), END(100)},
      Track{on(10, 0, 60, 1), off(90, 0, 60, 0)})
    expect(#a:loop(5).tracks).to.be_equal_to(2)
  end)

  it('should only move tracks down if needed', function()
    local a = file(1, 100, Track{tempo(0, 1), on(0, 0, 60, 1),
      off(100, 0, 60, 0)}, Track{on(0, 0, 64, 1), off(100, 0, 64, 0)},
      Track{})
    expect(#a:loop(5).tracks).to.be_equal_to(3)
    a = file(1, 100, Track{tempo(0, 1), on(0, 0, 60, 1), off(50, 0, 60, 0)},
      Track{on(50, 0, 60, 1), off(50, 0, 60, 0)})
    local looped = a:loop(3)
    expect(#looped.tracks).to.be_equal_to(4)
    local count = 0
    for _, e in ipairs(looped.tracks[1].events) do
      if e.class == tempo then count = count + 1 end
    end
    expect(count).to.be_equal_to(3)
  end)

  it('should not move a prefix to another track', function()
    local a = file(1, 100, Track{text(10, 'marker'), END(90)},
      Track{on(0, 0, 60, 9), off(100, 0, 60, 0), prefix(0, 3), text(0, 'x')})
    for _, e in ipairs(a:loop(2).tracks[1].events) do
      expect(e.class == prefix).to.be_false()
    end
  end)

  it('should not be affected by settings at the end of a file', function()
    local a = file(1, 100, Track{tempo(0, 250000), END(100)},
      Track{tempo(100, 1000000)})
    expect(a:loop(2):get_duration()).to.be_equal_to(2 * a:get_duration())
    a = file(1, 100, Track{END(100)},
      Track{tempo(100, 1000000), event.TimeSignatureEvent(0, {numerator = 5})})
    local looped = a:loop(2)
    expect(looped:get_duration()).to.be_equal_to(2 * a:get_duration())
    expect(looped:get_time_signature_map():get(100).numerator)
      .to.be_equal_to(4)
  end)

  it('should end notes with their own track', function()
    local a = file(1, 100, Track{on(0, 0, 60, 1), END(10)}, Track{END(100)})
    expect(a:loop(2).tracks[1]:get_notes()[1].duration).to.be_equal_to(10)
  end)

  it('should accept a division of 0', function()
    local a = file(1, 100, Track{END(1)})
    a.ticks = 0
    expect(a:loop(2):get_length()).to.be_equal_to(2)
  end)

  it('should convert to format 1 if needed', function()
    local a = file(0, 100, Track{on(0, 0, 60, 1), off(9, 0, 60, 0)})
    local joined = MidiFile.concatenate{a, file(1, 100, Track{END(1)})}
    expect(joined.format).to.be_equal_to(1)
    expect(#joined.tracks).to.be_equal_to(2)
    expect(MidiFile.from_bytes(joined:__tobytes()) == joined).to.be_true()
  end)

  it('should reject files that do not fit', function()
    local smpte = file(1, 100)
    smpte:set_smpte_timing(25, 40)
    expect(MidiFile.concatenate{smpte, smpte}.ticks == smpte.ticks)
      .to.be_true()
    expect(pcall(MidiFile.concatenate, {smpte, file(1, 100)})).to.be_false()
    expect(pcall(MidiFile.concatenate, {file(2, 100)})).to.be_false()
    expect(pcall(MidiFile.concatenate, {})).to.be_false()
  end)

  it('should repeat a file', function()
    local a = file(1, 100, Track{tempo(0, 250000), tempo(100, 1000000),
      END(100)})
    expect(a:loop(3):get_duration()).to.be_equal_to(3 * a:get_duration())
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
