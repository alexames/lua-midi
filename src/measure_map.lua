--- MIDI Measure Map Module.
-- Converts between ticks and positions in measures and beats, following
-- time signature changes.
--
-- @module lua-midi.measure_map
-- @copyright 2026 Alexander Ames
-- @license MIT
-- @usage
-- local map = song:get_measure_map()
-- local measure, beat, offset = map:tick_to_position(2000)
-- print(measure, beat, offset)
-- print(map:position_to_tick(5, 3))  -- measure 5, beat 3

local llx = require 'llx'
local arguments = require 'lua-midi.arguments'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class

--- Turn a whole number into an integer on Lua versions that have them.
-- @local
local function _whole(value)
  local floor = math.floor(value)
  return floor == value and floor or value
end

--- Measures over the course of a sequence.
-- Measures and beats count from 1. A beat is the note value the denominator
-- of the time signature names, such as an eighth note in 6/8. A time
-- signature starts a new measure, even if the one before is incomplete.
-- @type MeasureMap
-- @field changes table Array of {tick=, measure=, numerator=, denominator=},
--   by tick, the first of them at tick 0
MeasureMap = class 'MeasureMap' {
  --- Create a new MeasureMap.
  -- @function MeasureMap:__init
  -- @param ticks number Ticks per quarter note
  -- @param signatures EventMap Time signatures, as given by
  --   `MidiFile:get_time_signature_map`
  __init = function(self, ticks, signatures)
    validation.assert_ticks(ticks)
    self.changes = {}
    for _, change in ipairs(signatures.changes) do
      local signature = change.event
      -- Values of 0 make no sense, but occur in files.
      local numerator = math.max(signature.numerator, 1)
      local thirty_seconds = signature.thirty_seconds_per_quarter
      if thirty_seconds == 0 then thirty_seconds = 8 end

      local measure = 1
      local last = self.changes[#self.changes]
      if last then
        -- Whole numbers, so that nothing is lost to rounding
        local parts = (change.tick - last.tick) * last._parts_per_tick
        measure = last.measure
          + math.ceil(parts / (last._parts_per_beat * last.numerator))
      end
      table.insert(self.changes, {
        tick = change.tick,
        measure = _whole(measure),
        numerator = numerator,
        denominator = signature.denominator,
        -- A beat may not be a whole number of ticks, so ticks are divided
        -- into parts of which both have a whole number.
        _parts_per_tick = signature.denominator * thirty_seconds,
        _parts_per_beat = ticks * 32,
      })
    end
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

  --- Convert an absolute tick to a position.
  -- @function MeasureMap:tick_to_position
  -- @param tick number Absolute tick
  -- @return number Measure, from 1
  -- @return number Beat of the measure, from 1
  -- @return number Ticks since the beat, a fraction if the beat does not
  --   fall on a tick
  tick_to_position = function(self, tick)
    arguments.check(
      type(tick) == 'number' and tick >= 0 and tick < math.huge,
      'Tick must be a number from 0')
    local change = self:_find('tick', tick)
    local parts = (tick - change.tick) * change._parts_per_tick
    local beats = math.floor(parts / change._parts_per_beat)
    local rest = parts - beats * change._parts_per_beat
    return _whole(change.measure + math.floor(beats / change.numerator)),
      _whole(beats % change.numerator + 1),
      _whole(rest / change._parts_per_tick)
  end,

  --- Convert a position to an absolute tick.
  -- The counterpart of `tick_to_position`. In a measure that is cut short by
  -- a time signature, a position past its end gives the tick it would have
  -- without the cut.
  -- @function MeasureMap:position_to_tick
  -- @param measure number Measure, from 1
  -- @param beat number Beat, from 1 to the numerator of the time signature
  --   (default 1)
  -- @param offset number Ticks to add, from 0 (default 0)
  -- @return number Absolute tick, a fraction if the position does not fall
  --   on a tick
  position_to_tick = function(self, measure, beat, offset)
    beat, offset = beat or 1, offset or 0
    arguments.check(
      type(measure) == 'number' and measure >= 1 and measure % 1 == 0,
      'Measure must be a whole number from 1')
    local change = self:_find('measure', measure)
    arguments.check(type(beat) == 'number' and beat >= 1 and beat % 1 == 0
      and beat <= change.numerator,
      'Beat must be a whole number from 1 to the beats of the measure')
    local beats = (measure - change.measure) * change.numerator + beat - 1
    arguments.check(
      type(offset) == 'number' and offset >= 0 and offset < math.huge,
      'Offset must be a number from 0')
    -- An offset that tick_to_position gave for a whole tick is a whole
    -- number of parts, apart from rounding.
    local extra = offset * change._parts_per_tick
    local rounded = math.floor(extra + 0.5)
    if math.abs(extra - rounded) < 1e-4 then extra = rounded end
    local parts = beats * change._parts_per_beat + extra
    return _whole(change.tick + parts / change._parts_per_tick)
  end,
}

return _M
