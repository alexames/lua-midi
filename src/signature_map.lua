--- MIDI Signature Map Module.
-- Looks up time and key signatures at absolute ticks.
-- @module lua-midi.signature_map
-- @license MIT

local llx = require 'llx'
local event = require 'lua-midi.event'

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class

local default_time = {
  numerator = 4,
  denominator = 4,
  clocks_per_metronome_click = 24,
  thirty_seconds_per_quarter = 8,
}
local default_key = {sharps_flats = 0, is_minor = false}

local function add_change(changes, tick, signature)
  local order = #changes + 1
  changes[order] = {tick = tick, signature = signature, order = order}
end

local function by_tick(a, b)
  if a.tick ~= b.tick then return a.tick < b.tick end
  return a.order < b.order
end

local function signature_at(changes, tick, default)
  local low, high = 0, #changes
  while low < high do
    local middle = math.floor((low + high + 1) / 2)
    if changes[middle].tick <= tick then
      low = middle
    else
      high = middle - 1
    end
  end
  local signature = low == 0 and default or changes[low].signature
  local copy = {}
  for key, value in pairs(signature) do copy[key] = value end
  return copy
end

--- Time and key signatures over the course of a sequence.
-- @type SignatureMap
SignatureMap = class 'SignatureMap' {
  --- Record signatures from an array of simultaneous tracks.
  -- At the same tick, the last event of each type in track and event
  -- order takes effect. Later edits to the tracks do not affect this map.
  -- @function SignatureMap:__init
  -- @param tracks table Array of tracks
  __init = function(self, tracks)
    self._time = {}
    self._key = {}
    for _, track in ipairs(tracks) do
      for tick, change in track:absolute_events() do
        if change.class == event.TimeSignatureEvent then
          add_change(self._time, tick, change:get_time_signature())
        elseif change.class == event.KeySignatureEvent then
          add_change(self._key, tick, change:get_key_signature())
        end
      end
    end
    table.sort(self._time, by_tick)
    table.sort(self._key, by_tick)
  end,

  --- Get the time signature in effect at a tick, defaulting to 4/4.
  -- @function SignatureMap:get_time_signature
  -- @param tick number Absolute tick
  -- @return table A new table with the same fields as
  --   `TimeSignatureEvent:get_time_signature()`
  get_time_signature = function(self, tick)
    return signature_at(self._time, tick, default_time)
  end,

  --- Get the key signature in effect at a tick, defaulting to C major.
  -- @function SignatureMap:get_key_signature
  -- @param tick number Absolute tick
  -- @return table A new table with the same fields as
  --   `KeySignatureEvent:get_key_signature()`
  get_key_signature = function(self, tick)
    return signature_at(self._key, tick, default_key)
  end,
}

return _M
