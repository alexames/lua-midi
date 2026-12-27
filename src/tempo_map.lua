--- MIDI Tempo Map Module.
-- Converts between ticks and seconds, following tempo changes.
--
-- @module lua-midi.tempo_map
-- @copyright 2026 Alexander Ames
-- @license MIT
-- @usage
-- local map = song:get_tempo_map()
-- print(map:tick_to_seconds(960), map:get_bpm(960))

local llx = require 'llx'
local arguments = require 'lua-midi.arguments'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class

local DEFAULT_TEMPO = 500000  -- 120 BPM

--- Tempo over the course of a sequence.
-- With SMPTE time division ticks have a fixed length, so tempo changes do
-- not affect the conversions.
-- @type TempoMap
-- @field changes table Array of {tick=, tempo=, seconds=}, by tick, the
--   first of them at tick 0
TempoMap = class 'TempoMap' {
  --- Create a new TempoMap.
  -- @function TempoMap:__init
  -- @param ticks number|SmpteDivision Time division, as in `MidiFile.ticks`
  -- @param changes table Array of {tick=, tempo=}, tempo in microseconds
  --   per quarter note. Of several at one tick, the last one counts. The
  --   tempo is 120 BPM until the first.
  __init = function(self, ticks, changes)
    if type(ticks) ~= 'table' then
      validation.assert_ticks(ticks)
      self._ticks_per_quarter = ticks
    else
      -- The fields may have been assigned since they were checked.
      validation.assert_smpte_division(
        ticks.frame_rate, ticks.ticks_per_frame)
      -- 29.97 is the nominal name of 30000/1001 frames per second.
      local frame_rate = ticks.frame_rate == 29.97 and 30000 / 1001
        or ticks.frame_rate
      self._ticks_per_second = frame_rate * ticks.ticks_per_frame
    end

    local ordered = {}
    for i, change in ipairs(changes or {}) do
      validation.assert_tempo(change.tempo)
      assert(change.tick >= 0, 'Tempo change tick must not be negative')
      ordered[i] = {tick = change.tick, tempo = change.tempo, order = i}
    end
    table.sort(ordered, function(a, b)
      if a.tick ~= b.tick then return a.tick < b.tick end
      return a.order < b.order
    end)

    self.changes = {{tick = 0, tempo = DEFAULT_TEMPO, seconds = 0}}
    for _, change in ipairs(ordered) do
      local last = self.changes[#self.changes]
      if change.tick == last.tick then
        last.tempo = change.tempo
      else
        table.insert(self.changes, {
          tick = change.tick,
          tempo = change.tempo,
          seconds = last.seconds
            + (change.tick - last.tick) * self:_seconds_per_tick(last),
        })
      end
    end
  end,

  --- Length of a tick while a change is in effect.
  -- @local
  _seconds_per_tick = function(self, change)
    if self._ticks_per_second then return 1 / self._ticks_per_second end
    return change.tempo / (1000000 * self._ticks_per_quarter)
  end,

  --- Find the last change whose field is not above a value.
  -- @local
  _find = function(self, field, value)
    local low, high = 1, #self.changes
    while low < high do
      local middle = math.floor((low + high + 1) / 2)
      if self.changes[middle][field] <= value then
        low = middle
      else
        high = middle - 1
      end
    end
    return self.changes[low]
  end,

  --- Convert an absolute tick to seconds from the start.
  -- @function TempoMap:tick_to_seconds
  -- @param tick number Absolute tick
  -- @return number Time in seconds
  tick_to_seconds = function(self, tick)
    arguments.check(type(tick) == 'number', 'Tick must be a number')
    local change = self:_find('tick', tick)
    return change.seconds
      + (tick - change.tick) * self:_seconds_per_tick(change)
  end,

  --- Convert seconds from the start to an absolute tick.
  -- @function TempoMap:seconds_to_tick
  -- @param seconds number Time in seconds
  -- @return number Absolute tick, usually not a whole number
  seconds_to_tick = function(self, seconds)
    arguments.check(type(seconds) == 'number', 'Seconds must be a number')
    local change = self:_find('seconds', seconds)
    return change.tick
      + (seconds - change.seconds) / self:_seconds_per_tick(change)
  end,

  --- Get the tempo in effect at a tick.
  -- @function TempoMap:get_tempo
  -- @param tick number Absolute tick (default 0)
  -- @return number Microseconds per quarter note
  get_tempo = function(self, tick)
    tick = tick or 0
    arguments.check(type(tick) == 'number', 'Tick must be a number')
    return self:_find('tick', tick).tempo
  end,

  --- Get the tempo in effect at a tick in beats per minute.
  -- @function TempoMap:get_bpm
  -- @param tick number Absolute tick (default 0)
  -- @return number BPM
  get_bpm = function(self, tick)
    tick = tick or 0
    arguments.check(type(tick) == 'number', 'Tick must be a number')
    return 60000000 / self:get_tempo(tick)
  end,
}

return _M
