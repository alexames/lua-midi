--- MIDI Arguments Module.
-- Checks the arguments of functions and methods. Used by other modules; not
-- part of the public interface.
--
-- An error is raised where the function was called, so the function has to
-- call these checks itself, not from within another function. Many methods
-- of `Track` have a counterpart in `MidiFile`, which checks its arguments
-- with the same function before it goes through its tracks.
--
-- @module lua-midi.arguments
-- @copyright 2026 Alexander Ames
-- @license MIT

local llx = require 'llx'
local compat = require 'llx.compat'
local validation = require 'lua-midi.validation'

-- Names looked up in the module environment go through a function, which is
-- slow for those used on every event.
local error, ipairs, math, rawget, tostring, type =
  error, ipairs, math, rawget, tostring, type

local _ENV, _M = llx.environment.create_module_environment()

--- The longest gap between two events, which takes 4096 delta times. There
-- has to be one, or a huge number given by mistake would fill the memory.
MAX_GAP = 2 ^ 40

--- Raise an error at a level if a check failed.
-- @param level number The level, as for `error`: 2 for the function that
--   calls this one, 3 for where that one was called
-- @param is_valid any What was checked
-- @param message string The error message
function check_at(level, is_valid, message)
  if not is_valid then error(message, level) end
end

--- Raise an error where the calling function was called if a check failed.
-- @param is_valid any What was checked
-- @param message string The error message
function check(is_valid, message)
  if not is_valid then error(message, 3) end
end

--- Reduce an enum member, such as an instrument, to its number.
-- Any other value is returned unchanged for validation to judge.
function enum_value(value)
  if type(value) == 'table' then
    local to_integer = llx.getmetafield(value, '__tointeger')
    if to_integer then return to_integer(value) end
  end
  return value
end

--- Describe a wrong value for an error message.
-- An object is described by the name of its class, as the text of a track
-- would list all of its events.
local function _describe(value)
  if type(value) == 'number' then return tostring(value) end
  local name = llx.getmetafield(value, '__name')
  return type(name) == 'string' and name or type(value)
end

local function _is_whole_from(value, min)
  return type(value) == 'number' and value >= min and value < math.huge
    and value % 1 == 0
end

local function _is_options(options)
  return not options or type(options) == 'table'
end

-- Fields by which to tell a track, a file, an event, a note and an entry of
-- `from_absolute` that are given without an array around them
local OBJECT_FIELDS = {'events', 'tracks', 'time_delta', 'note_number', 'event'}

--- Whether a value is an array.
-- An empty one can have fields too, but not those of an object that belongs
-- in an array.
function is_array(value)
  if type(value) ~= 'table' then return false end
  if value[1] ~= nil then return true end
  for _, field in ipairs(OBJECT_FIELDS) do
    if rawget(value, field) ~= nil then return false end
  end
  return true
end

--- Validate an array.
-- @param value any The value
-- @param name string What it is, for the error message
-- @return boolean True if valid, false otherwise
-- @return string|nil Error message if invalid
function validate_array(value, name)
  if is_array(value) then return true end
  return false,
    compat.format('%s must be an array, got %s', name, _describe(value))
end

--- Whether a value is an event.
function is_event(value)
  return type(value) == 'table' and value.time_delta ~= nil
end

--- Whether a value is a track.
function is_track(value)
  return type(value) == 'table' and value.events ~= nil
end

--- Check an array of objects, which all have a certain field.
-- @local
local function _check_array(array, name, element, field)
  check_at(5, validate_array(array, name))
  for i, value in ipairs(array) do
    if type(value) ~= 'table' or value[field] == nil then
      error(compat.format(
        'Element %d of %s must be %s', i, name:lower(), element), 4)
    end
  end
end

--- Check an array of tracks.
function check_tracks(tracks)
  _check_array(tracks, 'Tracks', 'a track', 'events')
end

--- Check an array of files.
function check_files(files)
  _check_array(files, 'Files', 'a MIDI file', 'tracks')
end

--- Check a whole number of ticks from 0 to `MAX_GAP`.
-- @param ticks any The value
-- @param name string What it is, for the error message
-- @param level number Level at which to raise the error (default 3)
function check_ticks(ticks, name, level)
  if not _is_whole_from(ticks, 0) then
    error(compat.format('%s must be a whole number of ticks from 0, got %s',
      name, _describe(ticks)), level or 3)
  elseif ticks > MAX_GAP then
    error(compat.format('%s must be at most 2^40, got %s',
      name, _describe(ticks)), level or 3)
  end
