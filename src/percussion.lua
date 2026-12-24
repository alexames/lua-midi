--- MIDI Percussion Module.
-- Defines the General MIDI (GM) percussion note numbers as an enumeration.
-- These correspond to the standard GM percussion map on MIDI channel 10
-- (note numbers 27-87).
--
-- @module lua-midi.percussion
-- @copyright 2024 Alexander Ames
-- @license MIT
-- @usage
-- local midi = require 'lua-midi'
--
-- -- Use percussion names
-- local kick = midi.percussion.bass_drum_1
-- local snare = midi.percussion.acoustic_snare
-- local hat = midi.percussion.closed_hi_hat
--
-- -- Use in note events on channel 9 (0-indexed)
-- local event = midi.event.NoteBeginEvent(
--   0, 9, midi.percussion.acoustic_snare, 100)

local llx = require 'llx'

local _ENV, _M = llx.environment.create_module_environment()

--- General MIDI percussion enumeration.
-- Maps percussion instrument names to MIDI note numbers (27-87).
-- @table percussion
percussion = llx.enum 'percussion' {
  -- 27-34: Miscellaneous
  [27] = 'high_q',
  [28] = 'slap',
  [29] = 'scratch_push',
  [30] = 'scratch_pull',
  [31] = 'sticks',
  [32] = 'square_click',
  [33] = 'metronome_click',
  [34] = 'metronome_bell',

  -- 35-40: Kick and Snare
  [35] = 'acoustic_bass_drum',
  [36] = 'bass_drum_1',
  [37] = 'side_stick',
  [38] = 'acoustic_snare',
  [39] = 'hand_clap',
  [40] = 'electric_snare',

  -- 41-46: Toms and Hi-Hat
  [41] = 'low_floor_tom',
  [42] = 'closed_hi_hat',
  [43] = 'high_floor_tom',
  [44] = 'pedal_hi_hat',
  [45] = 'low_tom',
  [46] = 'open_hi_hat',

  -- 47-51: Toms and Cymbals
  [47] = 'low_mid_tom',
  [48] = 'hi_mid_tom',
  [49] = 'crash_cymbal_1',
  [50] = 'high_tom',
  [51] = 'ride_cymbal_1',

  -- 52-56: Cymbals
  [52] = 'chinese_cymbal',
  [53] = 'ride_bell',
  [54] = 'tambourine',
  [55] = 'splash_cymbal',
  [56] = 'cowbell',

  -- 57-59: Cymbals and Vibraslap
  [57] = 'crash_cymbal_2',
  [58] = 'vibraslap',
  [59] = 'ride_cymbal_2',

  -- 60-64: Bongo and Conga
  [60] = 'hi_bongo',
  [61] = 'low_bongo',
  [62] = 'mute_hi_conga',
  [63] = 'open_hi_conga',
  [64] = 'low_conga',

  -- 65-69: Timbale and Agogo
  [65] = 'high_timbale',
  [66] = 'low_timbale',
  [67] = 'high_agogo',
  [68] = 'low_agogo',
  [69] = 'cabasa',

  -- 70-74: Maracas and Whistle
  [70] = 'maracas',
  [71] = 'short_whistle',
  [72] = 'long_whistle',
  [73] = 'short_guiro',
  [74] = 'long_guiro',

  -- 75-79: Claves and Woodblock
  [75] = 'claves',
  [76] = 'hi_wood_block',
  [77] = 'low_wood_block',
  [78] = 'mute_cuica',
  [79] = 'open_cuica',

  -- 80-84: Triangle and Shaker
  [80] = 'mute_triangle',
  [81] = 'open_triangle',
  [82] = 'shaker',
  [83] = 'jingle_bell',
  [84] = 'bell_tree',

  -- 85-87: Castanets and Surdo
  [85] = 'castanets',
  [86] = 'mute_surdo',
  [87] = 'open_surdo',
}

return _M
