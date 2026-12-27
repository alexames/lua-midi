-- test_message.lua
-- Unit tests for live MIDI messages and common system exclusive messages

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local on = event.NoteBeginEvent
local SysEx = event.SystemExclusiveEvent

_ENV = unit.create_test_env(_ENV)

local function bytes(hex)
  return (hex:gsub('%s', ''):gsub('%x%x', function(pair)
    return string.char(tonumber(pair, 16))
  end))
end

local function hex(data)
  return (data:gsub('.', function(c)
    return string.format('%02X ', c:byte())
  end):gsub(' $', ''))
end

local function expect_events(events, ...)
  expect(#events).to.be_equal_to(select('#', ...))
  for i, expected in ipairs{...} do
    expect(tostring(events[i])).to.be_equal_to(tostring(expected))
    expect(events[i] == expected).to.be_true()
  end
end

local MESSAGES = {
  ['80 3C 05'] = event.NoteEndEvent(0, 0, 60, 5),
  ['9F 3C 64'] = on(0, 15, 60, 100),
  ['A1 3C 05'] = event.PolyphonicKeyPressureEvent(0, 1, 60, 5),
  ['B0 07 7F'] = event.ControllerChangeEvent(0, 0, 7, 127),
  ['C2 28'] = event.ProgramChangeEvent(0, 2, 40),
  ['D2 28'] = event.ChannelPressureChangeEvent(0, 2, 40),
  ['E0 01 40'] = event.PitchWheelChangeEvent(0, 0, 8193),
  ['F0 7E 7F 09 01 F7'] = SysEx(0, {0x7E, 0x7F, 9, 1}),
  ['F0 F7'] = SysEx(0, {}),
  ['F1 35'] = event.MIDITimeCodeQuarterFrameEvent(0, 3, 5),
  ['F2 01 02'] = event.SongPositionPointerEvent(0, 257),
  ['F3 04'] = event.SongSelectEvent(0, 4),
  ['F6'] = event.TuneRequestEvent(0),
  ['F8'] = event.TimingClockEvent(0),
  ['FA'] = event.StartEvent(0),
  ['FB'] = event.ContinueEvent(0),
  ['FC'] = event.StopEvent(0),
  ['FE'] = event.ActiveSensingEvent(0),
  ['FF'] = event.SystemResetEvent(0),
}

describe('Messages', function()
  it('should be converted both ways', function()
    for expected, message in pairs(MESSAGES) do
      expect(hex(midi.encode_message(message))).to.be_equal_to(expected)
      expect_events(midi.decode_messages(bytes(expected)), message)
    end
  end)

  it('should not hold the delta time', function()
    local note, clock = on(1000, 0, 60, 1), event.TimingClockEvent(1000)
    expect(hex(midi.encode_message(note))).to.be_equal_to('90 3C 01')
    expect(hex(midi.encode_message(clock))).to.be_equal_to('F8')
    expect(note.time_delta).to.be_equal_to(1000)
  end)

  it('should hold the bytes of escapes and unterminated messages', function()
    expect(hex(midi.encode_message(event.EscapeEvent(0, {1, 0xF7}))))
      .to.be_equal_to('01 F7')
    expect(hex(midi.encode_message(SysEx(0, {1}, false))))
      .to.be_equal_to('F0 01')
  end)

  it('should reject what cannot be sent', function()
    expect(pcall(midi.encode_message, event.TextEvent(0, 'a'))).to.be_false()
    expect(pcall(midi.encode_message, event.SetTempoEvent(0))).to.be_false()
    local sysex = SysEx(0)
    sysex.data = {128}  -- as can be read from a file
    expect(pcall(midi.encode_message, sysex)).to.be_false()
    expect(pcall(midi.encode_message, nil)).to.be_false()
  end)
end)

describe('Parsing messages', function()
  it('should follow running status', function()
    expect_events(midi.decode_messages(bytes'90 3C 01 3E 02 C0 05 06'),
      on(0, 0, 60, 1), on(0, 0, 62, 2),
      event.ProgramChangeEvent(0, 0, 5), event.ProgramChangeEvent(0, 0, 6))
  end)

  it('should accept real-time messages anywhere', function()
    expect_events(midi.decode_messages(bytes'90 F8 3C FE 01 F0 01 FA 02 F7'),
      event.TimingClockEvent(0), event.ActiveSensingEvent(0),
      on(0, 0, 60, 1), event.StartEvent(0), SysEx(0, {1, 2}))
  end)

  it('should end running status at system common messages', function()
    expect_events(midi.decode_messages(bytes'90 3C 01 F6 3C 01 F3 04 05'),
      on(0, 0, 60, 1), event.TuneRequestEvent(0), event.SongSelectEvent(0, 4))
    expect_events(midi.decode_messages(bytes'90 3C 01 F0 01 F7 3C 01'),
      on(0, 0, 60, 1), SysEx(0, {1}))
  end)

  it('should handle interrupted messages', function()
    expect_events(midi.decode_messages(bytes'90 3C 80 3C 01'),
      event.NoteEndEvent(0, 0, 60, 1))
    expect_events(midi.decode_messages(bytes'F0 01 90 3C 01'),
      SysEx(0, {1}, false), on(0, 0, 60, 1))
    expect_events(midi.decode_messages(bytes'F0 01 F6'),
      SysEx(0, {1}, false), event.TuneRequestEvent(0))
    expect_events(midi.decode_messages(bytes'F0 01 F0 02 F7'),
      SysEx(0, {1}, false), SysEx(0, {2}))
    expect_events(midi.decode_messages(bytes'F0 01 F4 02 F7'),
      SysEx(0, {1}, false))
  end)

  it('should start over at a system reset', function()
    expect_events(midi.decode_messages(bytes'90 3C 01 FF 3E 02'),
      on(0, 0, 60, 1), event.SystemResetEvent(0))
    expect_events(midi.decode_messages(bytes'F0 01 FF 02 F7'),
      SysEx(0, {1}, false), event.SystemResetEvent(0))
  end)

  it('should ignore what is undefined', function()
    expect_events(midi.decode_messages(bytes'01 02 F4 01 F5 F9 FD F7 F8'),
      event.TimingClockEvent(0))
  end)

  it('should accept bytes in pieces', function()
    local parser = midi.MessageParser()
    local events = {}
    for byte in bytes'90 3C 01 3E 02 F0 01 02 F7 F2 01 02':gmatch('.') do
      for _, e in ipairs(parser:feed(byte)) do table.insert(events, e) end
    end
    expect_events(events, on(0, 0, 60, 1), on(0, 0, 62, 2),
      SysEx(0, {1, 2}), event.SongPositionPointerEvent(0, 257))
    expect_events(parser:feed(''))
    parser:feed(bytes'90 3C')
    parser:reset()
    expect_events(parser:feed(bytes'01 02'))
  end)
end)

describe('Common system exclusive messages', function()
  it('should have the right bytes', function()
    for expected, message in pairs{
      ['F0 7E 7F 09 01 F7'] = midi.sysex.gm_reset(),
      ['F0 7E 7F 09 02 F7'] = midi.sysex.gm_off(),
      ['F0 7E 7F 09 03 F7'] = midi.sysex.gm2_reset(),
      ['F0 41 10 42 12 40 00 7F 00 41 F7'] = midi.sysex.gs_reset(),
      ['F0 43 10 4C 00 00 7E 00 F7'] = midi.sysex.xg_reset(),
      ['F0 7F 7F 04 01 01 40 F7'] = midi.sysex.master_volume(nil, 8193),
    } do
      expect(hex(midi.encode_message(message))).to.be_equal_to(expected)
    end
    expect(midi.sysex.gm_reset(5).time_delta).to.be_equal_to(5)
    expect(pcall(midi.sysex.master_volume, 0, 16384)).to.be_false()
  end)

  it('should be known as resets if they are', function()
    local sysex = midi.sysex
    local function message(data, is_terminated)
      return midi.event.SystemExclusiveEvent(5, data, is_terminated)
    end
    for _, data in ipairs{
      sysex.gm_reset().data, sysex.gm_off().data, sysex.gm2_reset().data,
      sysex.gs_reset().data, sysex.xg_reset().data,
      {0x41, 0x10, 0x42, 0x12, 0x00, 0x00, 0x7F, 0x00, 0x01},
      {0x41, 0x10, 0x42, 0x12, 0x00, 0x00, 0x7F, 0x01, 0x00},
      {0x43, 0x10, 0x4C, 0x00, 0x00, 0x7F, 0x00},
    } do
      expect(sysex.is_reset(message(data))).to.be_true()
      expect(sysex.is_reset(message(data, false))).to.be_false()
      for i = 1, #data do
        local other = message(data)
        other.data[i] = 0x55
        -- The second byte is the number of the device.
        expect(sysex.is_reset(other)).to.be_equal_to(i == 2)
      end
      local longer = message(data)
      table.insert(longer.data, 0)
      expect(sysex.is_reset(longer)).to.be_false()
      local shorter = message(data)
      table.remove(shorter.data)
      expect(sysex.is_reset(shorter)).to.be_false()
    end
    expect(sysex.is_reset(sysex.master_volume(0, 0))).to.be_false()
    expect(sysex.is_reset(message{})).to.be_false()
    expect(sysex.is_reset(midi.event.SystemResetEvent(0))).to.be_true()
    expect(sysex.is_reset(midi.event.ActiveSensingEvent(0))).to.be_false()
    expect(sysex.is_reset(midi.event.EscapeEvent(0, sysex.gm_reset().data)))
      .to.be_false()
    expect(sysex.is_reset(midi.event.NoteEndEvent(0, 0, 60, 0)))
      .to.be_false()
  end)
end)

describe('MPE configuration', function()
  it('should have the right bytes', function()
    local parts = {}
    for i, e in ipairs(midi.rpn_events(
        0, 0, midi.registered_parameter.mpe_configuration, 15 * 128)) do
      parts[i] = hex(midi.encode_message(e))
    end
    expect(table.concat(parts, ', ')).to.be_equal_to('B0 65 00, B0 64 06, '
      .. 'B0 06 0F, B0 26 00, B0 65 7F, B0 64 7F')
  end)
end)

describe('Tempo', function()
  it('should be accepted in beats per minute', function()
    local tempo = event.SetTempoEvent(3, {bpm = 133})
    expect(tempo.time_delta).to.be_equal_to(3)
    expect(tempo.tempo).to.be_equal_to(451128)
    expect(pcall(event.SetTempoEvent, 0, {bpm = 0})).to.be_false()
    expect(event.SetTempoEvent(0, {7, 0xA1, 0x20}).tempo)
      .to.be_equal_to(500000)
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
