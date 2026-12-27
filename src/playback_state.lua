--- MIDI Playback State Module.
-- Follows the settings that events leave in effect. Used by other modules;
-- not part of the public interface.
--
-- @module lua-midi.playback_state
-- @copyright 2026 Alexander Ames
-- @license MIT

local llx = require 'llx'
local compat = require 'llx.compat'
local midi_event = require 'lua-midi.event'
local sysex = require 'lua-midi.sysex'

local _ENV, _M = llx.environment.create_module_environment()

local band, rshift = compat.band, compat.rshift
local ControllerChangeEvent = midi_event.ControllerChangeEvent

local NULL_PARAMETER = 0x3FFF

-- Controllers that select a parameter: its kind, and which byte they hold
local SELECTORS = {
  [98] = {'nrpn', 'lsb'},
  [99] = {'nrpn', 'msb'},
  [100] = {'rpn', 'lsb'},
  [101] = {'rpn', 'msb'},
}
local SELECTOR_NUMBERS = {
  rpn = {msb = 101, lsb = 100},
  nrpn = {msb = 99, lsb = 98},
}

--- Get the number of the controller an event changes.
-- @return number|nil Controller number, or nil for other events
function controller_number(event)
  if event.class ~= ControllerChangeEvent then return nil end
  local number = event.controller_number
  return type(number) == 'table' and llx.tointeger(number) or number
end

-- Device numbers that most devices respond to: all, and the default one
local IS_COMMON_NUMBER = {[0x7F] = true, [0x10] = true}

--- Whether an event is a message that resets most devices.
-- One for another device number only resets a device that was given it.
-- @return boolean True if it is such a message; see `sysex.is_reset`
function resets_most(event)
  return sysex.is_reset(event)
    and (not event.data or IS_COMMON_NUMBER[event.data[2]] ~= nil)
end

--- Follow the parameter that data entry applies to on every channel.
-- @return table State with a method `advance(event, port)`, which returns
--   {is_registered=, parameter=, value=, has_high=} if the event sets a
--   parameter, where `has_high` tells whether the high byte of the value is
--   known; `selection(address)`, which returns the kind of the selected one,
--   'rpn', 'nrpn' or nil, and a table with the number of either kind: the
--   bytes `msb` and `lsb`, as far as they were sent since the last Reset All
--   Controllers; and `forget(port)`, for when the device is reset. An address
--   is port * 16 + channel.
function new_parameter_state()
  local channels = {}

  local function get(address)
    local channel = channels[address]
    if not channel then
      channel = {
        rpn = {}, nrpn = {},
        values = {rpn = {}, nrpn = {}}, has_high = {rpn = {}, nrpn = {}},
      }
      channels[address] = channel
    end
    return channel
  end

  return {
    selection = function(_, address)
      local channel = get(address)
      return channel.selected, {rpn = channel.rpn, nrpn = channel.nrpn}
    end,

    advance = function(_, event, port)
      local number = controller_number(event)
      if not number then return nil end
      local channel = get(port * 16 + event.channel)
      local selector = SELECTORS[number]
      if selector then
        channel.selected = selector[1]
        channel[selector[1]][selector[2]] = event.value
        return nil
      elseif number == 121 then  -- Reset All Controllers deselects
        channel.selected, channel.rpn, channel.nrpn = nil, {}, {}
        return nil
      elseif number ~= 6 and number ~= 38
          and number ~= 96 and number ~= 97 then
        return nil
      end

      local kind = channel.selected
      local bytes = channel[kind]
      if not (bytes and bytes.msb and bytes.lsb) then return nil end
      local parameter = bytes.msb * 128 + bytes.lsb
      if parameter == NULL_PARAMETER then return nil end

      local values = channel.values[kind]
      local value = values[parameter]
      if number == 6 then
        value = event.value * 128  -- the high byte clears the low one
      elseif number == 38 then
        value = (value or 0) - (value or 0) % 128 + event.value
      elseif not value then
        return nil  -- a step from an unknown value
      elseif number == 96 then
        value = math.min(value + 1, 0x3FFF)
      else
        value = math.max(value - 1, 0)
      end
      values[parameter] = value
      local has_high = channel.has_high[kind]
      has_high[parameter] = has_high[parameter] or number == 6
      return {
        is_registered = kind == 'rpn',
        parameter = parameter,
        value = value,
        has_high = has_high[parameter],
      }
    end,

    forget = function(_, port)
      for address = port * 16, port * 16 + 15 do channels[address] = nil end
    end,
  }
