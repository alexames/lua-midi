--- MIDI Controller Module.
-- Names the controller numbers and registered parameters of the MIDI
-- specification, and builds and reads the event sequences that set 14-bit
-- controllers and (non-)registered parameters.
--
-- @module lua-midi.controller
-- @copyright 2026 Alexander Ames
-- @license MIT
-- @usage
-- local midi = require 'lua-midi'
--
-- -- Press the sustain pedal
-- local event = midi.event.ControllerChangeEvent(
--   0, 0, midi.controller.sustain_pedal, 127)
--
-- -- Set the pitch bend range of channel 0 to 12 semitones
-- local events = midi.rpn_events(
--   0, 0, midi.registered_parameter.pitch_bend_range, 12 * 128)
--
-- -- Read the parameters a track sets
-- for _, change in ipairs(midi.parameter_changes(track)) do
--   print(change.tick, change.channel, change.parameter, change.value)
-- end

local llx = require 'llx'
local compat = require 'llx.compat'
local arguments = require 'lua-midi.arguments'
local event = require 'lua-midi.event'
local playback_state = require 'lua-midi.playback_state'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()

local band, rshift = compat.band, compat.rshift

--- Controller enumeration.
-- Maps controller names to numbers. Undefined controllers are omitted.
-- Events hold plain numbers, which never equal a member of an enum, so
-- compare with its value:
-- `event.controller_number == controller.sustain_pedal.value`.
-- @table controller
controller = llx.enum 'controller' {
  -- 0-31: Continuous controllers
  [0] = 'bank_select',
  [1] = 'modulation',
  [2] = 'breath',
  [4] = 'foot_pedal',
  [5] = 'portamento_time',
  [6] = 'data_entry',
  [7] = 'volume',
  [8] = 'balance',
  [10] = 'pan',
  [11] = 'expression',
  [12] = 'effect_control_1',
  [13] = 'effect_control_2',
  [16] = 'general_purpose_1',
  [17] = 'general_purpose_2',
  [18] = 'general_purpose_3',
  [19] = 'general_purpose_4',

  -- 32-63: Low 7 bits of controllers 0-31
  [32] = 'bank_select_lsb',
  [33] = 'modulation_lsb',
  [34] = 'breath_lsb',
  [36] = 'foot_pedal_lsb',
  [37] = 'portamento_time_lsb',
  [38] = 'data_entry_lsb',
  [39] = 'volume_lsb',
  [40] = 'balance_lsb',
  [42] = 'pan_lsb',
  [43] = 'expression_lsb',
  [44] = 'effect_control_1_lsb',
  [45] = 'effect_control_2_lsb',
  [48] = 'general_purpose_1_lsb',
  [49] = 'general_purpose_2_lsb',
  [50] = 'general_purpose_3_lsb',
  [51] = 'general_purpose_4_lsb',

  -- 64-69: Switches
  [64] = 'sustain_pedal',
  [65] = 'portamento',
  [66] = 'sostenuto_pedal',
  [67] = 'soft_pedal',
  [68] = 'legato_pedal',
  [69] = 'hold_2_pedal',

  -- 70-88: Sound controllers
  [70] = 'sound_variation',
  [71] = 'resonance',
  [72] = 'release_time',
  [73] = 'attack_time',
  [74] = 'brightness',
  [75] = 'decay_time',
  [76] = 'vibrato_rate',
  [77] = 'vibrato_depth',
  [78] = 'vibrato_delay',
  [79] = 'sound_controller_10',
  [80] = 'general_purpose_5',
  [81] = 'general_purpose_6',
  [82] = 'general_purpose_7',
  [83] = 'general_purpose_8',
  [84] = 'portamento_control',
  [88] = 'high_resolution_velocity',

  -- 91-95: Effects
  [91] = 'reverb_depth',
  [92] = 'tremolo_depth',
  [93] = 'chorus_depth',
  [94] = 'detune_depth',
  [95] = 'phaser_depth',

  -- 96-101: Parameter numbers
  [96] = 'data_increment',
  [97] = 'data_decrement',
  [98] = 'nrpn_lsb',
  [99] = 'nrpn_msb',
  [100] = 'rpn_lsb',
  [101] = 'rpn_msb',

  -- 120-127: Channel mode messages
  [120] = 'all_sound_off',
  [121] = 'reset_all_controllers',
  [122] = 'local_control',
  [123] = 'all_notes_off',
  [124] = 'omni_mode_off',
  [125] = 'omni_mode_on',
  [126] = 'mono_mode_on',
  [127] = 'poly_mode_on',
}

