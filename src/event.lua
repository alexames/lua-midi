--- MIDI Event Module.
-- This module defines various MIDI event classes, including both regular MIDI
-- events (e.g. NoteOn, NoteOff, ControlChange) and meta events (e.g. Tempo,
-- Lyrics, EndOfTrack). Events support reading from and writing to binary MIDI
-- files, and are structured with a class hierarchy to handle polymorphic
-- behavior for each event type.
--
-- Event hierarchy:
--
-- * TimedEvent - Base class with delta time
--   * Event - Channel voice messages (note on/off, control change, etc.)
--     * NoteBeginEvent - Note on (0x90)
--     * NoteEndEvent - Note off (0x80)
--     * PolyphonicKeyPressureEvent - Polyphonic aftertouch (0xA0)
--     * ControllerChangeEvent - Control change (0xB0)
--     * ProgramChangeEvent - Program change (0xC0)
--     * ChannelPressureChangeEvent - Channel aftertouch (0xD0)
--     * PitchWheelChangeEvent - Pitch bend (0xE0)
--   * MetaEvent - Meta events (0xFF)
--     * TextMetaEvent - TextEvent, LyricEvent, MarkerEvent, etc.
--     * SetTempoEvent, TimeSignatureEvent, KeySignatureEvent, etc.
--   * SystemExclusiveEvent - SysEx messages (0xF0)
--   * EscapeEvent - SysEx continuations and arbitrary bytes (0xF7)
--   * System common messages (0xF1-0xF6)
--   * System real-time messages (0xF8-0xFF)
--
-- @module lua-midi.event
-- @copyright 2024 Alexander Ames
-- @license MIT
-- @usage
-- local event = require 'lua-midi.event'
--
-- -- Create a note on event at time 0, channel 0, note 60 (C4), velocity 100
-- local note_on = event.NoteBeginEvent(0, 0, 60, 100)
--
-- -- Create a note off event 480 ticks later
-- local note_off = event.NoteEndEvent(480, 0, 60, 0)

local llx = require 'llx'
local compat = require 'llx.compat'
local arguments = require 'lua-midi.arguments'
local midi_io = require 'lua-midi.io'
local validation = require 'lua-midi.validation'

-- Names looked up in the module environment go through a function, which is
-- slow for those used on every event.
local assert, error, ipairs, math, pairs = assert, error, ipairs, math, pairs
local string, table, tostring = string, table, tostring
local pcall, type = pcall, type

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class

local band, bor = compat.band, compat.bor
local lshift, rshift = compat.lshift, compat.rshift

local readUInt8be, readVLQ = midi_io.readUInt8be, midi_io.readVLQ
local writeUInt8be, writeVLQ = midi_io.writeUInt8be, midi_io.writeVLQ
local assert_7bit = validation.assert_7bit
local assert_channel = validation.assert_channel
local assert_time_delta = validation.assert_time_delta

-- Channel voice event classes by command byte, filled in below
local event_types = {}

--- Compute integer log base 2 of a power-of-two value.
-- Avoids floating-point imprecision from math.log.
-- @param n number A positive power of 2
-- @return number The exponent p such that 2^p == n
-- @local
local function _ilog2(n)
  if n <= 0 or band(n, n - 1) ~= 0 then
    error(compat.format(
      '_ilog2 requires a positive power of 2, got %s', tostring(n)))
  end
  local p = 0
  while n > 1 do n = rshift(n, 1); p = p + 1 end
  return p
end

--- Copy event data into a fresh array of bytes.
-- @param data table|string|nil Array of bytes, or a string of them
-- @param assert_byte function Raises an error for values that are not
--   allowed, given one and its name (default `validation.assert_8bit`)
-- @param name string Name of a value (default "Data byte")
-- @return table Array of byte values, empty for nil
-- @local
local function _copy_bytes(data, assert_byte, name)
  local bytes = {}
  if data == nil then return bytes end
  if type(data) == 'string' then
    for i = 1, #data do bytes[i] = string.byte(data, i) end
    if not assert_byte then return bytes end
    data = bytes
  end
  assert(type(data) == 'table', 'Event data must be a table or a string')
  assert_byte = assert_byte or validation.assert_8bit
  for i = 1, #data do
    assert_byte(data[i], name or 'Data byte')
    bytes[i] = data[i]
  end
  return bytes
end

--- Report something a lenient read had to repair.
-- @local
local function _warn(context, message, ...)
  if context.warn then context.warn(compat.format(message, ...)) end
end

--- Read a data byte of a channel or system message.
-- In a lenient read a byte with its top bit set becomes 127; otherwise it
-- is returned as it is for validation to reject.
-- @local
local function _read_data_byte(file, context, event_byte)
  local byte = event_byte or readUInt8be(file)
  if byte > 0x7F and context and context.lenient then
    _warn(context, 'Data byte 0x%02X was read as 127', byte)
    return 0x7F
  end
  return byte
end

--- Set the fields all channel voice events have.
-- @local
local function _init_channel_event(self, time_delta, channel)
  assert_time_delta(time_delta)
  assert_channel(channel)
  self.time_delta = time_delta
  self.channel = channel
end

