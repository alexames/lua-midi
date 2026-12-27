--- MIDI System Exclusive Module.
-- Builds common system exclusive messages. Each of these functions takes a
-- delta time in ticks (default 0). The General MIDI and master volume messages
-- address all devices, the GS and XG resets those with the default device
-- number.
--
-- @module lua-midi.sysex
-- @copyright 2026 Alexander Ames
-- @license MIT
-- @usage
-- local midi = require 'lua-midi'
-- local track = midi.Track{
--   midi.sysex.gm_reset(),
--   midi.sysex.master_volume(0, 12000),
-- }

local llx = require 'llx'
local compat = require 'llx.compat'
local arguments = require 'lua-midi.arguments'
local event = require 'lua-midi.event'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()

local band, rshift = compat.band, compat.rshift

--- Build the message that turns General MIDI on, resetting the device.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function gm_reset(time_delta)
  arguments.check(validation.validate_time_delta(time_delta or 0))
  return event.SystemExclusiveEvent(
    time_delta or 0, {0x7E, 0x7F, 0x09, 0x01})
end

--- Build the message that turns General MIDI off.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function gm_off(time_delta)
  arguments.check(validation.validate_time_delta(time_delta or 0))
  return event.SystemExclusiveEvent(
    time_delta or 0, {0x7E, 0x7F, 0x09, 0x02})
end

--- Build the message that turns General MIDI 2 on, resetting the device.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function gm2_reset(time_delta)
  arguments.check(validation.validate_time_delta(time_delta or 0))
  return event.SystemExclusiveEvent(
    time_delta or 0, {0x7E, 0x7F, 0x09, 0x03})
end

--- Build the message that resets a Roland GS device.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function gs_reset(time_delta)
  arguments.check(validation.validate_time_delta(time_delta or 0))
  return event.SystemExclusiveEvent(time_delta or 0,
    {0x41, 0x10, 0x42, 0x12, 0x40, 0x00, 0x7F, 0x00, 0x41})
end

--- Build the message that turns Yamaha XG on, resetting the device.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function xg_reset(time_delta)
  arguments.check(validation.validate_time_delta(time_delta or 0))
  return event.SystemExclusiveEvent(time_delta or 0,
    {0x43, 0x10, 0x4C, 0x00, 0x00, 0x7E, 0x00})
end

-- The data of messages that reset a device, whose number is the second byte
local RESETS = {
  gm_reset().data, gm_off().data, gm2_reset().data,
  gs_reset().data, xg_reset().data,
  -- Mode 1 and mode 2 of the Roland SC-88
  {0x41, 0x10, 0x42, 0x12, 0x00, 0x00, 0x7F, 0x00, 0x01},
  {0x41, 0x10, 0x42, 0x12, 0x00, 0x00, 0x7F, 0x01, 0x00},
  -- All parameters of an XG device
  {0x43, 0x10, 0x4C, 0x00, 0x00, 0x7F, 0x00},
}

--- Tell whether an event is a message that resets a device.
-- This is true for the General MIDI, GS and XG messages above, the one that
-- sets the mode of a Roland SC-88, and the one that resets the parameters of
-- an XG device, each with any device number, and for `SystemResetEvent`. A
-- message that is split over several events is not recognized.
--
-- Functions that follow the settings of channels, such as `MidiFile:slice`,
-- only take those into account that reset most devices: the messages with
-- device number 7Fh, which is for all devices, or 10h, the default number,
-- and `SystemResetEvent`.
-- @param message Event Any event
-- @return boolean True if it is such a message
function is_reset(message)
  arguments.check(type(message) == 'table', 'Event expected')
  if message.class == event.SystemResetEvent then return true end
  if message.class ~= event.SystemExclusiveEvent
      or not message.is_terminated then
    return false
  end
  local data = message.data
  for _, reset in ipairs(RESETS) do
    local is_same = #data == #reset
    for i, byte in ipairs(reset) do
      is_same = is_same and (i == 2 or data[i] == byte)
    end
    if is_same then return true end
  end
  return false
end

--- Build the message that sets the volume of the whole device.
-- @param time_delta number|nil Delta time in ticks (default 0)
-- @param volume number 14-bit volume (0-16383)
-- @return SystemExclusiveEvent The message
function master_volume(time_delta, volume)
  arguments.check(validation.validate_time_delta(time_delta or 0))
  arguments.check(validation.validate_14bit(volume, 'Master volume'))
  return event.SystemExclusiveEvent(time_delta or 0,
    {0x7F, 0x7F, 0x04, 0x01, band(volume, 0x7F), rshift(volume, 7)})
end

return _M
