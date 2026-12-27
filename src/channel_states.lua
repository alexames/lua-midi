--- MIDI Channel States Module.
-- Follows the settings of the MIDI channels: programs, controllers, pitch
-- bend, channel pressure and parameters.
--
-- @module lua-midi.channel_states
-- @copyright 2026 Alexander Ames
-- @license MIT
-- @usage
-- -- Look up how the channels are set at a tick
-- for channel, port, state in song:get_channel_states(960):channels() do
--   print(port, channel, state.program,
--     state.controllers[midi.controller.volume.value])
-- end
--
-- -- Follow the channels while a song is played
-- local states = midi.ChannelStates()
-- for seconds, event, tick, track, port in song:playback_events() do
--   states:advance(event, port)
-- end

local llx = require 'llx'
local arguments = require 'lua-midi.arguments'
local midi_event = require 'lua-midi.event'
local playback_state = require 'lua-midi.playback_state'
local sysex = require 'lua-midi.sysex'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class

-- The fields of a state: those that hold a number, and those that hold a
-- table by the number of a controller or parameter
local NUMBERS = {'program', 'bank_msb', 'bank_lsb', 'pitch_bend', 'pressure'}
local TABLES = {
  'controllers', 'registered_parameters', 'non_registered_parameters',
}

local RESET_ALL_CONTROLLERS = 121

-- Controllers that are not settings: those that set parameters, and those
-- that apply to a single note
local IS_NO_SETTING = {
  [6] = true, [38] = true, [96] = true, [97] = true,
  [98] = true, [99] = true, [100] = true, [101] = true,
  [84] = true, [88] = true,
}

-- The values that controllers get from Reset All Controllers
local RESET_VALUES = {
  [1] = 0, [11] = 127, [64] = 0, [65] = 0, [66] = 0, [67] = 0,
}

local function _set_controller(state, number, value)
  local controllers = state.controllers
  controllers[number] = value
  -- A new high byte sets the low one to 0. The bytes of a bank are separate.
  if number >= 1 and number <= 31 and controllers[number + 32] then
    controllers[number + 32] = 0
  end
end

--- The settings of all channels, as far as they are known.
-- The state of a channel is a table with the fields below. What was not sent
-- yet is nil, as it depends on the device.
--
-- * `program`: number of the program (0-127)
-- * `bank_msb` and `bank_lsb`: the bank of the program, that is the values of
--   controllers 0 and 32 when it was chosen
-- * `controllers`: table with the value of each controller by its number.
--   Channel mode messages (120-127), those that set parameters (6, 38, 96-101)
--   and those that apply to a single note (84, 88) are left out. A new high
--   byte (1-31) sets the low byte (33-63) to 0 if that was sent.
-- * `pitch_bend`: pitch bend (0-16383), 8192 in the center
-- * `pressure`: channel pressure (0-127)
-- * `registered_parameters` and `non_registered_parameters`: tables with the
--   14-bit value of each parameter by its number; see `parameter_changes`
--
-- @type ChannelStates
ChannelStates = class 'ChannelStates' {
  --- Create a new ChannelStates, in which nothing is known yet.
  -- @function ChannelStates:__init
  __init = function(self)
    self._states = {}  -- by address, which is port * 16 + channel
    self._is_used = {}  -- by address
    self._parameters = {}  -- by port
  end,

  --- Go through the channels that events were sent to.
  -- @function ChannelStates:channels
  -- @return function Iterator over each channel, its port and its state, see
  --   `get`, in the order of the ports and channels
  -- @usage
  -- for channel, port, state in states:channels() do
  --   print(port, channel, state.program)
  -- end
  channels = function(self)
    local addresses = {}
    for address in pairs(self._is_used) do table.insert(addresses, address) end
    table.sort(addresses)
    local i = 0
    return function()
      i = i + 1
      local address = addresses[i]
      if not address then return nil end
      return address % 16, math.floor(address / 16), self._states[address]
    end
  end,

  --- Get the state of a channel.
  -- @function ChannelStates:get
  -- @param channel number MIDI channel (0-15)
  -- @param port number MIDI port (default 0)
  -- @return table The state, which changes with the events that follow
  get = function(self, channel, port)
    port = port or 0
    arguments.check(validation.validate_channel(channel))
    arguments.check(validation.validate_8bit(port, 'Port'))
    local address = port * 16 + channel
    local state = self._states[address]
    if not state then
      state = {}
      for _, field in ipairs(TABLES) do state[field] = {} end
      self._states[address] = state
    end
    return state
  end,

  --- Follow an event.
  -- Reset All Controllers sets modulation and the pedals (controllers 1 and
  -- 64 to 67) and the pressure to 0, expression (11) to 127, and the pitch
  -- bend to its center, and deselects parameters. Some devices reset other
  -- controllers too. After a message that resets the device (see
  -- `sysex.is_reset`), nothing is known about the channels of the port.
  -- @function ChannelStates:advance
  -- @param event TimedEvent Any event; one that sets nothing changes no state
  -- @param port number MIDI port it is sent to (default 0)
  advance = function(self, event, port)
    port = port or 0
    arguments.check(arguments.is_event(event), 'Event expected')
    arguments.check(validation.validate_8bit(port, 'Port'))
    if event.channel then
      self:_advance_channel(event, port)
    elseif sysex.is_reset(event) then
      self:_forget(port)
    end
  end,

  --- Follow a channel event.
  -- @local
  _advance_channel = function(self, event, port)
    local state = self:get(event.channel, port)
    self._is_used[port * 16 + event.channel] = true
    local controllers = state.controllers
    if event.class == midi_event.ProgramChangeEvent then
      local program = event.new_program_number
      -- It may be a member of an enum.
      state.program =
        type(program) == 'table' and llx.tointeger(program) or program
      state.bank_msb, state.bank_lsb = controllers[0], controllers[32]
    elseif event.class == midi_event.PitchWheelChangeEvent then
      state.pitch_bend = event.value
    elseif event.class == midi_event.ChannelPressureChangeEvent then
      state.pressure = event.pressure
    end

    local number = playback_state.controller_number(event)
    if not number then return end
    if number == RESET_ALL_CONTROLLERS then
      for reset_number, value in pairs(RESET_VALUES) do
        _set_controller(state, reset_number, value)
      end
      state.pressure, state.pitch_bend = 0, 0x2000
    elseif number < 120 and not IS_NO_SETTING[number] then
      _set_controller(state, number, event.value)
    end

    local parameters =
      self._parameters[port] or playback_state.new_parameter_state()
    self._parameters[port] = parameters
    local change = parameters:advance(event, port)
    if change then
      local values = change.is_registered and state.registered_parameters
        or state.non_registered_parameters
      values[change.parameter] = change.value
    end
  end,

  --- Forget the settings of the channels of a port.
  -- @local
  _forget = function(self, port)
    self._parameters[port] = nil
    for channel = 0, 15 do
      local state = self._states[port * 16 + channel]
      if state then
        for _, field in ipairs(NUMBERS) do state[field] = nil end
        -- The tables may be in use elsewhere, so they are emptied.
        for _, field in ipairs(TABLES) do
          for number in pairs(state[field]) do state[field][number] = nil end
        end
      end
    end
  end,
}

return _M