--- Compare two arrays of bytes.
-- @local
local function _bytes_equal(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

--- Quote text for display, escaping control characters.
-- @local
local function _quote(text)
  return '"' .. text:gsub('[%c"\\]', function(character)
    if character == '"' or character == '\\' then return '\\' .. character end
    return compat.format('\\%03d', string.byte(character))
  end) .. '"'
end

--- Reduce an enum member, such as an instrument, to its number.
-- Any other value is returned unchanged for validation to judge.
-- @local
local function _enum_value(value)
  if type(value) == 'table' then
    local to_integer = llx.getmetafield(value, '__tointeger')
    if to_integer then return to_integer(value) end
  end
  return value
end

--- Write a system message wrapped in an escape (0xF7) event.
-- System messages are not events in a MIDI file, so their bytes have to
-- be carried by an escape, which cancels running status.
-- @local
local function _write_escaped(file, time_delta, context, ...)
  local bytes = {...}
  midi_io.writeVLQ(file, time_delta)
  midi_io.writeUInt8be(file, 0xF7)
  midi_io.writeVLQ(file, #bytes)
  for _, byte in ipairs(bytes) do
    midi_io.writeUInt8be(file, byte)
  end
  if context then context.previous_command_byte = 0 end
end

--- TimedEvent: Base class for all MIDI events with a time delta.
-- @type TimedEvent
-- @field time_delta number Delta time in ticks since the previous event
TimedEvent = class 'TimedEvent' {
  --- Create a new TimedEvent.
  -- @function TimedEvent:__init
  -- @param time_delta number Delta time in ticks since the previous event
  __init = function(self, time_delta)
    validation.assert_time_delta(time_delta)
    self.time_delta = time_delta
  end,

  --- Read a variable-length time delta from file.
  -- @param file file Binary input file handle
  -- @return number Time delta value
  -- @local
  _read_event_time = function(file)
    return midi_io.readVLQ(file)
  end,

  --- Write a variable-length time delta to file.
  -- @param file file Binary output file handle
  -- @param time_delta number Time delta value to write
  -- @local
  _write_event_time = function(file, time_delta)
    midi_io.writeVLQ(file, time_delta)
  end,

  --- Read an event from file (placeholder for derived classes).
  -- @param file file Binary input file handle
  -- @local
  read = function(file)
  end,

  --- Write the event to file (default: only writes time delta).
  -- @function TimedEvent:write
  -- @param file file Binary output file handle
  write = function(self, file)
    TimedEvent._write_event_time(file, self.time_delta)
  end,

  --- Default equality: compare class, time_delta, and declared fields.
  -- Subclasses with a `fields` list get equality for free.
  -- @param other TimedEvent The event to compare with
  -- @return boolean True if equal
  __eq = function(self, other)
    if self.class ~= other.class then return false end
    if self.time_delta ~= other.time_delta then return false end
    if self.fields then
      for _, field in ipairs(self.fields) do
        if self[field] ~= other[field] then return false end
      end
    end
    return true
  end,

  --- Default clone: reconstruct from time_delta and declared fields.
  -- @return TimedEvent A new event equal to this one
  clone = function(self)
    local args = { self.time_delta }
    if self.fields then
      for _, field in ipairs(self.fields) do
        table.insert(args, self[field])
      end
    end
    return self.class(compat.unpack(args))
  end,
}

--- Event: Base class for channel voice messages.
-- Channel voice messages include note on/off, control
-- changes, program changes, etc.
-- Each event has a channel (0-15) and a command byte that
-- identifies the event type.
-- @type Event
-- @field time_delta number Delta time in ticks since the previous event
-- @field channel number MIDI channel (0-15)
-- @field command number Command byte (0x80-0xF0)
Event = class 'Event' {
  --- Create a new Event.
  -- @function Event:__init
  -- @param time_delta number Delta time in ticks since the previous event
  -- @param channel number MIDI channel (0-15)
  __init = function(self, time_delta, channel)
    TimedEvent.__init(self, time_delta)
    self.channel = channel
  end,

  --- Read an event from file using running status and registered event types.
  -- @param file file Binary input file handle
  -- @param context table Optional context with previous_command_byte for
  --   running status, lenient to tolerate invalid values, and warn, a
  --   function called with a message for each value a lenient read repairs
  -- @return Event The parsed event
  read = function(file, context)
    context = context or { previous_command_byte = 0 }
    local time_delta = readVLQ(file)
    local command_byte = readUInt8be(file)
    local event_byte = nil

    -- Handle 0xFF (Meta Event) - special case for MIDI files
    -- In MIDI files, 0xFF indicates a meta event, not system reset
    if command_byte == 0xFF then
      return MetaEvent.read(file, time_delta, context)
    end

    -- Handle System messages (0xF0-0xFE) - these don't use running status
    if command_byte >= 0xF0 then
      local SystemEventType = Event.system_types[command_byte]
      if SystemEventType then
        return SystemEventType.read(file, time_delta, context)
      elseif context.lenient then
        -- An undefined message has no known length; keep its status byte.
        _warn(context, 'Undefined status byte 0x%02X was kept as an escape',
          command_byte)
        return EscapeEvent(time_delta, { command_byte })
      else
        error(compat.format('Unknown system message: 0x%02X', command_byte))
      end
    end

    -- Handle running status: reuse previous command byte if MSB is not set
    if command_byte < 0x80 then
      event_byte = command_byte
      command_byte = context.previous_command_byte
    else
      context.previous_command_byte = command_byte
    end

    local channel = band(command_byte, 0x0F)
    local command = band(command_byte, 0xF0)
    local EventType = event_types[command]
    if not EventType then
      error(compat.format('Unknown event command: 0x%02X', command))
    end

    if EventType.schema then
      -- Read arguments from file according to schema
      -- (e.g. note_number, velocity)
      local args = {}
      for _ = 1, #EventType.schema do
        table.insert(args, _read_data_byte(file, context, event_byte))
        event_byte = nil
      end
      return EventType(time_delta, channel, compat.unpack(args))
    else
      -- Use custom read function if defined
      return EventType.read(file, time_delta, channel, context, event_byte)
    end
  end,

  --- Write an event to file, using running status optimization.
  -- @function Event:write
  -- @param file file Binary output file handle
  -- @param context table Optional context with previous_command_byte for
  --   running status; without it the command byte is always written
  write = function(self, file, context)
    context = context or { previous_command_byte = 0 }
    -- Fields may have been assigned since the constructor checked them.
    assert_channel(self.channel)
    writeVLQ(file, self.time_delta)
    local command_byte = bor(self.command, self.channel)

    if command_byte ~= context.previous_command_byte then
      writeUInt8be(file, command_byte)
      context.previous_command_byte = command_byte
    end

    if self.schema then
      for _, field in ipairs(self.schema) do
        local byte = _enum_value(self[field])
        if not byte then
          error(compat.format('No field %s on Event', field))
        end
        assert_7bit(byte, field)
        writeUInt8be(file, byte)
      end
    end
  end,

  --- Equality comparison for channel voice events.
  -- Two events are equal if they have the same class,
  -- time delta, channel, and field values.
  -- Uses `schema` (byte-per-field events) or `fields`
  -- (custom-encoded events) to
  -- determine which fields to compare.
  -- @param other Event The event to compare with
  -- @return boolean True if equal
  __eq = function(self, other)
    if self.class ~= other.class then return false end
    if self.time_delta ~= other.time_delta then return false end
    if self.channel ~= other.channel then return false end
    local fields = self.schema or self.fields
    if fields then
      for _, field in ipairs(fields) do
        if _enum_value(self[field]) ~= _enum_value(other[field]) then
          return false
        end
      end
    end
    return true
  end,

  --- Create an independent copy of this event.
  -- The copy is equal to the original but shares no mutable state.
  -- @return Event A new event equal to this one
  clone = function(self)
    local args = { self.time_delta, self.channel }
    local fields = self.schema or self.fields
    if fields then
      for _, field in ipairs(fields) do
        table.insert(args, self[field])
      end
    end
    return self.class(compat.unpack(args))
  end,

  --- String representation of the event for debugging/logging.
  -- @return string Human-readable event representation
  __tostring = function(self)
    local argument_strings = { self.time_delta, self.channel }
    local fields = self.schema or self.fields
    if fields then
      for _, field in ipairs(fields) do
        local value = assert(
          self[field],
          compat.format('No field %s on Event', field))
        table.insert(argument_strings, _enum_value(value))
      end
    end
    return compat.format(
      '%s(%s)',
      self.class.__name,
      table.concat(argument_strings, ', '))
  end,
}

--- Note Off event (0x80).
-- Signals the end of a note.
-- @type NoteEndEvent
-- @field time_delta number Delta time in ticks
-- @field channel number MIDI channel (0-15)
-- @field note_number number MIDI note number (0-127, 60 = middle C)
-- @field velocity number Release velocity (0-127)
NoteEndEvent = class 'NoteEndEvent' : extends(Event) {
  --- Create a new NoteEndEvent.
  -- @function NoteEndEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param channel number MIDI channel (0-15)
  -- @param note_number number MIDI note number (0-127)
  -- @param velocity number Release velocity (0-127)
  __init = function(self, time_delta, channel, note_number, velocity)
    note_number = _enum_value(note_number)
    _init_channel_event(self, time_delta, channel)
    validation.assert_note(note_number)
    validation.assert_velocity(velocity)
    self.note_number = note_number
    self.velocity = velocity
  end,
  schema = { 'note_number', 'velocity' },
  command = 0x80,
}

--- Note On event (0x90).
-- Signals the start of a note. A velocity of 0 is often used as note off.
-- @type NoteBeginEvent
-- @field time_delta number Delta time in ticks
-- @field channel number MIDI channel (0-15)
-- @field note_number number MIDI note number (0-127, 60 = middle C)
-- @field velocity number Attack velocity (0-127, 0 = note off)
NoteBeginEvent = class 'NoteBeginEvent' : extends(Event) {
  --- Create a new NoteBeginEvent.
  -- @function NoteBeginEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param channel number MIDI channel (0-15)
  -- @param note_number number MIDI note number (0-127)
  -- @param velocity number Attack velocity (0-127)
  __init = function(self, time_delta, channel, note_number, velocity)
    note_number = _enum_value(note_number)
    _init_channel_event(self, time_delta, channel)
    validation.assert_note(note_number)
    validation.assert_velocity(velocity)
    self.note_number = note_number
    self.velocity = velocity
  end,
  schema = { 'note_number', 'velocity' },
  command = 0x90,
}

--- Polyphonic Key Pressure (Aftertouch) event (0xA0).
-- Pressure applied to an individual note after it's been struck.
-- @type PolyphonicKeyPressureEvent
-- @field time_delta number Delta time in ticks
-- @field channel number MIDI channel (0-15)
-- @field note_number number MIDI note number (0-127)
-- @field pressure number Pressure value (0-127)
PolyphonicKeyPressureEvent =
  class 'PolyphonicKeyPressureEvent' : extends(Event) {
  --- Create a new PolyphonicKeyPressureEvent.
  -- @function PolyphonicKeyPressureEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param channel number MIDI channel (0-15)
  -- @param note_number number MIDI note number (0-127)
  -- @param pressure number Pressure value (0-127)
  __init = function(self, time_delta, channel, note_number, pressure)
    note_number = _enum_value(note_number)
    _init_channel_event(self, time_delta, channel)
    validation.assert_note(note_number)
    validation.assert_7bit(pressure, 'Pressure')
    self.note_number = note_number
    self.pressure = pressure
  end,
  schema = { 'note_number', 'pressure' },
  command = 0xA0,
}

--- Control Change event (0xB0).
-- Changes a controller value (e.g., modulation wheel, sustain pedal).
-- @type ControllerChangeEvent
-- @field time_delta number Delta time in ticks
-- @field channel number MIDI channel (0-15)
-- @field controller_number number Controller number (0-127)
-- @field value number Controller value (0-127)
ControllerChangeEvent = class 'ControllerChangeEvent' : extends(Event) {
  --- Create a new ControllerChangeEvent.
  -- @function ControllerChangeEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param channel number MIDI channel (0-15)
  -- @param controller_number number|table Controller number (0-127), or a
  --   member of the controller enum
  -- @param value number Controller value (0-127)
  __init = function(self, time_delta, channel, controller_number, value)
    controller_number = _enum_value(controller_number)
    _init_channel_event(self, time_delta, channel)
    validation.assert_controller(controller_number)
    validation.assert_7bit(value, 'Controller value')
    self.controller_number = controller_number
    self.value = value
  end,
  schema = { 'controller_number', 'value' },
  command = 0xB0,
}

--- Program Change event (0xC0).
-- Changes the instrument/patch on a channel.
-- @type ProgramChangeEvent
-- @field time_delta number Delta time in ticks
-- @field channel number MIDI channel (0-15)
-- @field new_program_number number Program/patch number (0-127)
ProgramChangeEvent = class 'ProgramChangeEvent' : extends(Event) {
  --- Create a new ProgramChangeEvent.
  -- @function ProgramChangeEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param channel number MIDI channel (0-15)
  -- @param new_program_number number|table Program/patch number (0-127),
  --   or a member of the instrument enum
  __init = function(self, time_delta, channel, new_program_number)
    new_program_number = _enum_value(new_program_number)
    _init_channel_event(self, time_delta, channel)
    validation.assert_program(new_program_number)
    self.new_program_number = new_program_number
  end,
  schema = { 'new_program_number' },
  command = 0xC0,
}

--- Channel Pressure (Aftertouch) event (0xD0).
-- Pressure applied to all notes on a channel.
-- @type ChannelPressureChangeEvent
-- @field time_delta number Delta time in ticks
-- @field channel number MIDI channel (0-15)
-- @field pressure number Pressure value (0-127)
ChannelPressureChangeEvent =
  class 'ChannelPressureChangeEvent' : extends(Event) {
  --- Create a new ChannelPressureChangeEvent.
  -- @function ChannelPressureChangeEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param channel number MIDI channel (0-15)
  -- @param pressure number Pressure value (0-127)
  __init = function(self, time_delta, channel, pressure)
    _init_channel_event(self, time_delta, channel)
    validation.assert_7bit(pressure, 'Pressure')
    self.pressure = pressure
  end,
  schema = { 'pressure' },
  command = 0xD0,
}

--- Pitch Bend event (0xE0).
-- Changes the pitch of all notes on a channel.
-- The value is a 14-bit unsigned integer (0-16383) where
-- 8192 is center (no bend).
-- @type PitchWheelChangeEvent
-- @field time_delta number Delta time in ticks
-- @field channel number MIDI channel (0-15)
-- @field value number Pitch bend value (0-16383, center = 8192)
PitchWheelChangeEvent = class 'PitchWheelChangeEvent' : extends(Event) {
  --- Create a new PitchWheelChangeEvent.
  -- @function PitchWheelChangeEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param channel number MIDI channel (0-15)
  -- @param value number Pitch bend value (0-16383, center = 8192)
  __init = function(self, time_delta, channel, value)
    _init_channel_event(self, time_delta, channel)
    validation.assert_pitch_bend(value)
    self.value = value
  end,

  read = function(file, time_delta, channel, context, event_byte)
    local lsb = _read_data_byte(file, context, event_byte)
    local msb = _read_data_byte(file, context)
    validation.assert_7bit(lsb, 'Pitch bend low byte')
    validation.assert_7bit(msb, 'Pitch bend high byte')
    return PitchWheelChangeEvent(time_delta, channel, bor(lshift(msb, 7), lsb))
  end,

  write = function(self, file, context)
    -- The value may have been assigned since the constructor checked it.
    validation.assert_pitch_bend(self.value)
    self.Event.write(self, file, context)
    midi_io.writeUInt14le(file, self.value)
  end,

  schema = false,  -- the value takes two bytes, so it is not in a schema
  fields = { 'value' },
  command = 0xE0,
}

--- System Exclusive (SysEx) event (0xF0).
-- Manufacturer-specific data messages. A long message may be split over
-- several events: a SystemExclusiveEvent that is not terminated, followed
-- by EscapeEvents holding the rest, the last of them ending in 0xF7.
-- @type SystemExclusiveEvent
-- @field time_delta number Delta time in ticks
-- @field data table Array of data bytes
-- @field is_terminated boolean Whether the event ends the message (0xF7)
SystemExclusiveEvent = class 'SystemExclusiveEvent' : extends(TimedEvent) {
  --- Create a new SystemExclusiveEvent.
  -- @function SystemExclusiveEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data table|string Data bytes from 0 to 127 (excluding 0xF0, the
  --   length and the final 0xF7). Events read from a file may hold others.
  -- @param is_terminated boolean False if the message continues in a
  --   later EscapeEvent (default true)
  -- @raise error if the data has a value above 127, which is no data byte
  __init = function(self, time_delta, data, is_terminated)
    TimedEvent.__init(self, time_delta)
    self.data = _copy_bytes(data, validation.assert_7bit,
      'System exclusive data byte (0xF0 and 0xF7 are not part of the data)')
    self.is_terminated = is_terminated ~= false
  end,

  --- Read a SysEx event from file.
  -- @param file file Binary input file handle
  -- @param time_delta number Delta time already read
  -- @return SystemExclusiveEvent The parsed event
  read = function(file, time_delta)
    local data = _copy_bytes(midi_io.readBytes(file, midi_io.readVLQ(file)))
    local is_terminated = data[#data] == 0xF7
    if is_terminated then data[#data] = nil end
    local event = SystemExclusiveEvent(time_delta, nil, is_terminated)
    event.data = data  -- even if invalid, so that writing does not change it
    return event
  end,

  --- Write a SysEx event to file.
  -- Per the MIDI spec, SysEx cancels running status.
  -- @function SystemExclusiveEvent:write
  -- @param file file Binary output file handle
  -- @param context table Write context for running status
  write = function(self, file, context)
    TimedEvent._write_event_time(file, self.time_delta)
    midi_io.writeUInt8be(file, 0xF0)
    midi_io.writeVLQ(file, #self.data + (self.is_terminated and 1 or 0))
    for _, byte in ipairs(self.data) do
      midi_io.writeUInt8be(file, byte)
    end
    if self.is_terminated then midi_io.writeUInt8be(file, 0xF7) end
    if context then context.previous_command_byte = 0 end
  end,

  __eq = function(self, other)
    return self.class == other.class
       and self.time_delta == other.time_delta
       and self.is_terminated == other.is_terminated
       and _bytes_equal(self.data, other.data)
  end,

  clone = function(self)
    local copy = SystemExclusiveEvent(self.time_delta, nil, self.is_terminated)
    copy.data = _copy_bytes(self.data)
    return copy
  end,

  __tostring = function(self)
    return compat.format(
      'SystemExclusiveEvent(%d, %d bytes)',
      self.time_delta, #self.data)
  end,
}

--- Escape event (0xF7).
-- Carries bytes to transmit exactly as given: the continuation of a split
-- SysEx message, or anything else a MIDI file cannot hold directly.
-- @type EscapeEvent
-- @field time_delta number Delta time in ticks
-- @field data table Array of data bytes, including any final 0xF7
EscapeEvent = class 'EscapeEvent' : extends(TimedEvent) {
  --- Create a new EscapeEvent.
  -- @function EscapeEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data table|string Bytes to transmit
  __init = function(self, time_delta, data)
    TimedEvent.__init(self, time_delta)
    self.data = _copy_bytes(data)
  end,

  --- Read an escape event from file.
  -- An escape holding exactly one system message is returned as the event
  -- for that message, such as a TimingClockEvent.
  -- @param file file Binary input file handle
  -- @param time_delta number Delta time already read
  -- @return TimedEvent The parsed event
  read = function(file, time_delta)
    local bytes = midi_io.readBytes(file, midi_io.readVLQ(file))
    local data = _copy_bytes(bytes)
    local message = Event.escaped_types[data[1]]
    if message and #data == message.length
        and (data[2] or 0) < 0x80 and (data[3] or 0) < 0x80 then
      return message.type.read(
        midi_io.string_reader(string.sub(bytes, 2)), time_delta)
    end
    return EscapeEvent(time_delta, data)
  end,

  --- Write the escape event to file, cancelling running status.
  -- @function EscapeEvent:write
  -- @param file file Binary output file handle
  -- @param context table Write context for running status
  write = function(self, file, context)
    TimedEvent._write_event_time(file, self.time_delta)
    midi_io.writeUInt8be(file, 0xF7)
    midi_io.writeVLQ(file, #self.data)
    for _, byte in ipairs(self.data) do
      midi_io.writeUInt8be(file, byte)
    end
    if context then context.previous_command_byte = 0 end
  end,

  __eq = function(self, other)
    return self.class == other.class
       and self.time_delta == other.time_delta
       and _bytes_equal(self.data, other.data)
  end,

  clone = function(self)
    return EscapeEvent(self.time_delta, self.data)
  end,

  __tostring = function(self)
    return compat.format(
      'EscapeEvent(%d, %d bytes)', self.time_delta, #self.data)
  end,
}

--- MIDI Time Code Quarter Frame event (0xF1).
-- Used for synchronization with SMPTE time code.
-- @type MIDITimeCodeQuarterFrameEvent
-- @field time_delta number Delta time in ticks
-- @field message_type number Message type (0-7)
-- @field values number Values (0-15)
MIDITimeCodeQuarterFrameEvent =
  class 'MIDITimeCodeQuarterFrameEvent'
    : extends(TimedEvent) {
  fields = { 'message_type', 'values' },

  __init = function(self, time_delta, message_type, values)
    TimedEvent.__init(self, time_delta)
    validation.assert_3bit(message_type, 'Message type')
    validation.assert_4bit(values, 'MTC values')
    self.message_type = message_type
    self.values = values
  end,

  read = function(file, time_delta, context)
    local data = _read_data_byte(file, context)
    assert_7bit(data, 'MTC data byte')
    local message_type = rshift(data, 4)
    local values = band(data, 0x0F)
    return MIDITimeCodeQuarterFrameEvent(time_delta, message_type, values)
  end,

  write = function(self, file, context)
    validation.assert_3bit(self.message_type, 'Message type')
    validation.assert_4bit(self.values, 'MTC values')
    local data = bor(lshift(self.message_type, 4), self.values)
    _write_escaped(file, self.time_delta, context, 0xF1, data)
  end,

  __tostring = function(self)
    return compat.format(
      'MIDITimeCodeQuarterFrameEvent'
        .. '(%d, type=%d, values=%d)',
      self.time_delta,
      self.message_type,
      self.values)
  end,
}

--- Song Position Pointer event (0xF2).
-- Indicates the position in the song to start playback.
-- @type SongPositionPointerEvent
-- @field time_delta number Delta time in ticks
-- @field position number Position in MIDI beats (14-bit value)
SongPositionPointerEvent =
  class 'SongPositionPointerEvent' : extends(TimedEvent) {
  fields = { 'position' },

  __init = function(self, time_delta, position)
    TimedEvent.__init(self, time_delta)
    validation.assert_14bit(position, 'Song position')
    self.position = position
  end,

  read = function(file, time_delta, context)
    local lsb = _read_data_byte(file, context)
    local msb = _read_data_byte(file, context)
    assert_7bit(lsb, 'Song position low byte')
    assert_7bit(msb, 'Song position high byte')
    return SongPositionPointerEvent(time_delta, bor(lshift(msb, 7), lsb))
  end,

  write = function(self, file, context)
    validation.assert_14bit(self.position, 'Song position')
    _write_escaped(file, self.time_delta, context, 0xF2,
      band(self.position, 0x7F), rshift(self.position, 7))
  end,

  __tostring = function(self)
    return compat.format(
      'SongPositionPointerEvent(%d, position=%d)',
      self.time_delta, self.position)
  end,
}

--- Song Select event (0xF3).
-- Selects a song/sequence to play.
-- @type SongSelectEvent
-- @field time_delta number Delta time in ticks
-- @field song_number number Song number (0-127)
SongSelectEvent = class 'SongSelectEvent' : extends(TimedEvent) {
  fields = { 'song_number' },

  __init = function(self, time_delta, song_number)
    TimedEvent.__init(self, time_delta)
    validation.assert_7bit(song_number, 'Song number')
    self.song_number = song_number
  end,

  read = function(file, time_delta, context)
    return SongSelectEvent(time_delta, _read_data_byte(file, context))
  end,

  write = function(self, file, context)
    validation.assert_7bit(self.song_number, 'Song number')
    _write_escaped(file, self.time_delta, context, 0xF3, self.song_number)
  end,

  __tostring = function(self)
    return compat.format(
      'SongSelectEvent(%d, song=%d)',
      self.time_delta, self.song_number)
  end,
}

--- Create a simple system event class with no data payload.
-- These events consist only of a status byte and a time delta.
-- @param name string Class name
-- @param status_byte number MIDI status byte for this event
-- @return table The new event class
-- @local
local function _simple_system_event(name, status_byte)
  local EventClass
  EventClass = class(name) : extends(TimedEvent) {
    __init = function(self, time_delta)
      TimedEvent.__init(self, time_delta)
    end,

    read = function(file, time_delta)
      return EventClass(time_delta)
    end,

    write = function(self, file, context)
      _write_escaped(file, self.time_delta, context, status_byte)
    end,

    __tostring = function(self)
      return compat.format('%s(%d)', name, self.time_delta)
    end,
  }
  return EventClass
end

--- Tune Request event (0xF6).
-- Requests that analog synthesizers tune their oscillators.
-- @type TuneRequestEvent
-- @field time_delta number Delta time in ticks
TuneRequestEvent = _simple_system_event('TuneRequestEvent', 0xF6)

--- Timing Clock event (0xF8).
-- Sent 24 times per quarter note for synchronization.
-- @type TimingClockEvent
-- @field time_delta number Delta time in ticks
TimingClockEvent = _simple_system_event('TimingClockEvent', 0xF8)

--- Start event (0xFA).
-- Starts playback from the beginning of the song.
-- @type StartEvent
-- @field time_delta number Delta time in ticks
StartEvent = _simple_system_event('StartEvent', 0xFA)

--- Continue event (0xFB).
-- Resumes playback from the current position.
-- @type ContinueEvent
-- @field time_delta number Delta time in ticks
ContinueEvent = _simple_system_event('ContinueEvent', 0xFB)

--- Stop event (0xFC).
-- Stops playback.
-- @type StopEvent
-- @field time_delta number Delta time in ticks
StopEvent = _simple_system_event('StopEvent', 0xFC)

--- Active Sensing event (0xFE).
-- Sent periodically to indicate the connection is active.
-- @type ActiveSensingEvent
-- @field time_delta number Delta time in ticks
ActiveSensingEvent = _simple_system_event('ActiveSensingEvent', 0xFE)

--- System Reset event (0xFF as real-time).
-- Resets all devices to power-on state.
-- Note: a bare 0xFF in a MIDI file starts a meta event, so a system reset
-- is only recognized inside an escape (0xF7) event.
-- @type SystemResetEvent
-- @field time_delta number Delta time in ticks
SystemResetEvent = _simple_system_event('SystemResetEvent', 0xFF)

-- Length of the data of the meta events whose data is read into fields, by
-- meta command
local _meta_data_lengths = { [0x51] = 3, [0x54] = 5, [0x58] = 4, [0x59] = 2 }

--- Meta Event base class (0xFF).
-- Meta events contain non-MIDI data such as tempo, time signature, lyrics, etc.
-- They are only meaningful within MIDI files, not for real-time playback.
-- @type MetaEvent
-- @field time_delta number Delta time in ticks
-- @field data table Event-specific data bytes
-- @field meta_command number Meta event type identifier
MetaEvent = class 'MetaEvent' : extends(TimedEvent) {
  --- Create a new MetaEvent.
  -- @function MetaEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data table|string Event data bytes (default none)
  -- @param meta_command number Meta event type identifier, needed only
  --   for types that have no class of their own
  __init = function(self, time_delta, data, meta_command)
    TimedEvent.__init(self, time_delta)
    self.data = _copy_bytes(data)
    if meta_command then
      validation.assert_8bit(meta_command, 'Meta command')
      self.meta_command = meta_command
    end
  end,

  --- Get the data bytes for this meta event.
  -- Subclasses with canonical fields override this to
  -- compute data from those fields.
  -- @return table Array of data bytes
  -- @local
  _get_data = function(self)
    return self.data
  end,

  --- Check the fields of the event, which may have been assigned since
  -- the constructor did. Subclasses with canonical fields override this.
  -- @raise error if a field is invalid
  -- @local
  _validate = function(self)
  end,

  --- Read a meta event from file.
  -- Events whose data is read into fields are read without data beyond that.
  -- @param file file Binary input file handle
  -- @param time_delta number Delta time already read
  -- @param context table Optional read context. If it is lenient, an event
  --   whose data is invalid is returned as an empty TextEvent, which keeps
  --   the time of those after it.
  -- @return MetaEvent The parsed meta event
  read = function(file, time_delta, context)
    local meta_command = midi_io.readUInt8be(file)
    -- Meta event data length is a variable-length quantity per the MIDI spec
    local length = TimedEvent._read_event_time(file)
    local bytes = midi_io.readBytes(file, length)
    -- Later revisions of the format may add data to an event. What is not
    -- known about has to be ignored.
    local known_length = _meta_data_lengths[meta_command] or length
    local data = _copy_bytes(string.sub(bytes, 1, known_length))

    local meta_event = MetaEvent.types[meta_command]
    if not meta_event then
      return MetaEvent(time_delta, data, meta_command)
    elseif not (context and context.lenient) then
      return meta_event(time_delta, data)
    end
    local ok, event = pcall(meta_event, time_delta, data)
    if ok then
      if length > known_length then
        _warn(context, 'Meta event 0x%02X was read without its last %d bytes',
          meta_command, length - known_length)
      end
      return event
    end
    -- Without the place in the source that raised it
    local problem = string.gsub(tostring(event), '^.-:%d+: ', '')
    _warn(context, 'Meta event 0x%02X was read as empty text: %s',
      meta_command, problem)
    return TextEvent(time_delta)
  end,

  --- Write the meta event to file.
  -- @function MetaEvent:write
  -- @param file file Binary output file handle
  -- @param context table Write context; meta events cancel running status
  write = function(self, file, context)
    assert(self.meta_command, 'Meta event has no meta_command')
    self:_validate()
    TimedEvent._write_event_time(file, self.time_delta)
    midi_io.writeUInt8be(file, 0xFF)
    midi_io.writeUInt8be(file, self.meta_command)
    local data = self:_get_data()
    -- Meta event data length is a variable-length quantity per the MIDI spec
    TimedEvent._write_event_time(file, #data)
    for i=1, #data do
      midi_io.writeUInt8be(file, data[i])
    end
    if context then context.previous_command_byte = 0 end
  end,

  __eq = function(self, other)
    if self.class ~= other.class then return false end
    if self.time_delta ~= other.time_delta then return false end
    if self.meta_command ~= other.meta_command then return false end
    return _bytes_equal(self:_get_data(), other:_get_data())
  end,

  clone = function(self)
    local copy = self.class(self.time_delta, self:_get_data())
    copy.meta_command = self.meta_command
    return copy
  end,

  __tostring = function(self)
    local argument_strings = { self.time_delta }
    if self.class == MetaEvent and self.meta_command then
      table.insert(argument_strings,
        compat.format('type=0x%02X', self.meta_command))
    end
    local data = self:_get_data()
    for i = 1, #data do
      table.insert(argument_strings, data[i])
    end
    return compat.format(
      '%s(%s)',
      self.class.__name,
      table.concat(argument_strings, ', '))
  end,

  command = 0xFF,
}

--- Base class of the meta events that hold text.
-- The text can be given to the constructor as a string. MIDI files do not
-- record a character encoding, so it is treated as plain bytes.
-- @type TextMetaEvent
TextMetaEvent = class 'TextMetaEvent' : extends(MetaEvent) {
  --- Get the text of the event.
  -- @return string The text
  get_text = function(self)
    local characters = {}
    for i, byte in ipairs(self.data) do
      characters[i] = string.char(byte)
    end
    return table.concat(characters)
  end,

  --- Set the text of the event.
  -- @function TextMetaEvent:set_text
  -- @param text string The text
  set_text = function(self, text)
    arguments.check(type(text) == 'string', 'Text must be a string')
    self.data = _copy_bytes(text)
  end,

  __tostring = function(self)
    return compat.format('%s(%d, %s)',
      self.class.__name, self.time_delta, _quote(self:get_text()))
  end,
}

--- Sequence Number meta event (0x00).
-- Optional event at the beginning of a track.
-- @type SetSequenceNumberEvent
SetSequenceNumberEvent = class 'SetSequenceNumberEvent' : extends(MetaEvent) {
  meta_command = 0x00,

  --- Create a new SetSequenceNumberEvent.
  -- @function SetSequenceNumberEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data number|table Sequence number (0-65535), or raw data bytes
  __init = function(self, time_delta, data)
    if type(data) == 'number' then
      validation.assert_16bit(data, 'Sequence number')
      data = { rshift(data, 8), band(data, 0xFF) }
    end
    self.MetaEvent.__init(self, time_delta, data)
  end,

  --- Get the sequence number.
  -- @return number|nil Sequence number, or nil if the event holds none
  get_sequence_number = function(self)
    if #self.data < 2 then return nil end
    return bor(lshift(self.data[1], 8), self.data[2])
  end,
}

--- Text meta event (0x01).
-- General-purpose text annotation.
-- @type TextEvent
TextEvent = class 'TextEvent' : extends(TextMetaEvent) {
  meta_command = 0x01,
}

--- Copyright meta event (0x02).
-- Copyright notice for the MIDI file.
-- @type CopyrightEvent
CopyrightEvent = class 'CopyrightEvent' : extends(TextMetaEvent) {
  meta_command = 0x02,
}

--- Sequence/Track Name meta event (0x03).
-- Name of the sequence or track.
-- @type SequenceNameEvent
SequenceNameEvent = class 'SequenceNameEvent' : extends(TextMetaEvent) {
  meta_command = 0x03,
}

--- Instrument Name meta event (0x04).
-- Name of the instrument used in the track.
-- @type TrackInstrumentNameEvent
TrackInstrumentNameEvent =
  class 'TrackInstrumentNameEvent' : extends(TextMetaEvent) {
  meta_command = 0x04,
}

--- Lyric meta event (0x05).
-- Lyrics/text to be sung at this time.
-- @type LyricEvent
LyricEvent = class 'LyricEvent' : extends(TextMetaEvent) {
  meta_command = 0x05,
}

--- Marker meta event (0x06).
-- Marks a significant point in the sequence.
-- @type MarkerEvent
MarkerEvent = class 'MarkerEvent' : extends(TextMetaEvent) {
  meta_command = 0x06,
}

--- Cue Point meta event (0x07).
-- Describes an event happening at this point in a video/film.
-- @type CueEvent
CueEvent = class 'CueEvent' : extends(TextMetaEvent) {
  meta_command = 0x07,
}

--- Program Name meta event (0x08).
-- Name of the program/patch used.
-- @type ProgramNameEvent
ProgramNameEvent = class 'ProgramNameEvent' : extends(TextMetaEvent) {
  meta_command = 0x08,
}

--- Device Name meta event (0x09).
-- Name of the MIDI device.
-- @type DeviceNameEvent
DeviceNameEvent = class 'DeviceNameEvent' : extends(TextMetaEvent) {
  meta_command = 0x09,
}

--- MIDI Channel Prefix meta event (0x20).
-- Associates following meta events with a specific channel.
-- @type PrefixAssignmentEvent
PrefixAssignmentEvent = class 'PrefixAssignmentEvent' : extends(MetaEvent) {
  meta_command = 0x20,

  --- Create a new PrefixAssignmentEvent.
  -- @function PrefixAssignmentEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data number|table Channel (0-15), or raw data bytes
  __init = function(self, time_delta, data)
    if type(data) == 'number' then
      validation.assert_channel(data)
      data = { data }
    end
    self.MetaEvent.__init(self, time_delta, data)
  end,

  --- Get the channel.
  -- @return number|nil Channel, or nil if the event holds none
  get_channel = function(self)
    return self.data[1]
  end,
}

--- MIDI Port meta event (0x21).
-- Specifies the MIDI port to use.
-- @type PortChannelPrefixEvent
PortChannelPrefixEvent = class 'PortChannelPrefixEvent' : extends(MetaEvent) {
  meta_command = 0x21,

  --- Create a new PortChannelPrefixEvent.
  -- @function PortChannelPrefixEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data number|table Port (0-127), or raw data bytes
  __init = function(self, time_delta, data)
    if type(data) == 'number' then
      validation.assert_7bit(data, 'Port')
      data = { data }
    end
    self.MetaEvent.__init(self, time_delta, data)
  end,

  --- Get the port.
  -- @return number|nil Port, or nil if the event holds none
  get_port = function(self)
    return self.data[1]
  end,
}

--- End of Track meta event (0x2F).
-- Required at the end of every track.
-- @type EndOfTrackEvent
EndOfTrackEvent = class 'EndOfTrackEvent' : extends(MetaEvent) {
  meta_command = 0x2F,
}

--- Set Tempo meta event (0x51).
-- Sets the tempo in microseconds per quarter note.
-- @type SetTempoEvent
SetTempoEvent = class 'SetTempoEvent' : extends(MetaEvent) {
  meta_command = 0x51,

  --- Create a new SetTempoEvent.
  -- Parses raw data bytes into the canonical `tempo` field.
  -- @function SetTempoEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data number|table Tempo in microseconds per quarter note, a
  --   table with bpm, the tempo in beats per minute (see `set_bpm`), or raw
  --   data bytes (3 bytes; default 120 BPM)
  __init = function(self, time_delta, data)
    if type(data) == 'number' then
      TimedEvent.__init(self, time_delta)
      self:set_tempo(data)
      return
    elseif type(data) == 'table' and data.bpm then
      TimedEvent.__init(self, time_delta)
      self:set_bpm(data.bpm)
      return
    end
    self.MetaEvent.__init(self, time_delta, data)
    if #self.data == 3 then
      self.tempo = bor(lshift(self.data[1], 16),
                       bor(lshift(self.data[2], 8), self.data[3]))
    elseif #self.data == 0 then
      self.tempo = 500000  -- default 120 BPM
    else
      error(compat.format(
        'SetTempoEvent expects 0 or 3 data bytes, got %d',
        #self.data), 2)
    end
    self:_validate()
    self.data = nil  -- canonical fields are the sole source of truth
  end,

  _validate = function(self)
    validation.assert_tempo(self.tempo)
  end,

  _get_data = function(self)
    return {
      band(rshift(self.tempo, 16), 0xFF),
      band(rshift(self.tempo, 8), 0xFF),
      band(self.tempo, 0xFF),
    }
  end,

  --- Get tempo in microseconds per quarter note.
  -- @return number Tempo in microseconds
  get_tempo = function(self)
    return self.tempo
  end,

  --- Set tempo in microseconds per quarter note.
  -- @function SetTempoEvent:set_tempo
  -- @param microseconds_per_quarter number Tempo value
  set_tempo = function(self, microseconds_per_quarter)
    arguments.check(validation.validate_tempo(microseconds_per_quarter))
    self.tempo = microseconds_per_quarter
  end,

  --- Get tempo in beats per minute.
  -- Note: MIDI stores tempo as integer microseconds per quarter note, so
  -- `set_bpm` followed by `get_bpm` may not return the exact original value
  -- for BPM values where 60000000/bpm is not an integer (e.g. 133 BPM).
  -- @return number BPM
  get_bpm = function(self)
    return 60000000 / self.tempo
  end,

  --- Set tempo in beats per minute.
  -- The BPM is converted to integer microseconds per quarter note, which
  -- rounds to the nearest representable tempo.
  -- @function SetTempoEvent:set_bpm
  -- @param bpm number Beats per minute
  set_bpm = function(self, bpm)
    arguments.check(
      type(bpm) == 'number' and bpm > 0, 'BPM must be a positive number')
    local tempo = math.floor(60000000 / bpm + 0.5)
    arguments.check(validation.validate_tempo(tempo))
    self.tempo = tempo
  end,

  __tostring = function(self)
    return compat.format(
      'SetTempoEvent(%d, tempo=%d)',
      self.time_delta, self.tempo)
  end,
}

-- Frame rates by the code in bits 5-6 of the SMPTE offset hours byte
local _smpte_offset_rates = { [0] = 24, [1] = 25, [2] = 29.97, [3] = 30 }

--- SMPTE Offset meta event (0x54).
-- Specifies the SMPTE time at which the track should start.
-- @type SMPTEOffsetEvent
SMPTEOffsetEvent = class 'SMPTEOffsetEvent' : extends(MetaEvent) {
  meta_command = 0x54,

  --- Create a new SMPTEOffsetEvent.
  -- Parses raw data bytes into canonical named fields.
  -- @function SMPTEOffsetEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data table Table with hours, minutes, seconds, frames,
  --   fractional_frames (each default 0) and frame_rate (default 24), or
  --   raw data bytes (5 bytes for SMPTE offset)
  __init = function(self, time_delta, data)
    if type(data) == 'table' and (data.hours or data.minutes
        or data.seconds or data.frames or data.fractional_frames
        or data.frame_rate) then
      TimedEvent.__init(self, time_delta)
      self:set_offset(
        data.hours or 0, data.minutes or 0, data.seconds or 0,
        data.frames or 0, data.fractional_frames, data.frame_rate or 24)
      return
    end
    self.MetaEvent.__init(self, time_delta, data)
    if #self.data == 5 then
      -- The hours byte is 0rrhhhhh: frame rate code, then hours
      self.hours = band(self.data[1], 0x1F)
      self.frame_rate = _smpte_offset_rates[rshift(self.data[1], 5)]
      self.minutes = self.data[2]
      self.seconds = self.data[3]
      self.frames = self.data[4]
      self.fractional_frames = self.data[5]
    elseif #self.data == 0 then
      self.hours = 0
      self.frame_rate = 24
      self.minutes = 0
      self.seconds = 0
      self.frames = 0
      self.fractional_frames = 0
    else
      error(compat.format(
        'SMPTEOffsetEvent expects 0 or 5 data bytes, got %d',
        #self.data), 2)
    end
    self:_validate()
    self.data = nil  -- canonical fields are the sole source of truth
  end,

  _validate = function(self)
    validation.assert_smpte_frame_rate(self.frame_rate)
    validation.assert_smpte_hours(self.hours)
    validation.assert_smpte_minutes(self.minutes)
    validation.assert_smpte_seconds(self.seconds)
    validation.assert_smpte_frames(self.frames)
    validation.assert_smpte_fractional_frames(
      self.fractional_frames)
  end,

  _get_data = function(self)
    local rate_code = 0
    for code, rate in pairs(_smpte_offset_rates) do
      if rate == self.frame_rate then rate_code = code end
    end
    return {
      bor(lshift(rate_code, 5), self.hours), self.minutes, self.seconds,
      self.frames, self.fractional_frames,
    }
  end,

  --- Get SMPTE offset components.
  -- @return table Table with hours, minutes, seconds, frames,
  --   fractional_frames, frame_rate
  get_offset = function(self)
    return {
      hours = self.hours,
      minutes = self.minutes,
      seconds = self.seconds,
      frames = self.frames,
      fractional_frames = self.fractional_frames,
      frame_rate = self.frame_rate,
    }
  end,

  --- Set SMPTE offset components.
  -- @function SMPTEOffsetEvent:set_offset
  -- @param hours number Hours (0-23)
  -- @param minutes number Minutes (0-59)
  -- @param seconds number Seconds (0-59)
  -- @param frames number Frames, less than the frame rate (0-29). Events
  --   read from a file may hold up to 29 at any rate.
  -- @param fractional_frames number Sub-frames (default 0)
  -- @param frame_rate number Frame rate: 24, 25, 29.97 or 30 (default
  --   unchanged)
  set_offset = function(
      self, hours, minutes, seconds,
      frames, fractional_frames, frame_rate)
    frame_rate = frame_rate or self.frame_rate
    arguments.check(validation.validate_smpte_frame_rate(frame_rate))
    arguments.check(validation.validate_smpte_hours(hours))
    arguments.check(validation.validate_smpte_minutes(minutes))
    arguments.check(validation.validate_smpte_seconds(seconds))
    arguments.check(validation.validate_smpte_frames(frames, frame_rate))
    fractional_frames = fractional_frames or 0
    arguments.check(
      validation.validate_smpte_fractional_frames(fractional_frames))
    self.frame_rate = frame_rate
    self.hours = hours
    self.minutes = minutes
    self.seconds = seconds
    self.frames = frames
    self.fractional_frames = fractional_frames
  end,

  __tostring = function(self)
    return compat.format(
      'SMPTEOffsetEvent(%d, %02d:%02d:%02d:%02d.%02d)',
      self.time_delta,
      self.hours, self.minutes, self.seconds,
      self.frames, self.fractional_frames)
  end,
}

--- Time Signature meta event (0x58).
-- Defines the time signature (e.g., 4/4, 3/4, 6/8).
-- @type TimeSignatureEvent
TimeSignatureEvent = class 'TimeSignatureEvent' : extends(MetaEvent) {
  meta_command = 0x58,

  --- Create a new TimeSignatureEvent.
  -- Parses raw data bytes into canonical named fields.
  -- @function TimeSignatureEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data table Table with numerator, denominator (each default
  --   4), clocks_per_metronome_click and thirty_seconds_per_quarter, or
  --   raw data bytes (4 bytes for time signature)
  __init = function(self, time_delta, data)
    if type(data) == 'table' and (data.numerator or data.denominator
        or data.clocks_per_metronome_click
        or data.thirty_seconds_per_quarter) then
      TimedEvent.__init(self, time_delta)
      self:set_time_signature(
        data.numerator or 4, data.denominator or 4,
        data.clocks_per_metronome_click, data.thirty_seconds_per_quarter)
      return
    end
    self.MetaEvent.__init(self, time_delta, data)
    if #self.data == 4 then
      self.numerator = self.data[1]
      -- A power that is too large may not be possible to shift by.
      local power = self.data[2]
      self.denominator = power > 8 and 2 ^ power or lshift(1, power)
      self.clocks_per_metronome_click = self.data[3]
      self.thirty_seconds_per_quarter = self.data[4]
    elseif #self.data == 0 then
      self.numerator = 4
      self.denominator = 4
      self.clocks_per_metronome_click = 24
      self.thirty_seconds_per_quarter = 8
    else
      error(compat.format(
        'TimeSignatureEvent expects 0 or 4 data bytes, got %d',
        #self.data), 2)
    end
    self:_validate()
    self.data = nil  -- canonical fields are the sole source of truth
  end,

  _validate = function(self)
    validation.assert_8bit(self.numerator, 'Numerator')
    validation.assert_denominator(self.denominator)
    validation.assert_8bit(
      self.clocks_per_metronome_click,
      'Clocks per metronome click')
    validation.assert_8bit(
      self.thirty_seconds_per_quarter,
      'Thirty-seconds per quarter')
  end,

  --- Get time signature components.
  -- @return table Table with numerator, denominator,
  --   clocks_per_metronome_click, thirty_seconds_per_quarter
  get_time_signature = function(self)
    return {
      numerator = self.numerator,
      denominator = self.denominator,
      clocks_per_metronome_click = self.clocks_per_metronome_click,
      thirty_seconds_per_quarter = self.thirty_seconds_per_quarter,
    }
  end,

  _get_data = function(self)
    local denominator_power = _ilog2(self.denominator)
    return {
      self.numerator,
      denominator_power,
      self.clocks_per_metronome_click,
      self.thirty_seconds_per_quarter,
    }
  end,

  --- Set time signature.
  -- @function TimeSignatureEvent:set_time_signature
  -- @param numerator number Beats per measure (e.g., 4 for 4/4)
  -- @param denominator number Note value per beat
  --   (must be power of 2, e.g., 4 for quarter note)
  -- @param clocks_per_click number MIDI clocks per metronome click (default 24)
  -- @param thirty_seconds_per_quarter number 32nd notes
  --   per quarter note (default 8)
  set_time_signature = function(
      self, numerator, denominator,
      clocks_per_click, thirty_seconds_per_quarter)
    arguments.check(validation.validate_8bit(numerator, 'Numerator'))
    arguments.check(validation.validate_denominator(denominator))
    clocks_per_click = clocks_per_click or 24
    thirty_seconds_per_quarter = thirty_seconds_per_quarter or 8
    arguments.check(validation.validate_8bit(
      clocks_per_click, 'Clocks per metronome click'))
    arguments.check(validation.validate_8bit(
      thirty_seconds_per_quarter, 'Thirty-seconds per quarter'))
    self.numerator = numerator
    self.denominator = denominator
    self.clocks_per_metronome_click = clocks_per_click
    self.thirty_seconds_per_quarter = thirty_seconds_per_quarter
  end,

  __tostring = function(self)
    return compat.format(
      'TimeSignatureEvent(%d, %d/%d)',
      self.time_delta,
      self.numerator, self.denominator)
  end,
}

--- Key Signature meta event (0x59).
-- Defines the key signature (sharps/flats and major/minor).
-- @type KeySignatureEvent
KeySignatureEvent = class 'KeySignatureEvent' : extends(MetaEvent) {
  meta_command = 0x59,

  --- Create a new KeySignatureEvent.
  -- Parses raw data bytes into canonical named fields.
  -- @function KeySignatureEvent:__init
  -- @param time_delta number Delta time in ticks
  -- @param data table Table with sharps_flats (default 0) and is_minor
  --   (default false), or raw data bytes (2 bytes for key signature)
  __init = function(self, time_delta, data)
    if type(data) == 'table'
        and (data.sharps_flats or data.is_minor ~= nil) then
      TimedEvent.__init(self, time_delta)
      self:set_key_signature(data.sharps_flats or 0, data.is_minor or false)
      return
    end
    self.MetaEvent.__init(self, time_delta, data)
    if #self.data == 2 then
      local sf = self.data[1]
      -- Convert from unsigned to signed
      if sf > 127 then sf = sf - 256 end
      self.sharps_flats = sf
      self.is_minor = self.data[2] == 1
      -- Some files hold other values, such as 255. They are read as major,
      -- but kept so that writing the event does not change it.
      if self.data[2] > 1 then self._unknown_mode = self.data[2] end
    elseif #self.data == 0 then
      self.sharps_flats = 0
      self.is_minor = false
    else
      error(compat.format(
        'KeySignatureEvent expects 0 or 2 data bytes, got %d',
        #self.data), 2)
    end
    self:_validate()
    self.data = nil  -- canonical fields are the sole source of truth
  end,

  _validate = function(self)
    validation.assert_sharps_flats(self.sharps_flats)
    validation.assert_boolean(self.is_minor, 'is_minor')
  end,

  --- Get key signature components.
  -- @return table Table with sharps_flats (-7 to +7) and is_minor (boolean)
  get_key_signature = function(self)
    return {
      sharps_flats = self.sharps_flats,
      is_minor = self.is_minor,
    }
  end,

  _get_data = function(self)
    -- Convert from signed to unsigned for raw bytes
    local sf = self.sharps_flats
    if sf < 0 then sf = sf + 256 end
    return { sf, self.is_minor and 1 or self._unknown_mode or 0 }
  end,

  --- Set key signature.
  -- @function KeySignatureEvent:set_key_signature
  -- @param sharps_flats number Number of sharps (+) or flats (-), from -7 to +7
  -- @param is_minor boolean True for minor key, false for major
  set_key_signature = function(self, sharps_flats, is_minor)
    arguments.check(validation.validate_sharps_flats(sharps_flats))
    arguments.check(validation.validate_boolean(is_minor, 'is_minor'))
    self.sharps_flats = sharps_flats
    self.is_minor = is_minor
    self._unknown_mode = nil
  end,

  __tostring = function(self)
    return compat.format(
      'KeySignatureEvent(%d, sf=%d, %s)',
      self.time_delta,
      self.sharps_flats,
      self.is_minor and 'minor' or 'major')
  end,
}

--- Sequencer Specific meta event (0x7F).
-- Manufacturer-specific sequencer data.
-- @type SequencerSpecificEvent
SequencerSpecificEvent = class 'SequencerSpecificEvent' : extends(MetaEvent) {
  meta_command = 0x7F,
}

-- Register channel voice events by command nibble
local event_type_list = {
  NoteEndEvent,
  NoteBeginEvent,
  PolyphonicKeyPressureEvent,
  ControllerChangeEvent,
  ProgramChangeEvent,
  ChannelPressureChangeEvent,
  PitchWheelChangeEvent,
}

Event.types = event_types
for _, v in ipairs(event_type_list) do
  event_types[v.command] = v
  -- Looking up an inherited method is slow, and these are used on every event.
  v.write = v.write
  v.clone = v.clone
end

-- Register meta events by meta command
local meta_event_type_list = {
  SetSequenceNumberEvent,
  TextEvent,
  CopyrightEvent,
  SequenceNameEvent,
  TrackInstrumentNameEvent,
  LyricEvent,
  MarkerEvent,
  CueEvent,
  ProgramNameEvent,
  DeviceNameEvent,
  PrefixAssignmentEvent,
  PortChannelPrefixEvent,
  EndOfTrackEvent,
  SetTempoEvent,
  SMPTEOffsetEvent,
  TimeSignatureEvent,
  KeySignatureEvent,
  SequencerSpecificEvent,
}

local meta_event_types = {}
MetaEvent.types = meta_event_types
for _, v in ipairs(meta_event_type_list) do
  meta_event_types[v.meta_command] = v
end

-- Register System Common and System Real-Time messages.
-- Files should only hold these inside an escape (0xF7) event, but bare ones
-- are accepted when reading. A bare 0xFF is not among them: in a MIDI file
-- it starts a meta event, which Event.read handles itself.
local system_event_types = {}
Event.system_types = system_event_types
system_event_types[0xF0] = SystemExclusiveEvent
system_event_types[0xF1] = MIDITimeCodeQuarterFrameEvent
system_event_types[0xF2] = SongPositionPointerEvent
system_event_types[0xF3] = SongSelectEvent
system_event_types[0xF6] = TuneRequestEvent
system_event_types[0xF8] = TimingClockEvent
system_event_types[0xFA] = StartEvent
system_event_types[0xFB] = ContinueEvent
system_event_types[0xFC] = StopEvent
system_event_types[0xFE] = ActiveSensingEvent
system_event_types[0xF7] = EscapeEvent

-- System messages recognized inside an escape event, with their length in
-- bytes including the status byte.
Event.escaped_types = {
  [0xF1] = { type = MIDITimeCodeQuarterFrameEvent, length = 2 },
  [0xF2] = { type = SongPositionPointerEvent, length = 3 },
  [0xF3] = { type = SongSelectEvent, length = 2 },
  [0xF6] = { type = TuneRequestEvent, length = 1 },
  [0xF8] = { type = TimingClockEvent, length = 1 },
  [0xFA] = { type = StartEvent, length = 1 },
  [0xFB] = { type = ContinueEvent, length = 1 },
  [0xFC] = { type = StopEvent, length = 1 },
  [0xFE] = { type = ActiveSensingEvent, length = 1 },
  [0xFF] = { type = SystemResetEvent, length = 1 },
}

return _M

