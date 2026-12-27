--- MIDI System Exclusive Module.
-- Builds common system exclusive messages. Each function takes a delta time
-- in ticks (default 0). The General MIDI and master volume messages address
-- all devices, the GS and XG resets those with the default device number.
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
local event = require 'lua-midi.event'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()

local band, rshift = compat.band, compat.rshift

--- Build the message that turns General MIDI on, resetting the device.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function gm_reset(time_delta)
  return event.SystemExclusiveEvent(
    time_delta or 0, {0x7E, 0x7F, 0x09, 0x01})
end

--- Build the message that turns General MIDI off.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function gm_off(time_delta)
  return event.SystemExclusiveEvent(
    time_delta or 0, {0x7E, 0x7F, 0x09, 0x02})
end

--- Build the message that turns General MIDI 2 on, resetting the device.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function gm2_reset(time_delta)
  return event.SystemExclusiveEvent(
    time_delta or 0, {0x7E, 0x7F, 0x09, 0x03})
end

--- Build the message that resets a Roland GS device.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function gs_reset(time_delta)
  return event.SystemExclusiveEvent(time_delta or 0,
    {0x41, 0x10, 0x42, 0x12, 0x40, 0x00, 0x7F, 0x00, 0x41})
end

--- Build the message that turns Yamaha XG on, resetting the device.
-- @param time_delta number Delta time in ticks (default 0)
-- @return SystemExclusiveEvent The message
function xg_reset(time_delta)
  return event.SystemExclusiveEvent(time_delta or 0,
    {0x43, 0x10, 0x4C, 0x00, 0x00, 0x7E, 0x00})
end

--- Build the message that sets the volume of the whole device.
-- @param time_delta number|nil Delta time in ticks (default 0)
-- @param volume number 14-bit volume (0-16383)
-- @return SystemExclusiveEvent The message
function master_volume(time_delta, volume)
  validation.assert_14bit(volume, 'Master volume')
  return event.SystemExclusiveEvent(time_delta or 0,
    {0x7F, 0x7F, 0x04, 0x01, band(volume, 0x7F), rshift(volume, 7)})
end

return _M
