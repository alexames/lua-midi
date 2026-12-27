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
  local name = event.SequenceNameEvent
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

  it('should move each track only as far as needed', function()
    local function part(channel, number)
      return Track{on(0, channel, number, 1), off(100, channel, number, 0)}
    end
    -- What comes later in a track does not matter.
    local first = Track{on(0, 0, 61, 1), off(50, 0, 61, 0), on(0, 1, 60, 1),
      off(50, 1, 60, 0)}
    local tracks = MidiFile.concatenate{
      file(1, 100, part(0, 60), Track{}, part(1, 60)),
      file(1, 100, first, part(1, 60), part(2, 60)),
    }.tracks
    expect(#tracks).to.be_equal_to(4)
    for i, numbers in ipairs{'60 61 60', '', '60 60', '60'} do
      local found = {}
      for k, note in ipairs(tracks[i]:get_notes()) do
        found[k] = note.note_number
      end
      expect(table.concat(found, ' ')).to.be_equal_to(numbers)
    end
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

  it('should keep the titles of moved files in the first track', function()
    local function part(title, number)
      return name(0, title), on(0, 0, number, 1), off(100, 0, number, 0)
    end
    -- One that is only information stays where it is.
    local function song(title)
      return file(1, 100, Track{name(0, title), port(0, 1), text(50, 'a'),
        END(50)}, Track{part('Piano', 60)}, Track{part('Bass', 60)})
    end
    local tracks = MidiFile.concatenate{song('One'), song('Two')}.tracks
    expect(#tracks).to.be_equal_to(4)
    expect_track(tracks[1], Track{name(0, 'One'), text(50, 'a'),
      event.TimeSignatureEvent(50), name(0, 'Two'), text(50, 'a'), END(50)})
    expect_track(tracks[2], Track{name(0, 'Piano'), on(0, 0, 60, 1),
      off(100, 0, 60, 0), END(100)})
    expect_track(tracks[3], Track{name(0, 'Bass'), on(0, 0, 60, 1),
      off(100, 0, 60, 0), part('Piano', 60)}:insert(200, END(0)))

    -- One with notes moves with them, and leaves its names there.
    local function duet(title)
      return file(1, 100, Track{name(0, title), tempo(0, 400000),
          on(0, 0, 60, 1), text(20, 'a'), name(30, title .. ' 2'),
          off(50, 0, 60, 0)}, Track{part('Bass', 60)})
    end
    tracks = MidiFile.concatenate{duet('One'), duet('Two')}.tracks
    expect(#tracks).to.be_equal_to(3)
    expect_track(tracks[1], Track{name(0, 'One'), tempo(0, 400000),
      on(0, 0, 60, 1), text(20, 'a'), name(30, 'One 2'), off(50, 0, 60, 0),
      event.TimeSignatureEvent(0), name(0, 'Two'), tempo(0, 400000),
      name(50, 'Two 2'), END(50)})
    expect_track(tracks[2], Track{name(0, 'Bass'), on(0, 0, 60, 1),
      off(100, 0, 60, 0), name(0, 'Two'), on(0, 0, 60, 1), text(20, 'a'),
      name(30, 'Two 2'), off(50, 0, 60, 0), END(0)})

    -- One without notes leaves what is about the whole file.
    local volume = event.ControllerChangeEvent(100, 0, 7, 0)
    local reset = event.SystemExclusiveEvent(0, {1})
    tracks = MidiFile.concatenate{
      file(1, 100, Track{END(100)}, Track{}, Track{volume}),
      file(1, 100, Track{name(0, 'Two'), text(0, 'a'), reset, prefix(0, 3),
        text(0, 'b')}, Track{part('Bass', 60)}),
    }.tracks
    expect(#tracks).to.be_equal_to(4)
    expect_track(tracks[1], Track{event.TimeSignatureEvent(100),
      name(0, 'Two'), text(0, 'a'), END(100)})
    expect_track(tracks[3], Track{volume, reset, prefix(0, 3), text(0, 'b'),
      END(100)})
    expect_track(tracks[4], Track{name(100, 'Bass'), on(0, 0, 60, 1),
      off(100, 0, 60, 0), END(0)})
  end)

  it('should repeat the first of several names at a tick', function()
    local notes = Track{on(0, 0, 60, 1), off(100, 0, 60, 0)}
    local song = file(1, 100, Track{name(0, 'Song'), name(0, 'Mix'),
      on(0, 0, 60, 1), name(10, 'Part'), name(10, 'A'), name(0, 'B'),
      off(80, 0, 60, 0)})
    local tracks =
      MidiFile.concatenate{file(1, 100, Track{END(100)}, notes), song}.tracks
    expect_track(tracks[2], Track{on(0, 0, 60, 1), off(100, 0, 60, 0),
      name(0, 'Song'), on(0, 0, 60, 1), name(20, 'A'), off(80, 0, 60, 0),
      END(0)})
  end)

  it('should not add more names each time a file is joined', function()
    local function song(title)
      return file(1, 100,
        Track{name(0, title), on(0, 0, 60, 1), off(100, 0, 60, 0)},
        Track{on(0, 0, 60, 1), off(100, 0, 60, 0)})
    end
    local joined = song('4')
    for i = 3, 1, -1 do joined = MidiFile.concatenate{song(i .. ''), joined} end
    for _, medley in ipairs{joined, MidiFile.concatenate{
        song('1'), song('2'), song('3'), song('4')}} do
      local names = {}
      for i, named in ipairs(medley:get_texts(name)) do
        names[i] = named.track .. ':' .. named.tick .. ':' .. named.text
      end
      expect(table.concat(names, ' ')).to.be_equal_to(
        '1:0:1 1:100:2 2:100:2 1:200:3 3:200:3 1:300:4 4:300:4')
    end
  end)

  it('should not give a file the title of the one before', function()
    local notes = Track{on(0, 0, 60, 1), off(100, 0, 60, 0)}
    local one = file(1, 100, Track{name(0, 'One'), END(100)}, notes)
    local untitled = file(1, 100, Track{END(100)}, notes)
    local late = file(1, 100, Track{text(10, 'a'), name(0, 'Late'),
      END(90)}, notes)
    local channel = file(1, 100, Track{prefix(0, 0), name(0, 'Piano'),
      END(100)}, notes)
    local empty = file(1, 100)
    local function get_titles(...)
      local titles = {}
      for i, named in ipairs(MidiFile.concatenate{...}:get_texts(name)) do
        titles[i] = named.tick .. ':' .. named.text
      end
      return table.concat(titles, ' ')
    end
    expect(get_titles(one, untitled, untitled, one))
      .to.be_equal_to('0:One 100: 300:One')
    expect(get_titles(one, late, late))
      .to.be_equal_to('0:One 100: 110:Late 200: 210:Late')
    expect(get_titles(one, channel, untitled))
      .to.be_equal_to('0:One 100: 100:Piano')
    expect(get_titles(one, empty, untitled)).to.be_equal_to('0:One 100:')
    expect(get_titles(one, empty, one)).to.be_equal_to('0:One 100:One')
    expect(get_titles(untitled, untitled)).to.be_equal_to('')
    expect(get_titles(untitled, late)).to.be_equal_to('110:Late')
    expect(get_titles(empty, one)).to.be_equal_to('0:One')
  end)

  it('should not repeat other names in the first track', function()
    -- Those of channels and other tracks, and those of a file that stays
    local last = Track{on(0, 0, 60, 1), off(100, 0, 60, 0)}
    local a = file(1, 100, Track{END(100)}, last)
    local b = file(1, 100, Track{on(0, 0, 60, 1), prefix(0, 3),
      name(0, 'Channel'), off(100, 0, 60, 0)}, Track{name(0, 'Track')})
    local tracks = MidiFile.concatenate{a, b}.tracks
    expect(#tracks).to.be_equal_to(3)
    expect_track(tracks[1], Track{event.TimeSignatureEvent(100), END(100)})
    a = file(1, 100, Track{name(0, 'Song'), on(0, 0, 60, 1),
      off(100, 0, 60, 0)})
    expect_track(a:loop(2).tracks[1], Track{name(0, 'Song'), on(0, 0, 60, 1),
      off(100, 0, 60, 0), event.TimeSignatureEvent(0), name(0, 'Song'),
      on(0, 0, 60, 1), off(100, 0, 60, 0), END(0)})
  end)

  it('should not move a prefix to another track', function()
    local a = file(1, 100, Track{text(10, 'marker'), END(90)},
      Track{on(0, 0, 60, 9), off(100, 0, 60, 0), prefix(0, 3), text(0, 'x')})
    for _, e in ipairs(a:loop(2).tracks[1].events) do
      expect(e.class == prefix).to.be_false()
    end
  end)

  it('should only move settings at the end of another track', function()
    local ending = {tempo(50, 400000), text(0, 'a'), END(0)}
    local a = file(1, 100, Track(ending), Track(ending)):loop(2)
    expect_track(a.tracks[1], Track{tempo(50, 400000), text(0, 'a'),
      tempo(0, 400000), tempo(0, 500000), event.TimeSignatureEvent(0),
      tempo(50, 400000), text(0, 'a'), END(0)})
    expect_track(a.tracks[2], Track{text(50, 'a'), tempo(50, 400000),
      text(0, 'a'), END(0)})
    a = file(1, 100, Track{END(100)}, Track{tempo(50, 400000)}):loop(2)
    expect_track(a.tracks[2], Track{tempo(50, 400000), tempo(100, 400000),
      END(50)})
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

describe('Shifting', function()
  local program, name = event.ProgramChangeEvent, event.SequenceNameEvent

  it('should keep what describes the track at the start', function()
    local number = event.SetSequenceNumberEvent(0, 1)
    local signature = event.TimeSignatureEvent(0)
    local offset = event.SMPTEOffsetEvent(0)
    local track = Track{
      number, name(0, 'a'), port(0, 1), tempo(0, 1), event.SystemResetEvent(0),
      offset, text(0, 'b'), program(0, 0, 5), port(0, 2), signature,
      on(0, 0, 60, 1), tempo(5, 2), port(0, 3), off(5, 0, 60, 0), END(3),
    }
    local copy = track:clone()
    expect_track(track:shift(100), Track{
      number, name(0, 'a'), port(0, 1), tempo(0, 1), offset, text(0, 'b'),
      signature, event.SystemResetEvent(100), program(0, 0, 5), port(0, 2),
      on(0, 0, 60, 1), tempo(5, 2), port(0, 3), off(5, 0, 60, 0), END(3),
    })
    expect(track == copy).to.be_true()
    expect(track:shift(0) == track).to.be_true()
  end)

  it('should tell what is sent from what describes the track', function()
    local sysex = event.SystemExclusiveEvent(0, {1})
    for _, sent in ipairs{
      sysex, event.EscapeEvent(0, {1}), event.TimingClockEvent(0),
      on(0, 0, 60, 1), program(0, 0, 5),
    } do
      -- The port only applies to what follows.
      local moved = sent:clone()
      moved.time_delta = 9
      expect_track(Track{sent, port(0, 1), text(0, 'a')}:shift(9),
        Track{text(0, 'a'), moved, port(0, 1), END(0)})
    end
    for _, described in ipairs{
      event.KeySignatureEvent(0), event.CopyrightEvent(0, 'c'),
      event.TrackInstrumentNameEvent(0, 'd'), event.ProgramNameEvent(0, 'e'),
      event.DeviceNameEvent(0, 'f'), event.SequencerSpecificEvent(0, {1}),
      event.MetaEvent(0, {1}, 0x60),
    } do
      sysex.time_delta = 9
      expect_track(
        Track{event.SystemExclusiveEvent(0, {1}), described}:shift(9),
        Track{described, sysex, END(0)})
    end
  end)

  it('should move what belongs to a place in the music', function()
    for _, placed in ipairs{
      event.MarkerEvent, event.LyricEvent, event.CueEvent} do
      expect_track(Track{placed(0, 'a'), text(0, 'b'), text(1, 'c')}:shift(9),
        Track{text(0, 'b'), placed(9, 'a'), text(1, 'c'), END(0)})
    end
  end)

  it('should keep channel prefixes with their text', function()
    expect_track(Track{
      prefix(0, 3), name(0, 'Bass'), program(0, 3, 5), name(0, 'All'),
      prefix(0, 4), text(0, 'a'), event.SequencerSpecificEvent(0, {1}),
      on(1, 4, 60, 1), END(0),
    }:shift(9), Track{
      name(0, 'All'), prefix(9, 3), name(0, 'Bass'), program(0, 3, 5),
      prefix(0, 4), text(0, 'a'), event.SequencerSpecificEvent(0, {1}),
      on(1, 4, 60, 1), END(0),
    })
  end)

  it('should make tracks longer', function()
    expect_track(Track():shift(5), Track{END(5)})
    expect_track(Track{tempo(0, 1)}:shift(5), Track{tempo(0, 1), END(5)})
    expect_track(Track{tempo(0, 1), END(2)}:shift(5),
      Track{tempo(0, 1), END(7)})
  end)

  it('should reject other than whole numbers from 0', function()
    for _, ticks in ipairs{-1, 0.5, '1', math.huge, 0 / 0} do
      expect(pcall(Track().shift, Track(), ticks)).to.be_false()
    end
    expect(pcall(Track().shift, Track())).to.be_false()
  end)
end)

describe('Editing whole files', function()
  local function song()
    return MidiFile{ticks = 100, tracks = {
      Track{tempo(0, 500000), tempo(100, 1000000), END(100)},
      Track{on(0, 0, 60, 1), off(100, 0, 60, 0), END(0)},
    }}
  end

  it('should shift all tracks', function()
    local file = song()
    local later = file:shift(200)
    expect(file == song()).to.be_true()
    expect(later == MidiFile{ticks = 100, tracks = {
      Track{tempo(0, 500000), tempo(300, 1000000), END(100)},
      Track{on(200, 0, 60, 1), off(100, 0, 60, 0), END(0)},
    }}).to.be_true()
    expect(later:get_duration()).to.be_equal_to(file:get_duration() + 1)
    -- Every pattern of a format 2 file starts later.
    file.format = 2
    later.format = 2
    expect(file:shift(200) == later).to.be_true()
  end)

  it('should scale the ticks of all tracks', function()
    local file = song()
    local faster = file:scale_ticks(0.5)
    expect(file == song()).to.be_true()
    expect(faster == MidiFile{ticks = 100, tracks = {
      Track{tempo(0, 500000), tempo(50, 1000000), END(50)},
      Track{on(0, 0, 60, 1), off(50, 0, 60, 0), END(0)},
    }}).to.be_true()
    file:set_smpte_timing(25, 4)
    local slower = file:scale_ticks(2.5)
    expect(slower == MidiFile{ticks = midi.SmpteDivision(25, 4), tracks = {
      Track{tempo(0, 500000), tempo(250, 1000000), END(250)},
      Track{on(0, 0, 60, 1), off(250, 0, 60, 0), END(0)},
    }}).to.be_true()
    expect(slower:get_duration()).to.be_equal_to(2.5 * file:get_duration())
  end)
end)

describe('Playing files that reset devices together', function()
  local sysex = midi.sysex
  local gm, gs, xg = sysex.gm_reset, sysex.gs_reset, sysex.xg_reset
  local name = event.SequenceNameEvent
  local program, bend = event.ProgramChangeEvent, event.PitchWheelChangeEvent

  local function file(ticks, ...)
    return MidiFile{format = 1, ticks = ticks, tracks = {...}}
  end

  -- A track that ends with a note
  local function track(...)
    local result = Track{...}
    for _, e in ipairs{on(3, 0, 60, 1), off(9, 0, 60, 0), END(0)} do
      result.events:insert(e)
    end
    return result
  end

  local function song(...) return file(100, track(...)) end

  local function expect_merged(files, ...)
    local merged = MidiFile.merge(files)
    expect(#merged.tracks).to.be_equal_to(select('#', ...))
    for i, expected in ipairs{...} do
      expect_track(merged.tracks[i], expected)
    end
  end

  it('should do so once, before anything else is sent', function()
    -- All resets before the first note, in their order
    local late = file(100, Track{gs(4), on(5, 0, 60, 1), xg(0), END(0)},
      Track{gm(2), on(1, 1, 60, 0), event.SystemResetEvent(0),
        program(1, 1, 6), END(0)})
    expect_merged({song(program(0, 0, 5)), late, song(xg(0))},
      track(gm(0), on(0, 1, 60, 0), event.SystemResetEvent(0), gs(0),
        program(0, 0, 5)),
      Track{on(9, 0, 60, 1), END(0)}, Track{program(4, 1, 6), END(0)},
      track())
    expect_track(late.tracks[1], Track{gs(4), on(5, 0, 60, 1), xg(0), END(0)})
    expect_merged({file(100), song(xg(0))}, track(xg(0)))
    -- A file without notes sends all of its own before the first one.
    expect_merged({
      file(100, Track{name(0, 'a'), gm(5), xg(9), END(1)}), song(gs(0))},
      Track{name(0, 'a'), gm(0), xg(0), END(15)}, track())
    -- Events can still be added with the methods of a list.
    local events = MidiFile.merge{file(100, Track{END(1)}), song(gs(0))}
      .tracks[1].events
    events:insert(program(0, 0, 5))
    expect(#events).to.be_equal_to(3)
  end)

  it('should do so after what describes the first track', function()
    local offset = event.SMPTEOffsetEvent(0)
    local number = event.SetSequenceNumberEvent(0, 7)
    expect_merged({
      song(offset, number, name(0, 'a'), tempo(0, 1), program(0, 0, 5)),
      song(gs(0))},
      track(offset, number, name(0, 'a'), tempo(0, 1), gs(0),
        program(0, 0, 5)), track())
    for _, start in ipairs{
      event.SetSequenceNumberEvent(1, 7), prefix(0, 3), port(0, 1),
      sysex.master_volume(0, 5), END(0),
    } do
      expect_merged({file(100, Track{start, END(9)}), song(gs(0))},
        Track{gs(0), start, END(9)}, track())
    end
  end)

  it('should keep the resets of the first file', function()
    expect_merged({song(program(0, 0, 4), gm(0), program(0, 0, 5)),
      song(gs(0))}, track(program(0, 0, 4), gm(0), program(0, 0, 5)), track())
    -- A late one would undo what the other files send before it.
    expect_merged({
      song(name(0, 'a'), tempo(0, 1), program(0, 0, 4), gm(1)),
      song(gs(0), bend(0, 1, 5))},
      Track{name(0, 'a'), tempo(0, 1), program(0, 0, 4), gm(0),
        on(4, 0, 60, 1), off(9, 0, 60, 0), END(0)},
      track(bend(0, 1, 5)))
    -- Those after the first note stay.
    expect_merged({
      file(100, track(), track(gm(0), sysex.master_volume(0, 9), gs(1), xg(5))),
      song(gm(0))},
      track(gm(0), sysex.master_volume(0, 9), gs(0)), track(xg(6)), track())
    expect_merged({
      file(100, Track{on(0, 0, 60, 1), off(5, 0, 60, 0), gm(1), END(0)}),
      song(gs(0))},
      Track{gs(0), on(0, 0, 60, 1), off(5, 0, 60, 0), gm(1), END(0)}, track())
  end)

  it('should leave out what their own resets undo', function()
    local volume, same = sysex.master_volume(0, 9), program(0, 0, 5)
    local early = song(same, bend(0, 1, 6), volume, gm(1), same)
    local left = track(program(1, 0, 5))
    expect_merged({song(gs(0)), early}, track(gs(0)), left)
    -- The one whose resets are used keeps it, but before them.
    expect_merged({early, early},
      track(same, bend(0, 1, 6), volume, gm(0), program(1, 0, 5)), left)
    -- A note off is not a note.
    expect_merged({song(gs(0)), song(off(0, 0, 60, 0), gm(5))},
      track(gs(0)), Track{on(8, 0, 60, 1), off(9, 0, 60, 0), END(0)})
  end)

  it('should keep what is only reset on some devices', function()
    local function reset(number)
      local message = gs(0)
      message.data[2] = number
      return message
    end
    local volume = sysex.master_volume(0, 9)
    for _, number in ipairs{0x10, 0x7F} do
      local other = song(program(0, 0, 3), reset(0), program(0, 0, 4),
        reset(number), program(0, 0, 5), volume, reset(0), program(0, 0, 6))
      expect_merged({song(gm(0)), other}, track(gm(0)),
        track(program(0, 0, 5), volume, program(0, 0, 6)))
      expect_merged({song(), other},
        track(program(0, 0, 3), reset(0), program(0, 0, 4), reset(number),
          program(0, 0, 5), volume, reset(0)), track(program(0, 0, 6)))
    end
    expect_merged(
      {song(gm(0)), song(program(0, 0, 4), event.SystemResetEvent(0))},
      track(gm(0)), track())
    -- The first file still decides.
    expect_merged({song(reset(0)), song(gs(0))}, track(reset(0)), track())
  end)

  it('should keep settings that are meant for other files', function()
    local volume = sysex.master_volume(0, 9)
    -- A reset only undoes what comes at the same tick.
    local settings = file(100, Track{
      volume, program(0, 0, 3), gm(0), program(0, 0, 4), gm(9), gs(0),
      program(0, 0, 5), END(0)})
    expect_merged({settings, song()}, settings.tracks[1], track())
    expect_merged({song(), settings},
      track(volume, program(0, 0, 3), gm(0)),
      Track{program(0, 0, 4), program(9, 0, 5), END(0)})
    -- They can come after several resets with pauses.
    local paused = file(100, Track{
      gm(0), xg(9), volume, gs(0), program(5, 0, 4), gm(0), END(0)})
    expect_merged({paused, song(bend(0, 1, 6))},
      Track{gm(0), xg(0), volume, gs(0), program(14, 0, 4), gm(0), END(0)},
      track(bend(0, 1, 6)))
    expect_merged({song(gs(0)), paused}, track(gs(0)),
      Track{program(14, 0, 4), END(0)})
    -- They can end with a reset, or be played twice.
    for _, setting in ipairs{volume, program(0, 0, 4)} do
      local ended = file(100, Track{setting, gm(9), END(0)})
      expect_merged({ended, song()}, ended.tracks[1], track())
      expect_merged({song(), ended}, track(), Track{setting, END(9)})
    end
    local twice = file(100, Track{gs(0), volume, END(50)}):loop(2)
    expect_merged({twice, song()}, twice.tracks[1], track())
    expect_merged({song(gs(0)), twice}, track(gs(0)),
      Track{volume, sysex.master_volume(50, 9), END(50)})
    -- Notes on another port do not matter.
    expect_merged({song(), file(100,
        Track{port(0, 1), volume, gm(9), port(0, 0), on(0, 0, 60, 1), END(0)})},
      track(), Track{port(0, 1), volume, port(9, 0), on(0, 0, 60, 1), END(0)})
  end)

  it('should do so for every port', function()
    expect_merged({song(port(0, 1), gm(0)),
        song(gs(0), port(0, 1), xg(0), port(0, 2), gm(0)),
        song(port(0, {200}), xg(0), port(0, 2), gs(0))},
      track(gs(0), port(0, 2), gm(0), port(0, {200}), xg(0), port(0, 0),
        port(0, 1), gm(0)),
      track(port(0, 1), port(0, 2)), track(port(0, {200}), port(0, 2)))
    -- The notes of one port are not on the others.
    expect_merged({song(), file(100,
        Track{gs(0), on(0, 0, 60, 1), END(0)},
        Track{port(0, 1), program(0, 0, 4), xg(0), on(0, 0, 60, 1), END(0)})},
      track(gs(0), port(0, 1), program(0, 0, 4), xg(0), port(0, 0)),
      Track{on(0, 0, 60, 1), END(0)},
      Track{port(0, 1), on(0, 0, 60, 1), END(0)})
    -- Neither are their settings.
    expect_merged({song(), file(100,
        Track{program(0, 0, 4), port(0, 1), program(0, 0, 5), xg(0),
          on(0, 0, 60, 1), END(0)})},
      track(port(0, 1), program(0, 0, 5), xg(0), port(0, 0)),
      Track{program(0, 0, 4), port(0, 1), on(0, 0, 60, 1), END(0)})
  end)

  it('should tell their order before ticks are rounded', function()
    expect_merged({file(24, track()), file(480,
        Track{gs(5), on(5, 0, 60, 1), off(470, 0, 60, 0), END(0)},
        Track{gm(1), program(6, 0, 5), END(0)})},
      track(gm(0), gs(0)),
      Track{on(1, 0, 60, 1), off(23, 0, 60, 0), END(0)},
      Track{program(0, 0, 5), END(0)})
  end)
end)

describe('Playing files together', function()
  local name = event.SequenceNameEvent

  local function file(format, ticks, ...)
    return MidiFile{format = format, ticks = ticks, tracks = {...}}
  end

  it('should follow the timing of the first file', function()
    local first = file(0, 100, Track{
      event.SetSequenceNumberEvent(0, 1), tempo(0, 1), on(0, 0, 60, 1),
      tempo(50, 2), off(50, 0, 60, 0), END(0)})
    local second = file(1, 50, Track{
      event.SetSequenceNumberEvent(0, 2), event.SMPTEOffsetEvent(0),
      name(0, 'b'), tempo(0, 3), event.TimeSignatureEvent(0),
      event.KeySignatureEvent(0), END(9),
    }, Track{
      on(0, 1, 62, 1), tempo(10, 4), off(20, 1, 62, 0), END(5),
    })
    local copies = {first:clone(), second:clone()}
    local merged = MidiFile.merge{first, second}
    expect(merged == file(1, 100, first.tracks[1],
      Track{name(0, 'b'), END(18)},
      Track{on(0, 1, 62, 1), off(60, 1, 62, 0), END(10)})).to.be_true()
    expect(first == copies[1] and second == copies[2]).to.be_true()
    merged.tracks[1].events[2].tempo = 9
    expect(first == copies[1]).to.be_true()
  end)

  it('should keep the other events of the later files', function()
    local sysex = midi.sysex
    local first = file(0, 100, Track{
      sysex.gm_reset(), tempo(0, 1), on(0, 0, 60, 1), off(9, 0, 60, 0), END(0)})
    local meta = event.MetaEvent
    local second = file(0, 100, Track{
      event.SetSequenceNumberEvent(0, 2), sysex.gm_reset(), port(0, 1),
      -- Plain meta events of these types are settings of the file too.
      meta(0, {1, 2, 3}, 0x51), meta(0, {4, 2, 24, 8}, 0x58),
      meta(0, {0, 0}, 0x59), meta(0, {0, 1}, 0x00),
      meta(0, {0, 0, 0, 0, 0}, 0x54), meta(0, {1}, 0x60),
      prefix(0, 3), name(0, 'Bass'), sysex.master_volume(0, 5),
      event.MarkerEvent(0, 'A'), event.ProgramChangeEvent(0, 3, 32),
      tempo(5, 4), sysex.master_volume(1, 6), on(1, 3, 40, 1),
      sysex.gs_reset(0), off(5, 3, 40, 0), END(2)})
    local expected = {first.tracks[1], Track{
      port(0, 1), meta(0, {1}, 0x60), prefix(0, 3), name(0, 'Bass'),
      sysex.master_volume(0, 5), event.MarkerEvent(0, 'A'),
      event.ProgramChangeEvent(0, 3, 32), sysex.master_volume(6, 6),
      on(1, 3, 40, 1), off(5, 3, 40, 0), END(2)}}
    local merged = MidiFile.merge{first, second}
    expect(#merged.tracks).to.be_equal_to(2)
    expect_track(merged.tracks[1], expected[1])
    expect_track(merged.tracks[2], expected[2])
  end)

  it('should accept a division of 0', function()
    local a = file(1, 100, Track{END(1)})
    a.ticks = 0
    expect(#MidiFile.merge{a, a}.tracks).to.be_equal_to(2)
  end)

  it('should have format 1 for any number of files', function()
    local one = file(0, 100, Track{END(5)})
    expect(MidiFile.merge{one} == file(1, 100, Track{END(5)})).to.be_true()
    local names = {}
    for _, track in ipairs(MidiFile.merge{
      file(1, 100, Track{name(0, 'a')}, Track{name(0, 'b')}),
      file(0, 100, Track{name(0, 'c')}),
      file(1, 100, Track{name(0, 'd')}, Track{name(0, 'e')}),
    }.tracks) do
      table.insert(names, track.events[1]:get_text())
    end
    expect(table.concat(names)).to.be_equal_to('abcde')
    expect(#MidiFile.merge{MidiFile(), one}.tracks).to.be_equal_to(1)
    expect(pcall(MidiFile.merge, {})).to.be_false()
  end)

  it('should reject files that cannot be combined', function()
    local one = file(1, 100, Track{END(5)})
    local division = midi.SmpteDivision
    for _, other in ipairs{
      file(2, 100, Track{END(5)}), file(1, division(25, 4), Track{END(5)}),
    } do
      expect(pcall(MidiFile.merge, {one, other})).to.be_false()
      expect(pcall(MidiFile.merge, {other, one})).to.be_false()
    end
    local film = file(1, division(25, 4), Track{END(5)})
    local merged = MidiFile.merge{
      film, file(1, division(25, 4), Track{END(6)})}
    expect(merged.ticks == division(25, 4)).to.be_true()
    merged.ticks.ticks_per_frame = 5
    expect(film.ticks == division(25, 4)).to.be_true()
    merged.ticks.ticks_per_frame = 4
    expect(pcall(MidiFile.merge, {
      merged, file(1, division(25, 8), Track{END(5)})})).to.be_false()
  end)

  it('should be told where files were combined that do not fit', function()
    local one = file(1, 100, Track{END(5)})
    for _, files in ipairs{
      {}, {one, file(2, 100, Track{END(5)})},
      {one, file(1, midi.SmpteDivision(25, 4), Track{END(5)})},
    } do
      for _, combine in ipairs{MidiFile.merge, MidiFile.concatenate} do
        local _, message = pcall(function() combine(files); return true end)
        expect(message:match('^[^:]*:?[^:]*test_track_editing%.lua:%d+: '))
          .to.be_truthy()
      end
    end
  end)

  it('should leave the array of files alone', function()
    local one, two = file(1, 100, Track{END(5)}), file(0, 50, Track{END(5)})
    for _, combine in ipairs{MidiFile.merge, MidiFile.concatenate} do
      local files = {one, two}
      combine(files)
      expect(#files).to.be_equal_to(2)
      expect(rawequal(files[1], one) and rawequal(files[2], two)).to.be_true()
      expect(two == file(0, 50, Track{END(5)})).to.be_true()
    end
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