--- Registered parameter enumeration.
-- Maps registered parameter names to 14-bit numbers for `rpn_events`.
-- @table registered_parameter
registered_parameter = llx.enum 'registered_parameter' {
  [0] = 'pitch_bend_range',
  [1] = 'channel_fine_tuning',
  [2] = 'channel_coarse_tuning',
  [3] = 'tuning_program_change',
  [4] = 'tuning_bank_select',
  [5] = 'modulation_depth_range',
  -- For channel 0 or 15, the master channel of an MPE zone. The high half of
  -- the value is the number of member channels, or 0 to turn the zone off.
  [6] = 'mpe_configuration',
}

--- Build control changes from pairs of controller number and value.
-- Only the first has a delta time.
-- @local
local function _controller_events(time_delta, channel, pairs_list)
  local events = llx.List{}
  for _, pair in ipairs(pairs_list) do
    table.insert(events, event.ControllerChangeEvent(
      time_delta, channel, pair[1], pair[2]))
    time_delta = 0
  end
  return events
end

--- Check the arguments of `rpn_events` and `nrpn_events`.
-- @local
local function _check_parameter(time_delta, channel, parameter, value)
  arguments.check_at(4, validation.validate_time_delta(time_delta))
  arguments.check_at(4, validation.validate_channel(channel))
  arguments.check_at(4, validation.validate_14bit(
    arguments.enum_value(parameter), 'Parameter number'))
  arguments.check_at(4, validation.validate_14bit(value, 'Parameter value'))
end

--- Build the events that set a parameter, then deselect it.
-- @local
local function _parameter_events(
    time_delta, channel, msb, lsb, parameter, value)
  parameter = arguments.enum_value(parameter)
  return _controller_events(time_delta, channel, {
    {msb, rshift(parameter, 7)},
    {lsb, band(parameter, 0x7F)},
    {controller.data_entry, rshift(value, 7)},
    {controller.data_entry_lsb, band(value, 0x7F)},
    -- The null parameter, so later data entry has no effect
    {controller.rpn_msb, 0x7F},
    {controller.rpn_lsb, 0x7F},
  })
end

--- Build the events that set a registered parameter (RPN).
-- The parameter is deselected afterwards.
-- @param time_delta number Delta time of the first event in ticks
-- @param channel number MIDI channel (0-15)
-- @param parameter number|table 14-bit parameter number, or a member of
--   `registered_parameter`
-- @param value number 14-bit value (0-16383)
-- @return List ControllerChangeEvents to add to a track
function rpn_events(time_delta, channel, parameter, value)
  _check_parameter(time_delta, channel, parameter, value)
  return _parameter_events(time_delta, channel,
    controller.rpn_msb, controller.rpn_lsb, parameter, value)
end

--- Build the events that set a non-registered parameter (NRPN).
-- The parameter is deselected afterwards.
-- @param time_delta number Delta time of the first event in ticks
-- @param channel number MIDI channel (0-15)
-- @param parameter number 14-bit parameter number, defined by the device
-- @param value number 14-bit value (0-16383)
-- @return List ControllerChangeEvents to add to a track
function nrpn_events(time_delta, channel, parameter, value)
  _check_parameter(time_delta, channel, parameter, value)
  return _parameter_events(time_delta, channel,
    controller.nrpn_msb, controller.nrpn_lsb, parameter, value)
end