end

--- Check something that has to be called.
-- @param value any The value
-- @param name string What it is, for the error message
function check_function(value, name)
  if not llx.is_callable(value) then
    error(compat.format(
      '%s must be a function, got %s', name, _describe(value)), 3)
  end
end

--- Check a note that is to be written.
-- @param note Note The note
-- @param level number Level at which to raise the error
function check_note(note, level)
  check_ticks(note.start, 'Note start', level + 1)
  check_ticks(note.duration, 'Note duration', level + 1)
  check_at(level + 1, note.velocity ~= 0,  -- which would make a note off
    'The velocity of a note must be 1-127, got 0')
  check_at(level + 1, validation.validate_velocity(note.velocity))
  check_at(level + 1, validation.validate_channel(note.channel))
  check_at(level + 1, validation.validate_note(enum_value(note.note_number)))
  check_at(level + 1, validation.validate_7bit(
    note.release_velocity or 0, 'Release velocity'))
  check_at(level + 1, validation.validate_8bit(note.port or 0, 'Port'))
end

--- Check the arguments of `from_notes`.
function check_notes(notes)
  _check_array(notes, 'Notes', 'a note', 'start')
  for _, note in ipairs(notes) do check_note(note, 4) end
end

--- Check the arguments of `from_absolute`.
function check_entries(entries)
  check_at(4, validate_array(entries, 'Entries'))
  for i, entry in ipairs(entries) do
    if type(entry) ~= 'table' or not is_event(entry.event) then
      error(compat.format(
        'Element %d of entries must have a tick and an event', i), 3)
    end
    -- Only the gaps between them are limited; see `Track.from_absolute`.
    if not _is_whole_from(entry.tick, 0) then
      check_ticks(entry.tick, 'Tick', 4)
    end
  end
end

--- Check the arguments of `insert`.
function check_insert(tick, events)
  check_ticks(tick, 'Tick', 4)
  local is_valid = is_event(events) or is_track(events)
  if not is_valid and is_array(events) then
    is_valid = true
    for _, event in ipairs(events) do
      is_valid = is_valid and is_event(event)
    end
  end
  check_at(4, is_valid,
    'Events must be an event, an array of events or a track')
end

--- Check the arguments of `loop`.
function check_loop(count)
  check_at(4, _is_whole_from(count, 1), 'Count must be a whole number from 1')
end

--- Check the arguments of `scale_ticks`.
function check_scale(factor)
  check_at(4, type(factor) == 'number' and factor > 0 and factor < math.huge,
    'Factor must be a positive number')
end

--- Check the arguments of `quantize`.
function check_quantize(grid, options)
  check_at(4, _is_whole_from(grid, 1),
    'Grid must be a positive whole number of ticks')
  check_ticks(grid, 'Grid', 4)
  check_at(4, _is_options(options), 'Options must be a table')
  local strength = options and options.strength or 1
  check_at(4, type(strength) == 'number' and strength >= 0 and strength <= 1,
    'Strength must be 0-1')
end

--- Check the arguments of `slice`.
function check_slice(start, finish, options)
  check_at(4, _is_whole_from(start, 0), 'Start must be a tick')
  check_at(4, finish == nil or _is_whole_from(finish, start),
    'Finish must be a tick that is not before the start')
  check_at(4, _is_options(options), 'Options must be a table')
  local notes = options and options.notes or 'cut'
  check_at(4, notes == 'cut' or notes == 'drop',
    "The notes option must be 'cut' or 'drop'")
end

--- Check the arguments of `transpose`.
function check_transpose(semitones, options)
  check_at(4, type(semitones) == 'number' and semitones % 1 == 0
    and semitones >= -0xFFFF and semitones <= 0xFFFF,
    'Semitones must be a whole number within 65535')
  check_at(4, _is_options(options), 'Options must be a table')
  local out_of_range = options and options.out_of_range or 'error'
  check_at(4, out_of_range == 'error' or out_of_range == 'octave'
    or out_of_range == 'clamp' or out_of_range == 'drop',
    "out_of_range must be 'error', 'octave', 'clamp' or 'drop'")
end

--- Check the options for names of notes.
function check_pitch_options(options)
  check_at(4, _is_options(options), 'Options must be a table')
  local octave = options and options.middle_c_octave or 4
  check_at(4, type(octave) == 'number' and octave % 1 == 0,
    'The octave of middle C must be a whole number')
end

return _M
