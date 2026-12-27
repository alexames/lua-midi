--- MIDI Pitch Names Module.
-- Converts between note numbers and names such as `C#4`, and between key
-- signatures and names such as `Bb major`.
--
-- @module lua-midi.pitch
-- @copyright 2026 Alexander Ames
-- @license MIT
-- @usage
-- local midi = require 'lua-midi'
-- print(midi.note_name(61))                   -- C#4
-- print(midi.note_name(61, {flats = true}))   -- Db4
-- print(midi.note_number('Db4'))              -- 61
-- print(midi.key_name(-3, true))              -- C minor
--
-- local event = midi.event.KeySignatureEvent(0, midi.parse_key('F# minor'))

local llx = require 'llx'
local compat = require 'llx.compat'
local arguments = require 'lua-midi.arguments'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()

local SHARP_NAMES = {[0] =
  'C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'}
local FLAT_NAMES = {[0] =
  'C', 'Db', 'D', 'Eb', 'E', 'F', 'Gb', 'G', 'Ab', 'A', 'Bb', 'B'}
local SEMITONES = {C = 0, D = 2, E = 4, F = 5, G = 7, A = 9, B = 11}

-- Names in the order of the circle of fifths
local FIFTHS = {
  'Fb', 'Cb', 'Gb', 'Db', 'Ab', 'Eb', 'Bb', 'F', 'C', 'G', 'D', 'A', 'E',
  'B', 'F#', 'C#', 'G#', 'D#', 'A#',
}
local C_MAJOR, A_MINOR = 9, 12  -- where the keys without accidentals are

--- Get the octave that middle C is in.
-- @local
local function _middle_octave(options)
  local octave = options and options.middle_c_octave or 4
  arguments.check(type(octave) == 'number' and octave % 1 == 0,
    'The octave of middle C must be a whole number', 4)
  return math.floor(octave)  -- an integer where Lua has them
end

--- Get the name of a note.
-- @param note_number number|table Note number (0-127), or an enum member
-- @param options table Optional settings: `flats`, true to write black keys
--   as flats rather than sharps, and `middle_c_octave`, the octave number of
--   note 60 (default 4; some manufacturers use 3 or 5)
-- @return string Name, such as `C#4`
function note_name(note_number, options)
  if type(note_number) == 'table' then
    note_number = llx.tointeger(note_number)
  end
  arguments.check(validation.validate_note(note_number))
  local names = options and options.flats and FLAT_NAMES or SHARP_NAMES
  local octave = math.floor(note_number / 12) - 5 + _middle_octave(options)
  return compat.format('%s%d', names[note_number % 12], octave)
end

--- Get the number of a note from its name.
-- @param name string A letter in either case, any number of `#` or `b`, and
--   the octave, such as `C4`, `eb3`, `F##5` or `C-1`
-- @param options table Optional settings: `middle_c_octave`, as for
--   `note_name`
-- @return number Note number (0-127)
-- @raise error if the name is not one of a note in that range
function note_number(name, options)
  arguments.check(type(name) == 'string', 'Note name must be a string')
  local letter, accidentals, octave = name:match('^([A-Ga-g])([#b]*)(%-?%d+)$')
  if not letter or accidentals:find('#') and accidentals:find('b') then
    error(compat.format('Invalid note name: %s', name), 2)
  end
  if #octave > 4 or #accidentals > 127 then  -- would overflow
    error(compat.format('Note %s is out of range', name), 2)
  end
  local shift = accidentals:find('b') and -#accidentals or #accidentals
  local number = SEMITONES[letter:upper()] + shift
    + (tonumber(octave) - _middle_octave(options) + 5) * 12
  if number < 0 or number > 127 then
    error(compat.format('Note %s is out of range', name), 2)
  end
  return number
end

--- Get the name of a key.
-- @param sharps_flats number Number of sharps (+) or flats (-), from -7 to +7
-- @param is_minor boolean True for a minor key (default false)
-- @return string Name, such as `Bb major`
function key_name(sharps_flats, is_minor)
  arguments.check(validation.validate_sharps_flats(sharps_flats))
  local first = is_minor and A_MINOR or C_MAJOR
  return FIFTHS[first + sharps_flats] .. (is_minor and ' minor' or ' major')
end

--- Get a key signature from the name of a key.
-- @param name string Name, such as `Bb major`, `F# minor` or `c minor`
-- @return table Table with sharps_flats and is_minor, as `KeySignatureEvent`
--   takes it
-- @raise error if there is no key signature of that name
function parse_key(name)
  arguments.check(type(name) == 'string', 'Key name must be a string')
  local letter, accidental, mode = name:match('^(%a)([#b]?) (%a+)$')
  mode = mode and mode:lower()
  if mode == 'major' or mode == 'minor' then
    local tonic = letter:upper() .. accidental
    local first = mode == 'minor' and A_MINOR or C_MAJOR
    for sharps_flats = -7, 7 do
      if FIFTHS[first + sharps_flats] == tonic then
        return {sharps_flats = sharps_flats, is_minor = mode == 'minor'}
      end
    end
  end
  error(compat.format('Invalid key name: %s', name), 2)
end

return _M