--- Build the events that set a controller to a 14-bit value.
-- @param time_delta number Delta time of the first event in ticks
-- @param channel number MIDI channel (0-15)
-- @param number number|table Controller number (0-31), or a member of
--   `controller` in that range
-- @param value number 14-bit value (0-16383)
-- @return List Two ControllerChangeEvents to add to a track
function controller_14bit_events(time_delta, channel, number, value)
  number = arguments.enum_value(number)
  arguments.check(validation.validate_time_delta(time_delta))
  arguments.check(validation.validate_channel(channel))
  arguments.check(validation.validate_controller(number))
  arguments.check(number < 32, 'Only controllers 0-31 have 14-bit values')
  arguments.check(validation.validate_14bit(value, 'Controller value'))
  return _controller_events(time_delta, channel, {
    {number, rshift(value, 7)},
    {number + 32, band(value, 0x7F)},
  })
end

--- Iterate over the events of a track with their ticks and MIDI ports.
-- @local
local function _events_with_ports(track)
  local next_event = track:absolute_events()
  local port = 0
  return function()
    local tick, current = next_event()
    if not tick then return nil end
    if current.class == event.PortChannelPrefixEvent then
      port = current:get_port() or port
    end
    return tick, current, port
  end
end

--- Read the registered and non-registered parameters a track sets.
-- The counterpart of `rpn_events` and `nrpn_events`. The two halves of a
-- value sent at the same tick, high one first, make one change; otherwise
-- each makes its own. A high half on its own sets the low half to 0. Data
-- increment and decrement step the value by 1, and are left out if the
-- track has not set the parameter before. After a message that resets most
-- devices (see `sysex.is_reset`), no parameter is selected and none is set
-- on its MIDI port until the track does so again.
-- @param track Track The track to read
-- @return List Tables by tick, with the fields `tick`, `port` (0 unless
--   the track has MIDI Port events), `channel`, `is_registered` (false for
--   an NRPN), `parameter` and `value` (both 14-bit)
function parameter_changes(track)
  arguments.check(arguments.is_track(track), 'Track expected')
  local changes = llx.List{}
  local state = playback_state.new_parameter_state()
  local pending = {}  -- by address, changes that lack their low half
  for tick, current, port in _events_with_ports(track) do
    local number = playback_state.controller_number(current)
    if number then
      local address = port * 16 + current.channel
      local change = state:advance(current, port)
      local previous = pending[address]
      if change then
        -- Without a high half, a reset has come after that of `previous`.
        if number == 38 and change.has_high
            and previous and previous.tick == tick
            and previous.parameter == change.parameter
            and previous.is_registered == change.is_registered then
          previous.value = change.value
          pending[address] = nil
        else
          local entry = {
            tick = tick,
            port = port,
            channel = current.channel,
            is_registered = change.is_registered,
            parameter = change.parameter,
            value = change.value,
          }
          table.insert(changes, entry)
          pending[address] = number == 6 and entry or nil
        end
      end
    elseif not current.channel and playback_state.resets_most(current) then
      state:forget(port)
    end
  end
  return changes
end

--- Read the changes of controllers 0-31 in a track as 14-bit values.
-- The counterpart of `controller_14bit_events`. The two halves of a value
-- sent at the same tick, high one first, make one change; otherwise each
-- makes its own. A high half on its own sets the low half to 0, so a
-- controller used with 7 bits gives multiples of 128. Data entry is left
-- out; see `parameter_changes`.
-- @param track Track The track to read
-- @return List Tables by tick, with the fields `tick`, `port` (0 unless
--   the track has MIDI Port events), `channel`, `controller` (0-31) and
--   `value` (14-bit)
function controller_14bit_changes(track)
  arguments.check(arguments.is_track(track), 'Track expected')
  local changes = llx.List{}
  local values, pending = {}, {}
  for tick, current, port in _events_with_ports(track) do
    local number = playback_state.controller_number(current)
    if number and number < 64 and number % 32 ~= 6 then
      local is_high = number < 32
      number = number % 32
      local key = (port * 16 + current.channel) * 32 + number
      local value = current.value * 128
      if not is_high then
        local old = values[key] or 0
        value = old - old % 128 + current.value
      end
      values[key] = value
      local previous = pending[key]
      if not is_high and previous and previous.tick == tick then
        previous.value = value
        pending[key] = nil
      else
        local entry = {
          tick = tick,
          port = port,
          channel = current.channel,
          controller = number,
          value = value,
        }
        table.insert(changes, entry)
        pending[key] = is_high and entry or nil
      end
    end
  end
  return changes
end

return _M
