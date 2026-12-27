-- test_review_fixes.lua
-- Regression tests for damaged input, assigned fields and event routing

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local midi_io = require 'lua-midi.io'
local event = midi.event
local MidiFile, Track, Note = midi.MidiFile, midi.Track, midi.Note
local on, off = event.NoteBeginEvent, event.NoteEndEvent
local END = event.EndOfTrackEvent

_ENV = unit.create_test_env(_ENV)

local function bytes(hex)
  return (hex:gsub('%s*(%x%x)%s*', function(digits)
    return string.char(tonumber(digits, 16))
  end))
end

-- A format 1 file with a division of 96 and the given track contents
local function file_bytes(tracks_count, ...)
  local parts = {'MThd', bytes('00 00 00 06 00 01 00'),
    string.char(tracks_count), bytes('00 60')}
  for _, hex in ipairs{...} do
    local data = bytes(hex)
    table.insert(parts, 'MTrk\0\0\0' .. string.char(#data) .. data)
  end
  return table.concat(parts)
end

local function rewritten(track)
  local file = MidiFile{format = 0, tracks = {track}}
  return MidiFile.from_bytes(file:__tobytes()).tracks[1]
end

local function fails(f, ...)
  return not pcall(f, ...)
end

describe('Writing End of Track', function()
  it('should only happen at the end', function()
    local track = Track{
      on(0, 0, 60, 1), END(10), on(5, 0, 62, 1), END(3), END(4)}
    expect(rewritten(track) == Track{
      on(0, 0, 60, 1), on(15, 0, 62, 1), END(7)}).to.be_true()
    expect(track.events[3].time_delta).to.be_equal_to(5)
    expect(rewritten(Track{END(2), on(1, 0, 60, 1)}) == Track{
      on(3, 0, 60, 1), END(0)}).to.be_true()
  end)
end)

describe('Key signature mode', function()
  it('should be kept if unknown', function()
    local data = file_bytes(1, '00 FF 59 02 FD FF 00 FF 2F 00')
    local file = MidiFile.from_bytes(data)
    local key = file.tracks[1].events[1]
    expect(key.is_minor).to.be_false()
    expect(file:__tobytes() == data).to.be_true()
    expect(file:clone() == file).to.be_true()
    key:set_key_signature(-3, false)
    expect(key == event.KeySignatureEvent(0, {sharps_flats = -3}))
      .to.be_true()
  end)
end)

describe('Time division', function()
  it('should allow cloning a file with a division of 0', function()
    local data = 'MThd' .. bytes('00 00 00 06 00 01 00 00 00 00')
    local file = MidiFile.from_bytes(data)
    expect(file:clone() == file).to.be_true()
    expect(file:clone():__tobytes() == data).to.be_true()
  end)

  it('should be validated when written', function()
    for _, ticks in ipairs{0xE728, 1.5, -1, '96'} do
      local file = MidiFile()
      file.ticks = ticks
      expect(fails(file.__tobytes, file)).to.be_true()
    end
  end)
end)

describe('Format validation', function()
  it('should reject anything but 0, 1 and 2', function()
    for _, format in ipairs{1.5, 3, -1, 'song.mid'} do
      local valid, message = MidiFile(format):validate_format()
      expect(valid).to.be_false()
      expect(type(message)).to.be_equal_to('string')
    end
  end)
end)

describe('Assigned fields', function()
  it('should be validated when written', function()
    local cases = {
      {event.SetTempoEvent(0), 'tempo', 0x1000005},
      {event.SMPTEOffsetEvent(0), 'hours', 40},
      {event.SMPTEOffsetEvent(0), 'frame_rate', 23},
      {event.TimeSignatureEvent(0), 'denominator', 3},
      {event.KeySignatureEvent(0), 'sharps_flats', 20},
      {event.MIDITimeCodeQuarterFrameEvent(0, 1, 2), 'values', 20},
      {event.MIDITimeCodeQuarterFrameEvent(0, 1, 2), 'message_type', 8},
    }
    for _, case in ipairs(cases) do
      local e, field, value = case[1], case[2], case[3]
      e:write(midi_io.counting_writer())
      e[field] = value
      expect(fails(e.write, e, midi_io.counting_writer())).to.be_true()
    end
  end)

  it('should accept enum members', function()
    local program = event.ProgramChangeEvent(0, 0, 0)
    program.new_program_number = midi.instrument.violin
    local expected = event.ProgramChangeEvent(0, 0, 40)
    expect(program == expected).to.be_true()
    expect(tostring(program)).to.be_equal_to(tostring(expected))
    expect(rewritten(Track{program}).events[1] == expected).to.be_true()

    local note = on(0, 9, 0, 1)
    note.note_number = midi.percussion.acoustic_snare
    expect(Track{note}:get_notes()[1].note_number).to.be_equal_to(38)
  end)
end)

describe('Writing', function()
  it('should report a failure of the handle', function()
    local handle = {write = function() return nil, 'disk full' end}
    local file = MidiFile()
    local ok, message = pcall(file.write, file, handle)
    expect(ok).to.be_false()
    expect(tostring(message):match('disk full')).to.be_truthy()
    expect(fails(Track().write, Track(), handle)).to.be_true()
  end)

  it('should not need a context for channel events', function()
    local writer = midi_io.counting_writer()
    on(0, 0, 60, 1):write(writer)
    event.PitchWheelChangeEvent(0, 0, 1):write(writer)
    expect(writer.count).to.be_equal_to(8)
    local e = event.Event.read(midi_io.string_reader(bytes('00 90 3C 01')))
    expect(e == on(0, 0, 60, 1)).to.be_true()
  end)
end)

describe('Ports and channel prefixes', function()
  local port, prefix = event.PortChannelPrefixEvent, event.PrefixAssignmentEvent
  local text = event.TextEvent

  it('should be kept apart when merging', function()
    local merged = Track.merge{
      Track{port(0, 1), on(1, 0, 60, 1), off(2, 0, 60, 0)},
      Track{on(1, 0, 62, 1)},
      Track{prefix(0, 3), text(5, 'a')},
      Track{prefix(0, 4), text(5, 'b')},
    }
    expect(merged == Track{
      port(0, 1), on(1, 0, 60, 1), port(0, 0), on(0, 0, 62, 1),
      port(2, 1), off(0, 0, 60, 0),
      prefix(2, 3), text(0, 'a'), prefix(0, 4), text(0, 'b'), END(0),
    }).to.be_true()
  end)

  it('should not change a single track', function()
    local track = Track{port(0, 1), prefix(0, 3), text(0, 'a'),
      on(0, 3, 60, 1), text(0, 'b'), prefix(1, 4), text(0, 'c'), END(0)}
    expect(Track.merge{track} == track).to.be_true()
  end)

  it('should follow their channel when splitting', function()
    local tracks = Track{
      port(0, 1), prefix(0, 3), text(0, 'three'), event.SetTempoEvent(0),
      prefix(0, 4), text(0, 'four'), on(1, 3, 60, 1), on(0, 4, 60, 1),
    }:split_channels()
    expect(#tracks).to.be_equal_to(3)
    expect(tracks[1] == Track{port(0, 1), event.SetTempoEvent(0), END(1)})
      .to.be_true()
    expect(tracks[2] == Track{
      prefix(0, 3), text(0, 'three'), port(1, 1), on(0, 3, 60, 1), END(0),
    }).to.be_true()
    expect(tracks[3] == Track{
      prefix(0, 4), text(0, 'four'), port(1, 1), on(0, 4, 60, 1), END(0),
    }).to.be_true()
  end)

  it('should tolerate an invalid prefix', function()
    expect(#Track{prefix(0, {200}), text(0, 'a')}:split_channels())
      .to.be_equal_to(1)
  end)
end)

describe('Long gaps', function()
  it('should be bridged', function()
    local longest = 0x0FFFFFFF
    local track = Track{on(longest, 0, 60, 1), on(longest, 1, 60, 1)}
    local split = track:split_channels()
    for _, part in ipairs(split) do
      expect(rewritten(part):get_length()).to.be_equal_to(2 * longest)
    end
    expect(split[3]:get_notes()[1].start).to.be_equal_to(2 * longest)
  end)
end)

describe('Building from notes', function()
  it('should be the counterpart of get_notes', function()
    local notes = {
      Note(0, 10, 0, 60, 1, 5), Note(10, 0, 0, 60, 2), Note(10, 7, 0, 60, 3),
      Note(12, 8, 1, 64, 4, 0, false),
    }
    local track = Track.from_notes{notes[4], notes[1], notes[2], notes[3]}
    expect(track:get_length()).to.be_equal_to(20)
    local result = track:get_notes()
    expect(#result).to.be_equal_to(#notes)
    for i, note in ipairs(notes) do
      expect(result[i] == note).to.be_true()
      expect(note:clone() == note).to.be_true()
    end
    expect(notes[1] == notes[2]).to.be_false()
    expect(Track.from_notes{} == Track{END(0)}).to.be_true()
  end)

  it('should give each note its own note off', function()
    for _, notes in ipairs{
      {Note(7, 3, 0, 60, 1, 11), Note(5, 5, 0, 60, 2, 22)},
      {Note(0, 15, 0, 60, 1, 11), Note(0, 5, 0, 60, 2, 22)},
      {Note(10, 5, 0, 60, 1, 11), Note(10, 0, 0, 60, 2, 22)},
      {Note(0, 9, 0, 60, 1, 0, false), Note(0, 9, 0, 60, 2, 8)},
    } do
      -- The second one starts or ends first.
      local result = Track.from_notes(notes):get_notes()
      expect(#result).to.be_equal_to(2)
      expect(result[1] == notes[2]).to.be_true()
      expect(result[2] == notes[1]).to.be_true()
    end
    local lengths = {}
    for _, note in ipairs(Track.from_notes{
        Note(0, 5, 0, 60, 5), Note(0, 9, 0, 60, 9), Note(0, 7, 0, 60, 7)}
        :get_notes()) do
      expect(note.velocity).to.be_equal_to(note.duration)
      table.insert(lengths, note.duration)
    end
    expect(table.concat(lengths, ' ')).to.be_equal_to('5 7 9')
  end)

  it('should keep the order of notes at the same tick', function()
    local track = Track.from_notes{
      Note(0, 7, 0, 60, 1), Note(0, 9, 0, 64, 2), Note(0, 5, 0, 60, 3),
      Note(5, 0, 0, 62, 4), Note(5, 4, 0, 60, 5)}
    expect(track == Track{
      on(0, 0, 60, 3), on(0, 0, 64, 2), on(0, 0, 60, 1), off(5, 0, 60, 0),
      on(0, 0, 62, 4), off(0, 0, 62, 0), on(0, 0, 60, 5), off(2, 0, 60, 0),
      off(2, 0, 64, 0), off(0, 0, 60, 0), END(0)}).to.be_true()
    -- The first and the last one end together, but were not listed so.
    expect(Track.from_notes{
      Note(2, 3, 0, 60, 1, 7), Note(5, 4, 0, 60, 2, 8), Note(1, 4, 0, 64, 3),
      Note(0, 5, 0, 60, 4, 9)} == Track{
      on(0, 0, 60, 4), on(1, 0, 64, 3), on(1, 0, 60, 1), off(3, 0, 60, 9),
      off(0, 0, 64, 0), off(0, 0, 60, 7), on(0, 0, 60, 2), off(4, 0, 60, 8),
      END(0)}).to.be_true()
  end)

  it('should put notes without a port on port 0', function()
    local note = {start = 1, duration = 5, channel = 2, note_number = 60,
      velocity = 3, release_velocity = 4, is_terminated = true}
    expect(Track.from_notes{note} ==
      Track{on(1, 2, 60, 3), off(5, 2, 60, 4), END(0)}).to.be_true()
  end)

  it('should say where it was called with a wrong note', function()
    for _, note in ipairs{
        Note(-1, 1, 0, 60, 1), Note(0, 0.5, 0, 60, 1), Note(0, 1, 0, 60, 0)} do
      local ok, message = pcall(function()
        Track.from_notes{note}
        return true
      end)
      expect(ok).to.be_false()
      expect(message:match('^.*test_review_fixes%.lua:%d+: ')).to.be_truthy()
    end
  end)
end)

describe('Quantizing notes to one tick', function()
  it('should keep the last of them', function()
    local result = Track{
      on(1, 0, 60, 1), off(2, 0, 60, 0), on(1, 0, 60, 2), off(30, 0, 60, 0),
    }:quantize(100)
    expect(result == Track{on(0, 0, 60, 2), off(30, 0, 60, 0), END(0)})
      .to.be_true()
  end)

  it('should keep a note that has no length to begin with', function()
    local result = Track{
      on(1, 0, 60, 1), off(0, 0, 60, 0), on(1, 0, 60, 2), off(30, 0, 60, 0),
    }:quantize(100)
    expect(#result:get_notes()).to.be_equal_to(2)
  end)
end)

describe('Reading damaged files leniently', function()
  local lenient = {lenient = true}
  local note = '00 90 3C 01 '

  local function expect_events(data, ...)
    expect(fails(MidiFile.from_bytes, data)).to.be_true()
    local file = MidiFile.from_bytes(data, lenient)
    expect(#file.tracks).to.be_equal_to(select('#', ...))
    for i, expected in ipairs{...} do
      expect(file.tracks[i] == expected).to.be_true()
    end
  end

  it('should keep the events before a truncation', function()
    local data = file_bytes(1, note .. note .. '00 FF 2F 00')
    expect_events(data:sub(1, -6), Track{on(0, 0, 60, 1)})
  end)

  it('should keep the tracks there are', function()
    local track = Track{on(0, 0, 60, 1), END(0)}
    local data = file_bytes(2, note .. '00 FF 2F 00')
    expect_events(data, track)
    expect_events(data .. 'MTrk\0', track)
  end)

  it('should read the tracks after a damaged one', function()
    expect_events(file_bytes(2, '00 3C 01', '00 FF 2F 00'),
      Track{}, Track{END(0)})
  end)

  it('should keep undefined status bytes', function()
    expect_events(file_bytes(1, note .. '05 F9 00 3C 02 00 FF 2F 00'), Track{
      on(0, 0, 60, 1), event.EscapeEvent(5, {0xF9}), on(0, 0, 60, 2), END(0)})
  end)
end)

describe('String representation', function()
  it('should show text', function()
    expect(tostring(event.TextEvent(3, 'a "b"\n\\')))
      .to.be_equal_to('TextEvent(3, "a \\"b\\"\\010\\\\")')
  end)

  it('should show the type of a plain meta event', function()
    expect(tostring(event.MetaEvent(0, {1, 2}, 0x60)))
      .to.be_equal_to('MetaEvent(0, type=0x60, 1, 2)')
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