end

-- Settings shared by all tracks, by the class of the event
local SHARED = {
  [midi_event.SetTempoEvent] = 'tempo',
  [midi_event.TimeSignatureEvent] = 'time signature',
  [midi_event.KeySignatureEvent] = 'key signature',
}

-- Settings of a track
local NAMES = {
  [midi_event.SequenceNameEvent] = 'track name',
  [midi_event.TrackInstrumentNameEvent] = 'instrument name',
}

-- Settings of a channel other than controllers
local CHANNEL = {
  [midi_event.PitchWheelChangeEvent] = 'pitch bend',
  [midi_event.ChannelPressureChangeEvent] = 'pressure',
}

-- Controllers that share a setting, and those (false) that act once or are
-- followed as parameters instead
local CONTROLLERS = {
  [6] = false, [38] = false, [84] = false, [88] = false,
  [96] = false, [97] = false, [98] = false, [99] = false,
  [100] = false, [101] = false, [120] = false, [123] = false,
  [124] = 'omni', [125] = 'omni', [126] = 'mono', [127] = 'mono',
}

--- Find the events that restore the settings in effect at a tick.
-- @param entries table Array of {tick=, event=, port=, track=} in order. The
--   port is nil for meta events, which are not sent.
-- @param start number Tick; settings made at this tick are not included
-- @return table Array of {event=, port=, prefix=, track=} in the order to
--   send them. `track` is the track to send them in: for a channel, the
--   first one that uses it, since the order of its settings matters and
--   events at one tick are played in the order of the tracks.
function events_in_effect(entries, start)
  -- By the MIDI port of the channel they are for, or 'file' for those of
  -- meta events, and then by what is set
  local settings = {}
  local banks = {}
  local parameters = new_parameter_state()
  local parameter_entries = {}  -- by address, the last entry for parameters
  local channel_tracks = {}  -- by address, the first track using it

  local function get_settings(entry)
    local owner = entry.port or 'file'
    settings[owner] = settings[owner] or {}
    return settings[owner]
  end

  local function set(key, entry, order, events)
    get_settings(entry)[key] = {entry = entry, order = order, events = events}
  end

  local function controller_event(entry, number, value)
    return ControllerChangeEvent(0, entry.event.channel, number, value)
  end

  local function follow_channel_event(entry, order)
    local event = entry.event
    local address = entry.port * 16 + event.channel
    local suffix = '/' .. address
    local number = controller_number(event)
    local bank = banks[address] or {}
    banks[address] = bank

    if event.class == midi_event.ProgramChangeEvent then
      -- A bank applies from the next program change on, so a program goes
      -- with the bank selected before it, even if another one follows.
      local events = {}
      local high, low = bank[0], bank[32]
      if high and low and low.order < high.order then
        high, low = low, high
      end
      if high then table.insert(events, high.event) end
      if low then table.insert(events, low.event) end
      table.insert(events, event)
      set('program' .. suffix, entry, order, events)
      get_settings(entry)['controller 0' .. suffix] = nil
      get_settings(entry)['controller 32' .. suffix] = nil
    elseif CHANNEL[event.class] then
      set(CHANNEL[event.class] .. suffix, entry, order, {event})
    elseif number then
      if number == 0 or number == 32 then
        bank[number] = {event = event, order = order}
      end
      local setting = CONTROLLERS[number]
      if setting ~= false then
        set((setting or 'controller ' .. number) .. suffix,
          entry, order, {event})
      end

      local change = parameters:advance(event, entry.port)
      if change then
        local high, low = 99, 98
        if change.is_registered then high, low = 101, 100 end
        local key = 'parameter ' .. high .. ' ' .. change.parameter .. suffix
        local events = {
          controller_event(entry, high, rshift(change.parameter, 7)),
          controller_event(entry, low, band(change.parameter, 0x7F)),
        }
        -- A high byte that was never sent is not known. Only a step can make
        -- a value that needs one then.
        if change.has_high or change.value > 0x7F then
          table.insert(events,
            controller_event(entry, 6, rshift(change.value, 7)))
        end
        table.insert(events,
          controller_event(entry, 38, band(change.value, 0x7F)))
        set(key, entry, order, events)
      end
      if change or SELECTORS[number] then
        parameter_entries[address] = entry
      end
    end
  end

  --- Forget the settings of the channels of a port, as a reset undoes them.
  local function forget(port)
    settings[port] = nil
    for address = port * 16, port * 16 + 15 do banks[address] = nil end
    parameters:forget(port)
  end

  for order, entry in ipairs(entries) do
    if entry.tick > start then break end
    local class = entry.event.class
    if entry.event.channel then
      local address = entry.port * 16 + entry.event.channel
      channel_tracks[address] =
        math.min(channel_tracks[address] or entry.track, entry.track)
    end
    local key = SHARED[class]
    if NAMES[class] then
      -- With a channel prefix it names the instrument of that channel only.
      key = NAMES[class] .. '/' .. entry.track .. '/' .. (entry.prefix or '')
    end
    if not entry.event.channel and resets_most(entry.event) then
      -- One at the start may come before the settings are sent again.
      forget(entry.port)
    elseif entry.tick == start then
      if key then get_settings(entry)[key] = nil end  -- replaced right away
    elseif SHARED[class] then
      set(key, entry, order, {entry.event})
    elseif NAMES[class] then
      -- A track is called by the first of its names at a tick, which others
      -- only add to. A later one is that of the next song in a joined file.
      local before = get_settings(entry)[key]
      if class ~= midi_event.SequenceNameEvent
          or not before or before.entry.tick < entry.tick then
        -- Names go first, so that the settings of channels end the prefix.
        set(key, entry, order - #entries, {entry.event})
      end
    elseif entry.event.channel then
      follow_channel_event(entry, order)
    end
  end

  -- Setting parameters selects them, so send the numbers again that were
  -- sent last, those of the kind that is selected at the end. There are none
  -- after Reset All Controllers, which is repeated too.
  for address, entry in pairs(parameter_entries) do
    local selected, sent = parameters:selection(address)
    local events = {}
    for _, kind in ipairs(
        selected == 'rpn' and {'nrpn', 'rpn'} or {'rpn', 'nrpn'}) do
      for _, byte in ipairs{'msb', 'lsb'} do
        if sent[kind][byte] then
          table.insert(events, controller_event(
            entry, SELECTOR_NUMBERS[kind][byte], sent[kind][byte]))
        end
      end
    end
    set('selection/' .. address, entry, #entries + 1 + address, events)
  end

  local ordered = {}
  for _, group in pairs(settings) do
    for _, setting in pairs(group) do table.insert(ordered, setting) end
  end
  table.sort(ordered, function(a, b) return a.order < b.order end)
  local result = {}
  for _, setting in ipairs(ordered) do
    local entry = setting.entry
    local track = entry.track
    if entry.event.channel then
      track = channel_tracks[entry.port * 16 + entry.event.channel]
    end
    for _, event in ipairs(setting.events) do
      table.insert(result, {
        event = event,
        port = entry.port,
        prefix = entry.prefix,
        track = track,
      })
    end
  end
  return result
end

return _M
