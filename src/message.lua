--- MIDI Message Module.
-- Converts between events and the bytes sent over a MIDI connection, which
-- differ from those in a file: messages have no delta times, system messages
-- are sent as they are, and there are no meta events.
--
-- @module lua-midi.message
-- @copyright 2026 Alexander Ames
-- @license MIT
-- @usage
-- local midi = require 'lua-midi'
--
-- port:send(midi.encode_message(midi.event.NoteBeginEvent(0, 0, 60, 100)))
--
-- -- Bytes may arrive in pieces of any size
-- local parser = midi.MessageParser()
-- for _, event in ipairs(parser:feed(port:receive())) do print(event) end

local llx = require 'llx'
local compat = require 'llx.compat'
local arguments = require 'lua-midi.arguments'
local midi_event = require 'lua-midi.event'
local midi_io = require 'lua-midi.io'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class

local band = compat.band

--- Turn an array of bytes into a string.
-- @local
local function _bytes_to_string(bytes)
  local characters = {}
  for i, byte in ipairs(bytes) do characters[i] = string.char(byte) end
  return table.concat(characters)
end

--- Get the number of data bytes that follow a status byte.
-- @return number The number; infinite for system exclusive messages, and 0
--   for undefined ones
-- @local
local function _data_length(status)
  if status == 0xF0 then return math.huge end
  if status > 0xF0 then
    local message = midi_event.Event.escaped_types[status]
    return message and message.length - 1 or 0
  end
  local command = band(status, 0xF0)
  return (command == 0xC0 or command == 0xD0) and 1 or 2
end

--- Create the event for a complete system message.
-- @return TimedEvent|nil The event, or nil if the message is undefined
-- @local
local function _system_event(status, data)
  local message = midi_event.Event.escaped_types[status]
  if not message then return nil end
  return message.type.read(
    midi_io.string_reader(_bytes_to_string(data)), 0)
end

--- Create the event for a complete channel message.
-- @local
local function _channel_event(status, data)
  local EventType = midi_event.Event.types[band(status, 0xF0)]
  local channel = band(status, 0x0F)
  if EventType == midi_event.PitchWheelChangeEvent then
    return EventType(0, channel, data[1] + data[2] * 128)
  end
  return EventType(0, channel, data[1], data[2])
end

--- Get the bytes that send an event over a MIDI connection.
-- The status byte is always included, except that the data of an escape
-- event is given as it is. The delta time is not part of the bytes.
-- @param event TimedEvent The event
-- @return string The bytes
-- @raise error for a meta event, which only exists in files, or if a system
--   exclusive message holds bytes above 127
function encode_message(event)
  arguments.check(arguments.is_event(event), 'Event expected')
  if midi_event.MetaEvent:__isinstance(event) then
    error('Meta events cannot be sent as messages', 2)
  end
  if event.class == midi_event.SystemExclusiveEvent then
    for _, byte in ipairs(event.data) do
      arguments.check(
        validation.validate_7bit(byte, 'System exclusive data byte'))
    end
    return '\240' .. _bytes_to_string(event.data)
      .. (event.is_terminated and '\247' or '')
  elseif event.class == midi_event.EscapeEvent then
    return _bytes_to_string(event.data)
  end

  local parts = {}
  local copy = event:clone()
  copy.time_delta = 0
  copy:write({write = function(_, s) table.insert(parts, s) end})
  local bytes = table.concat(parts)
  -- Channel events follow their delta time. In a file, system messages are
  -- also wrapped in an escape: 0xF7 and the length, a byte each.
  return string.sub(bytes, event.channel and 2 or 4)
end

--- Reads messages from the bytes received over a MIDI connection.
-- @type MessageParser
MessageParser = class 'MessageParser' {
  --- Create a new MessageParser.
  -- @function MessageParser:__init
  __init = function(self)
    self:reset()
  end,

  --- Forget an incomplete message and the running status.
  reset = function(self)
    self._status = nil  -- of the message being received
    self._is_running = false  -- whether the status applies to later data
    self._data = {}
  end,

  --- Read the messages completed by some bytes.
  -- A message can be spread over several calls. Running status and real-time
  -- messages within others are understood. A System Reset ends the running
  -- status and any incomplete message. Undefined messages and data without
  -- a status are ignored. A system exclusive message that is
  -- interrupted by another message is not terminated.
  -- @function MessageParser:feed
  -- @param bytes string The bytes received
  -- @return List Events with a delta time of 0
  feed = function(self, bytes)
    arguments.check(type(bytes) == 'string', 'Bytes must be a string')
    local events = llx.List{}
    for i = 1, #bytes do
      local event = self:_advance(string.byte(bytes, i))
      if event then table.insert(events, event) end
      -- A status byte that interrupts a message can also be one of its own.
      if self._next_event then
        table.insert(events, self._next_event)
        self._next_event = nil
      end
    end
    return events
  end,

  --- Read one byte.
  -- @return TimedEvent|nil The event it completes
  -- @local
  _advance = function(self, byte)
    if byte >= 0xF8 and byte < 0xFF then
      -- These real-time messages can occur anywhere and change nothing.
      return _system_event(byte, {})
    elseif byte < 0x80 then
      return self:_add_data(byte)
    end

    local interrupted
    if self._status == 0xF0 then
      interrupted = midi_event.SystemExclusiveEvent(
        0, self._data, byte == 0xF7)
    end
    self._data = {}
    self._status = byte
    self._is_running = byte < 0xF0
    if _data_length(byte) == 0 then
      self._status = nil
      if interrupted then
        self._next_event = _system_event(byte, {})
      else
        return _system_event(byte, {})
      end
    end
    return interrupted
  end,

  --- Read one data byte.
  -- @local
  _add_data = function(self, byte)
    local status = self._status
    if not status then return nil end
    table.insert(self._data, byte)
    if status == 0xF0 or #self._data < _data_length(status) then return nil end
    local data = self._data
    self._data = {}
    if not self._is_running then self._status = nil end
    if status >= 0xF0 then return _system_event(status, data) end
    return _channel_event(status, data)
  end,
}

--- Read the messages in a string of bytes.
-- An incomplete message at the end is left out; use a `MessageParser` for
-- bytes that arrive in pieces.
-- @param bytes string The bytes
-- @return List Events with a delta time of 0
function decode_messages(bytes)
  arguments.check(type(bytes) == 'string', 'Bytes must be a string')
  return MessageParser():feed(bytes)
end

return _M
