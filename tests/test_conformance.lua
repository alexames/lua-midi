-- test_conformance.lua
-- Compares the library with bytes taken from the Standard MIDI File
-- specification, so that a mistake made in both reading and writing is
-- still caught.

local llx = require 'llx'
local unit = require 'llx.unit'

local midi = require 'lua-midi'
local midi_io = require 'lua-midi.io'
local event = midi.event
local MidiFile, Track = midi.MidiFile, midi.Track

_ENV = unit.create_test_env(_ENV)

local END_OF_TRACK = '00 FF 2F 00'

-- 'F0 01' -> '\240\1'
local function bytes(hex)
  return (hex:gsub('%s+', ''):gsub('..', function(pair)
    return string.char(tonumber(pair, 16))
  end))
end

local function to_hex(data)
  return (data:gsub('.', function(character)
    return string.format('%02X ', character:byte())
  end):gsub(' $', ''))
end

-- A format 0 file holding one track of the given events.
local function file_bytes(events, options)
  options = options or {}
  local body = bytes(events)
  return bytes('4D 54 68 64' .. (options.header or '00 00 00 06')
      .. '00 00 00 01' .. (options.division or '01 E0')
      .. (options.extra or '') .. '4D 54 72 6B 00 00 00')
    .. string.char(#body) .. body
end

local function read_events(events, options)
  return MidiFile.from_bytes(file_bytes(events, options), options)
    .tracks[1].events
end

-- The events of a track as written, without the chunk header and the
-- End of Track event.
local function written(...)
  local file = MidiFile{format = 0, ticks = 480, tracks = {Track{...}}}
  local hex = to_hex(file:__tobytes():sub(23))
  local ending = ' ' .. END_OF_TRACK
  assert(hex:sub(-#ending) == ending)
  return hex:sub(1, -#ending - 1)
end

-- Checks both directions: reading `hex` gives `expected`, and writing
-- `expected` gives `hex`.
local function check(hex, expected)
  local events = read_events(hex .. END_OF_TRACK)
  expect(#events).to.be_equal_to(2)
  expect(events[1] == expected).to.be_true()
  expect(written(expected)).to.be_equal_to(hex)
end

describe('SysEx', function()
  it('should hold the data without the length', function()
    check('00 F0 05 7E 7F 09 01 F7',
      event.SystemExclusiveEvent(0, {0x7E, 0x7F, 0x09, 0x01}))
  end)

  it('should support messages split over several events', function()
    local hex = '00 F0 03 43 12 00 60 F7 02 01 F7'
    local events = read_events(hex .. END_OF_TRACK)
    expect(events[1].is_terminated).to.be_false()
    expect(events[1].data[3]).to.be_equal_to(0)
    expect(events[2] == event.EscapeEvent(0x60, {1, 0xF7})).to.be_true()
    expect(written(events[1], events[2])).to.be_equal_to(hex)
    expect(events[1]:clone() == events[1]).to.be_true()
    expect(events[2]:clone() == events[2]).to.be_true()
  end)

  it('should hold large messages', function()
    local data = {}
    for i = 1, 1100000 do data[i] = 1 end
    local sysex = event.SystemExclusiveEvent(0, data)
    expect(#sysex.data).to.be_equal_to(#data)
  end)

  it('should reject values that are not bytes', function()
    expect(pcall(event.SystemExclusiveEvent, 0, {256})).to.be_false()
    expect(pcall(event.TextEvent, 0, {'a'})).to.be_false()
  end)

  it('should reject values that are not data bytes', function()
    for _, data in ipairs{
        {0xF0, 0x7E, 0x7F, 0x09, 0x01, 0xF7}, {0x43, 0x80}, '\67\247',
        {300}} do
      local ok, message = pcall(event.SystemExclusiveEvent, 0, data)
      expect(ok).to.be_false()
      expect(message:find('must be 0-127, got', 1, true) ~= nil).to.be_true()
    end
    expect(pcall(event.SystemExclusiveEvent, 0, {0, 0x7F})).to.be_true()
    expect(pcall(event.SystemExclusiveEvent, 0)).to.be_true()
  end)

  it('should be kept as it is in a file even if invalid', function()
    for _, hex in ipairs{'00 F0 04 F0 43 80 F7', '05 F0 03 43 F7 81'} do
      local sysex = read_events(hex .. END_OF_TRACK)[1]
      expect(#sysex.data).to.be_equal_to(3)
      expect(written(sysex)).to.be_equal_to(hex)
      expect(read_events(hex .. END_OF_TRACK, {lenient = true})[1] == sysex)
        .to.be_true()
      local copy = sysex:clone()
      expect(copy == sysex).to.be_true()
      expect(written(copy)).to.be_equal_to(hex)
      copy.data[1] = 1
      expect(copy == sysex).to.be_false()
    end
  end)
end)

describe('System messages', function()
  it('should be carried by escape events', function()
    check('00 F7 02 F1 35', event.MIDITimeCodeQuarterFrameEvent(0, 3, 5))
    check('00 F7 03 F2 01 02', event.SongPositionPointerEvent(0, 257))
    check('00 F7 02 F3 07', event.SongSelectEvent(0, 7))
    check('00 F7 01 F6', event.TuneRequestEvent(0))
    check('00 F7 01 F8', event.TimingClockEvent(0))
    check('00 F7 01 FA', event.StartEvent(0))
    check('00 F7 01 FB', event.ContinueEvent(0))
    check('00 F7 01 FC', event.StopEvent(0))
    check('00 F7 01 FE', event.ActiveSensingEvent(0))
    check('00 F7 01 FF', event.SystemResetEvent(0))
  end)

  it('should keep other escaped bytes as they are', function()
    check('00 F7 02 F8 F8', event.EscapeEvent(0, {0xF8, 0xF8}))
    check('00 F7 02 F3 80', event.EscapeEvent(0, {0xF3, 0x80}))
    check('00 F7 00', event.EscapeEvent(0))
  end)

  it('should still be read when written bare', function()
    local events = read_events('00 F8' .. END_OF_TRACK)
    expect(events[1] == event.TimingClockEvent(0)).to.be_true()
  end)
end)

describe('Running status', function()
  local on = event.NoteBeginEvent

  it('should be used between channel events', function()
    expect(written(on(0, 0, 60, 1), on(0, 0, 61, 1)))
      .to.be_equal_to('00 90 3C 01 00 3D 01')
  end)

  it('should be cancelled by meta events', function()
    expect(written(on(0, 0, 60, 1), event.TextEvent(0, 'A'),
                   on(0, 0, 61, 1)))
      .to.be_equal_to('00 90 3C 01 00 FF 01 01 41 00 90 3D 01')
  end)
end)

describe('SMPTE offset', function()
  it('should hold the frame rate in the hours byte', function()
    for hours_byte, rate in pairs{
      ['02'] = 24, ['22'] = 25, ['42'] = 29.97, ['62'] = 30,
    } do
      check('00 FF 54 05 ' .. hours_byte .. ' 03 04 05 06',
        event.SMPTEOffsetEvent(0, {
          hours = 2, minutes = 3, seconds = 4, frames = 5,
          fractional_frames = 6, frame_rate = rate,
        }))
    end
  end)

  it('should keep the frame rate when the offset is set', function()
    local offset = event.SMPTEOffsetEvent(0, {0x60, 0, 0, 0, 0})
    offset:set_offset(1, 0, 0, 0)
    expect(offset:get_offset().frame_rate).to.be_equal_to(30)
    offset:set_offset(1, 0, 0, 0, 0, 25)
    expect(offset.frame_rate).to.be_equal_to(25)
  end)

  it('should reject invalid values', function()
    expect(pcall(event.SMPTEOffsetEvent, 0, {0x80, 0, 0, 0, 0}))
      .to.be_false()
    expect(pcall(event.SMPTEOffsetEvent, 0, {frame_rate = 60}))
      .to.be_false()
  end)
end)

describe('SMPTE division', function()
  it('should match the encoding in the specification', function()
    for division, timing in pairs{
      ['E8 04'] = {24, 4}, ['E7 28'] = {25, 40},
      ['E3 50'] = {29.97, 80}, ['E2 50'] = {30, 80},
      ['E7 FF'] = {25, 255},
    } do
      local file = MidiFile.from_bytes(
        file_bytes(END_OF_TRACK, {division = division}))
      local frame_rate, ticks_per_frame = file:get_smpte_timing()
      expect(frame_rate).to.be_equal_to(timing[1])
      expect(ticks_per_frame).to.be_equal_to(timing[2])
      expect(to_hex(file:__tobytes():sub(13, 14))).to.be_equal_to(division)
    end
  end)

  it('should reject ticks per frame that do not fit in a byte', function()
    expect(pcall(midi.SmpteDivision, 25, 0)).to.be_false()
    expect(pcall(midi.SmpteDivision, 25, 256)).to.be_false()
  end)
end)

describe('Chunks', function()
  it('should accept a longer header', function()
    local events = read_events(END_OF_TRACK,
      {header = '00 00 00 08', extra = '00 00'})
    expect(#events).to.be_equal_to(1)
  end)

  it('should reject a shorter header', function()
    expect(pcall(read_events, END_OF_TRACK, {header = '00 00 00 05'}))
      .to.be_false()
  end)

  it('should skip unknown chunks', function()
    local events = read_events(END_OF_TRACK,
      {extra = '58 46 49 48 00 00 00 02 01 02'})
    expect(#events).to.be_equal_to(1)
  end)

  it('should report missing tracks and truncated data', function()
    local data = file_bytes(END_OF_TRACK)
    expect(pcall(MidiFile.from_bytes, data:sub(1, 14))).to.be_false()
    expect(pcall(MidiFile.from_bytes, data:sub(1, -2))).to.be_false()
    -- The number needs more than 31 bits.
    local _, message = pcall(
      MidiFile.from_bytes, data:sub(1, 18) .. '\255\255\255\255' .. 'abc')
    expect(message:find('wanted 4294967295 bytes, got 3', 1, true) ~= nil)
      .to.be_true()
    -- A file is read in pieces.
    local reader = midi_io.string_reader(
      data:sub(1, 18) .. '\0\3\0\0' .. string.rep('a', 100000))
    _, message = pcall(MidiFile.read, {read = reader.read})
    expect(message:find('wanted 196608 bytes, got 100000', 1, true) ~= nil)
      .to.be_true()
  end)

  it('should read from any object that can be read from', function()
    local function read(size, ...)
      local pieces = {...}
      local reader = {read = function() return table.remove(pieces, 1) end}
      return (midi_io.readBytes(reader, size))
    end
    expect(read(4, 'abcd')).to.be_equal_to('abcd')
    expect(read(4, 'a', 'bc', 'd')).to.be_equal_to('abcd')
    for _, pieces in ipairs{{}, {''}, {'a', 'bc'}, {'abc', '', 'd'},
        {'abcde'}} do
      local is_read, message = pcall(function()
        local bytes = read(4, pieces[1], pieces[2], pieces[3])
        return bytes
      end)
      expect(is_read).to.be_false()
      expect(message:find('test_conformance', 1, true) ~= nil).to.be_true()
    end
  end)

  it('should reject an event running past the end of its track', function()
    expect(pcall(read_events, '00 90 3C')).to.be_false()
  end)

  it('should be readable from a stream that cannot seek', function()
    local reader = midi_io.string_reader(file_bytes(END_OF_TRACK))
    local file = MidiFile.read({read = reader.read})
    expect(#file.tracks).to.be_equal_to(1)
  end)

  it('should end every track with one End of Track event', function()
    local function ending(...)
      local file = MidiFile{format = 0, tracks = {Track{...}}}
      return to_hex(file:__tobytes():sub(19))
    end
    expect(ending()).to.be_equal_to('00 00 00 04 ' .. END_OF_TRACK)
    expect(ending(event.EndOfTrackEvent(0)))
      .to.be_equal_to('00 00 00 04 ' .. END_OF_TRACK)
  end)
end)

describe('Meta events longer than they were defined', function()
  it('should be read without what was added', function()
    for hex, expected in pairs{
      ['05 FF 51 04 07 A1 21 01'] = event.SetTempoEvent(5, 500001),
      ['05 FF 54 07 61 02 03 04 05 06 07'] = event.SMPTEOffsetEvent(5, {
        hours = 1, minutes = 2, seconds = 3, frames = 4,
        fractional_frames = 5, frame_rate = 30}),
      ['05 FF 58 05 06 03 24 08 00'] = event.TimeSignatureEvent(5, {
        numerator = 6, denominator = 8, clocks_per_metronome_click = 36}),
      ['05 FF 59 03 FE 01 00'] =
        event.KeySignatureEvent(5, {sharps_flats = -2, is_minor = true}),
    } do
      local track = hex .. '07 90 3C 40' .. END_OF_TRACK
      for _, options in ipairs{{}, {lenient = true}} do
        local events = read_events(track, options)
        expect(#events).to.be_equal_to(3)
        expect(events[1] == expected).to.be_true()
        expect(events[2] == event.NoteBeginEvent(7, 0, 60, 64)).to.be_true()
      end
    end
  end)

  it('should be kept whole if their data is not read into fields', function()
    for _, hex in ipairs{
      '00 FF 00 03 01 02 03', '00 FF 20 02 01 02', '00 FF 21 02 01 02',
      '00 FF 60 03 01 02 03',
    } do
      local events = read_events(hex .. END_OF_TRACK)
      expect(written(events[1])).to.be_equal_to(hex)
    end
    expect(read_events('00 FF 2F 01 02')[1] == event.EndOfTrackEvent(0, {2}))
      .to.be_true()
  end)

  it('should still be rejected by constructors', function()
    expect(pcall(event.SetTempoEvent, 0, {1, 2, 3, 4})).to.be_false()
  end)
end)

describe('Reading single events', function()
  it('should not need to know what comes before', function()
    local reader = midi_io.string_reader(bytes('51 04 07 A1 20 01 05 45 C8'))
    expect(event.MetaEvent.read(reader, 9) == event.SetTempoEvent(9, 500000))
      .to.be_true()
    expect(event.SongSelectEvent.read(reader, 9)
      == event.SongSelectEvent(9, 5)).to.be_true()
    expect(event.MIDITimeCodeQuarterFrameEvent.read(reader, 9)
      == event.MIDITimeCodeQuarterFrameEvent(9, 4, 5)).to.be_true()
    local _, message = pcall(event.SongSelectEvent.read, reader, 9)
    expect(message:find('Song number must be 0-127, got 200', 1, true) ~= nil)
      .to.be_true()
  end)

  it('should tell what is wrong with a denominator', function()
    for power, denominator in pairs{['09'] = '512', ['20'] = '4294967296'} do
      local _, message = pcall(
        read_events, '00 FF 58 04 04 ' .. power .. ' 18 08' .. END_OF_TRACK)
      expect(message:find('Denominator must be 1-256, got ' .. denominator,
        1, true) ~= nil).to.be_true()
    end
  end)
end)

describe('Lenient reading', function()
  local lenient = {lenient = true}

  it('should clamp data bytes only when asked to', function()
    for hex, expected in pairs{
      ['00 B6 07 80'] = event.ControllerChangeEvent(0, 6, 7, 127),
      ['00 90 FF 40'] = event.NoteBeginEvent(0, 0, 127, 64),
      ['00 E0 FF 01'] = event.PitchWheelChangeEvent(0, 0, 255),
      ['00 F1 B5'] = event.MIDITimeCodeQuarterFrameEvent(0, 7, 15),
      ['00 F2 80 01'] = event.SongPositionPointerEvent(0, 255),
      ['00 F2 01 80'] = event.SongPositionPointerEvent(0, 127 * 128 + 1),
      ['00 F3 FF'] = event.SongSelectEvent(0, 127),
    } do
      expect(pcall(read_events, hex .. END_OF_TRACK)).to.be_false()
      local events = read_events(hex .. END_OF_TRACK, lenient)
      expect(#events).to.be_equal_to(2)
      expect(events[1] == expected).to.be_true()
    end
  end)

  it('should replace meta events with invalid data', function()
    for _, hex in ipairs{
      '05 FF 59 02 0A 00', '05 FF 51 03 00 00 00', '05 FF 58 01 04',
      '05 FF 54 05 1F 00 00 00 00',
    } do
      expect(pcall(read_events, hex .. END_OF_TRACK)).to.be_false()
      local events = read_events(hex .. END_OF_TRACK, lenient)
      expect(#events).to.be_equal_to(2)
      expect(events[1] == event.TextEvent(5, '')).to.be_true()
    end
  end)

  it('should read valid data as usual', function()
    local events = read_events('00 FF 51 03 07 A1 20' .. END_OF_TRACK, lenient)
    expect(events[1] == event.SetTempoEvent(0, 500000)).to.be_true()
  end)
end)

describe('RIFF files', function()
  it('should be read, skipping other chunks', function()
    local data = file_bytes(END_OF_TRACK)
    local file = MidiFile.from_bytes(
      bytes('52 49 46 46 00 00 00 00 52 4D 49 44')
      .. bytes('44 49 53 50 03 00 00 00 01 02 03 00')
      .. bytes('64 61 74 61') .. string.char(#data, 0, 0, 0) .. data)
    expect(file:__tobytes()).to.be_equal_to(data)
  end)

  it('should be rejected without MIDI data', function()
    expect(pcall(MidiFile.from_bytes, 'RIFF\4\0\0\0WAVE')).to.be_false()
    expect(pcall(MidiFile.from_bytes, 'RIFF\4\0\0\0RMID')).to.be_false()
  end)

  it('should be written with an even length', function()
    -- The header takes 14 bytes, that of the track 8, the text event 4 and
    -- its text (5 from 128 bytes and 6 from 16384 bytes on), and the end 4.
    for text, sizes in pairs{
      ['ab'] = '2C 00 00 00 52 4D 49 44 64 61 74 61 20 00 00 00',
      ['abc'] = '2E 00 00 00 52 4D 49 44 64 61 74 61 21 00 00 00',
      [string.rep('x', 300)] =
        '58 01 00 00 52 4D 49 44 64 61 74 61 4B 01 00 00',
      [string.rep('x', 70000)] =
        '9C 11 01 00 52 4D 49 44 64 61 74 61 90 11 01 00',
    } do
      local file =
        MidiFile{format = 0, tracks = {Track{event.TextEvent(0, text)}}}
      local data = file:__tobytes()
      local riff = file:__tobytes{riff = true}
      expect(to_hex(riff:sub(1, 20))).to.be_equal_to('52 49 46 46 ' .. sizes)
      expect(riff:sub(21)).to.be_equal_to(data .. ('\0'):rep(#data % 2))
      expect(file:__tobytes{} == data).to.be_true()

      expect(MidiFile.from_bytes(riff):__tobytes()).to.be_equal_to(data)
      local copy, warnings = MidiFile.from_bytes(riff, {lenient = true})
      expect(copy:__tobytes()).to.be_equal_to(data)
      expect(#warnings).to.be_equal_to(0)
    end
  end)

  it('should be written to a path', function()
    local path = os.tmpname()
    local file = MidiFile{tracks = {Track{event.TextEvent(0, '\r\n\0')}}}
    file:write(path, {riff = true})
    local handle = io.open(path, 'rb')
    local contents = handle:read('*a')
    handle:close()
    local copy = MidiFile.read(path)
    os.remove(path)
    expect(contents:sub(1, 4)).to.be_equal_to('RIFF')
    expect(contents).to.be_equal_to(file:__tobytes{riff = true})
    expect(copy:__tobytes()).to.be_equal_to(file:__tobytes())
  end)

  it('should be written and read one after another', function()
    local files = llx.List{}
    for i, text in ipairs{'odd', 'even', 'last'} do
      files[i] = MidiFile{format = 0, tracks = {
        Track{event.TextEvent(0, text)}}}
    end
    local handle = io.tmpfile()
    for _, file in ipairs(files) do file:write(handle, {riff = true}) end
    handle:seek('set')
    expect(handle:read(4)).to.be_equal_to('RIFF')
    handle:seek('set')
    for _, file in ipairs(files) do
      expect(MidiFile.read(handle):__tobytes())
        .to.be_equal_to(file:__tobytes())
    end
    handle:close()
  end)

  it('should be read if the data is not padded', function()
    local file = MidiFile{format = 0, tracks = {
      Track{event.TextEvent(0, 'odd')}}}
    local bytes = file:__tobytes{riff = true}:sub(1, -2)
    for _, options in ipairs{{}, {lenient = true}} do
      expect(MidiFile.from_bytes(bytes, options):__tobytes())
        .to.be_equal_to(file:__tobytes())
    end
  end)

  it('should only be written if asked to', function()
    -- `map` passes the index of each file too.
    local file = MidiFile()
    expect(llx.List{file}:map(MidiFile.__tobytes)[1])
      .to.be_equal_to(file:__tobytes())
    expect(file:__tobytes{riff = false}).to.be_equal_to(file:__tobytes())
  end)
end)

describe('Writing to a path', function()
  it('should leave the file alone when serializing fails', function()
    local path = os.tmpname()
    local handle = io.open(path, 'wb')
    handle:write('precious')
    handle:close()
    local ok = pcall(function() MidiFile{format = 0}:write(path) end)
    handle = io.open(path, 'rb')
    local contents = handle:read('*a')
    handle:close()
    os.remove(path)
    expect(ok).to.be_false()
    expect(contents).to.be_equal_to('precious')
  end)

  it('should write what __tobytes returns', function()
    local path = os.tmpname()
    local file = MidiFile{tracks = {Track{event.TextEvent(0, '\r\n\0')}}}
    file:write(path)
    local copy = MidiFile.read(path)
    os.remove(path)
    expect(copy:__tobytes()).to.be_equal_to(file:__tobytes())
  end)
end)

describe('Enum members', function()
  it('should be accepted as program and note numbers', function()
    local program =
      event.ProgramChangeEvent(0, 0, midi.instrument.violin)
    expect(program.new_program_number).to.be_equal_to(40)
    expect(written(program)).to.be_equal_to('00 C0 28')
    local snare = midi.percussion.acoustic_snare
    expect(written(event.NoteBeginEvent(0, 9, snare, 100)))
      .to.be_equal_to('00 99 26 64')
    expect(event.NoteEndEvent(0, 9, snare, 0).note_number)
      .to.be_equal_to(38)
  end)
end)

describe('Meta events', function()
  it('should take values as well as raw bytes', function()
    check('00 FF 51 03 07 A1 20', event.SetTempoEvent(0, 500000))
    check('00 FF 58 04 06 03 24 08', event.TimeSignatureEvent(0, {
      numerator = 6, denominator = 8, clocks_per_metronome_click = 36,
    }))
    check('00 FF 59 02 FD 01',
      event.KeySignatureEvent(0, {sharps_flats = -3, is_minor = true}))
    check('00 FF 00 02 01 02', event.SetSequenceNumberEvent(0, 258))
    check('00 FF 20 01 09', event.PrefixAssignmentEvent(0, 9))
    check('00 FF 21 01 02', event.PortChannelPrefixEvent(0, 2))
  end)

  it('should give the values back', function()
    expect(event.SetSequenceNumberEvent(0, 258):get_sequence_number())
      .to.be_equal_to(258)
    expect(event.SetSequenceNumberEvent(0):get_sequence_number())
      .to.be_nil()
    expect(event.PrefixAssignmentEvent(0, 9):get_channel())
      .to.be_equal_to(9)
    expect(event.PortChannelPrefixEvent(0, 2):get_port()).to.be_equal_to(2)
  end)

  it('should hold text', function()
    check('00 FF 05 02 48 69', event.LyricEvent(0, 'Hi'))
    local name = event.SequenceNameEvent(0, {72, 105})
    expect(name:get_text()).to.be_equal_to('Hi')
    name:set_text('Bye')
    expect(name:clone():get_text()).to.be_equal_to('Bye')
  end)

  it('should accept 8-bit time signature values', function()
    check('00 FF 58 04 06 02 90 08', event.TimeSignatureEvent(0, {
      numerator = 6, clocks_per_metronome_click = 0x90,
    }))
  end)

  it('should keep the type of unknown events when cloned', function()
    local unknown = read_events('00 FF 4B 01 07' .. END_OF_TRACK)[1]
    expect(unknown:clone() == unknown).to.be_true()
    expect(written(unknown:clone())).to.be_equal_to('00 FF 4B 01 07')
    expect(written(event.MetaEvent(0, {7}, 0x4B)))
      .to.be_equal_to('00 FF 4B 01 07')
  end)

  it('should round BPM to the nearest tempo', function()
    local tempo = event.SetTempoEvent(0)
    for microseconds = 200, 1000000, 997 do
      tempo:set_tempo(microseconds)
      tempo:set_bpm(tempo:get_bpm())
      expect(tempo.tempo).to.be_equal_to(microseconds)
    end
  end)
end)

describe('Invalid values', function()
  it('should be caught when written', function()
    local note = event.NoteBeginEvent(0, 0, 60, 1)
    note.channel = 0x25
    expect(pcall(written, note)).to.be_false()
    note = event.NoteBeginEvent(0, 0, 60, 1)
    note.velocity = 200
    expect(pcall(written, note)).to.be_false()
  end)

  it('should be reported rather than raised by validators', function()
    for _, value in ipairs{math.huge, -math.huge, 1e300, 0 / 0} do
      local called, valid, message = pcall(midi.validate_note, value)
      expect(called).to.be_true()
      expect(valid).to.be_false()
      expect(type(message)).to.be_equal_to('string')
      called, valid = pcall(midi.validate_denominator, value)
      expect(called).to.be_true()
      expect(valid).to.be_false()
    end
  end)

  it('should be rejected by variable-length quantities', function()
    local sink = midi_io.counting_writer()
    expect(pcall(midi_io.writeVLQ, sink, 0x10000000)).to.be_false()
    expect(pcall(midi_io.writeVLQ, sink, -1)).to.be_false()
    local reader = midi_io.string_reader(bytes('FF FF FF FF 7F'))
    expect(pcall(midi_io.readVLQ, reader)).to.be_false()
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
