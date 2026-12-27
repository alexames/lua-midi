--- MIDI Event Map Module.
-- Finds the event of one kind, such as the time signature, that is in
-- effect at a tick.
--
-- @module lua-midi.event_map
-- @copyright 2026 Alexander Ames
-- @license MIT
-- @usage
-- local signatures = song:get_time_signature_map()
-- local signature = signatures:get(960)
-- print(signature.numerator, signature.denominator)
--
-- for _, change in ipairs(signatures.changes) do
--   print(change.tick, change.event)
-- end

local llx = require 'llx'
local arguments = require 'lua-midi.arguments'

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class

--- The events of one kind over the course of a sequence.
-- @type EventMap
-- @field changes table Array of {tick=, event=}, by tick, the first of them
--   at tick 0. The delta time of the events is 0.
EventMap = class 'EventMap' {
  --- Create a new EventMap.
  -- @function EventMap:__init
  -- @param default TimedEvent Event in effect until the first change
  -- @param tracks table Array of tracks that play together. Events of the
  --   class of the default are used; of several at one tick, the last one
  --   counts. They are cloned, so the map does not follow later changes.
  __init = function(self, default, tracks)
    local by_tick = {[0] = default}
    for _, track in ipairs(tracks) do
      for tick, event in track:absolute_events() do
        if event.class == default.class then by_tick[tick] = event end
      end
    end

    self.changes = {}
    for tick, event in pairs(by_tick) do
      event = event:clone()
      event.time_delta = 0
      table.insert(self.changes, {tick = tick, event = event})
    end
    table.sort(self.changes, function(a, b) return a.tick < b.tick end)
  end,

  --- Get the event in effect at a tick.
  -- @function EventMap:get
  -- @param tick number Absolute tick (default 0)
  -- @return TimedEvent The event, which belongs to the map; clone it before
  --   changing it or adding it to a track
  get = function(self, tick)
    tick = tick or 0
    arguments.check(type(tick) == 'number', 'Tick must be a number')
    local low, high = 1, #self.changes
    while low < high do
      local middle = math.floor((low + high + 1) / 2)
      if self.changes[middle].tick <= tick then
        low = middle
      else
        high = middle - 1
      end
    end
    return self.changes[low].event
  end,
}

return _M
