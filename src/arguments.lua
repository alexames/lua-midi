--- MIDI Arguments Module.
-- Checks the arguments of methods. Used by other modules; not part of the
-- public interface.
--
-- An error is raised where the method was called, so the method has to call
-- these functions itself, not from within another function. Many methods of
-- `Track` have a counterpart in `MidiFile`, which checks its arguments with
-- the same function before it goes through its tracks.
--
-- @module lua-midi.arguments
-- @copyright 2026 Alexander Ames
-- @license MIT

local llx = require 'llx'
local compat = require 'llx.compat'

local error, math, tostring, type = error, math, tostring, type

local _ENV, _M = llx.environment.create_module_environment()

local function _is_whole_from(value, min)
  return type(value) == 'number' and value >= min and value < math.huge
    and value % 1 == 0
end

--- Raise an error where the calling method was called if a check failed.
-- @param is_valid any What was checked
-- @param message string The error message
-- @param level number Level at which to raise the error (default 3)
function check(is_valid, message, level)
  if not is_valid then error(message, level or 3) end
end

--- Check a whole, non-negative number of ticks.
-- @param ticks any The value
-- @param name string What it is, for the error message
-- @param level number Level at which to raise the error (default 3)
function check_ticks(ticks, name, level)
  if not _is_whole_from(ticks, 0) then
    error(compat.format('%s must be a whole number of ticks from 0, got %s',
      name, tostring(ticks)), level or 3)
  end
end

--- Check an array of objects of a class.
-- One of the objects itself is a table without elements, so it would pass
-- for an empty array.
-- @param array any The value
-- @param name string What it is, for the error message
-- @param class table The class of the objects
function check_array(array, name, class)
  if type(array) ~= 'table' or class:__isinstance(array) then
    error(name .. ' must be an array', 3)
  end
end

--- Check something that has to be called.
-- Objects are taken to be callable.
-- @param value any The value
-- @param name string What it is, for the error message
function check_function(value, name)
  local kind = type(value)
  if kind ~= 'function' and kind ~= 'table' and kind ~= 'userdata' then
    error(compat.format('%s must be a function, got %s', name, kind), 3)
  end
end

local function _is_options(options)
  return options == nil or type(options) == 'table'
end

--- Check the arguments of `loop`.
function check_loop(count)
  check(_is_whole_from(count, 1), 'Count must be a whole number from 1', 4)
end

--- Check the arguments of `scale_ticks`.
function check_scale(factor)
  check(type(factor) == 'number' and factor > 0 and factor < math.huge,
    'Factor must be a positive number', 4)
end

--- Check the arguments of `quantize`.
function check_quantize(grid, options)
  check(_is_whole_from(grid, 1),
    'Grid must be a positive whole number of ticks', 4)
  check(_is_options(options), 'Options must be a table', 4)
  local strength = options and options.strength or 1
  check(type(strength) == 'number' and strength >= 0 and strength <= 1,
    'Strength must be 0-1', 4)
end

--- Check the arguments of `slice`.
function check_slice(start, finish, options)
  check(_is_whole_from(start, 0), 'Start must be a tick', 4)
  check(finish == nil or _is_whole_from(finish, start),
    'Finish must be a tick that is not before the start', 4)
  check(_is_options(options), 'Options must be a table', 4)
  local notes = options and options.notes or 'cut'
  check(notes == 'cut' or notes == 'drop',
    "The notes option must be 'cut' or 'drop'", 4)
end

--- Check the arguments of `transpose`.
function check_transpose(semitones, options)
  check(type(semitones) == 'number' and semitones % 1 == 0
    and semitones >= -0xFFFF and semitones <= 0xFFFF,
    'Semitones must be a whole number within 65535', 4)
  check(_is_options(options), 'Options must be a table', 4)
  local out_of_range = options and options.out_of_range or 'error'
  check(out_of_range == 'error' or out_of_range == 'octave'
    or out_of_range == 'clamp' or out_of_range == 'drop',
    "out_of_range must be 'error', 'octave', 'clamp' or 'drop'", 4)
end

return _M
