--- MIDI Library.
-- A comprehensive library for reading, writing, and manipulating MIDI files.
--
-- This module re-exports all public symbols from:
--
-- * `lua-midi.midi_file` - MidiFile class for reading/writing MIDI files
-- * `lua-midi.track` - Track class for MIDI tracks
-- * `lua-midi.tempo_map` - Conversion between ticks and seconds
-- * `lua-midi.event_map` - Lookup of time and key signatures by tick
-- * `lua-midi.measure_map` - Conversion between ticks and measures and beats
-- * `lua-midi.channel_states` - Programs, controllers and other settings of
--   the channels at a tick
-- * `lua-midi.event` - All MIDI event classes (available as `midi.event.*`)
-- * `lua-midi.message` - Conversion of events to and from live MIDI bytes
-- * `lua-midi.sysex` - Common SysEx messages (available as `midi.sysex.*`)
-- * `lua-midi.instrument` - General MIDI instrument definitions
-- * `lua-midi.percussion` - General MIDI percussion note numbers
-- * `lua-midi.pitch` - Names of notes and keys
-- * `lua-midi.controller` - Controller names and RPN/NRPN helpers
-- * `lua-midi.validation` - MIDI file validation utilities
--
-- @module lua-midi
-- @copyright 2024 Alexander Ames
-- @license MIT
-- @usage
-- local midi = require 'lua-midi'
--
-- -- Read a MIDI file
-- local song = midi.MidiFile.read('song.mid')
-- print(song:get_format_name())
--
-- -- Create events
-- local note_on = midi.event.NoteBeginEvent(0, 0, 60, 100)

local llx = require 'llx'

-- The global table stays locked while the submodules load, so an accidental
-- global assignment in one of them raises; `with` unlocks it even when a
-- load raises.
return llx.contextlib.with(llx.lock_global_table(), function()
  return require 'llx.flatten_submodules' {
    require 'lua-midi.midi_file',
    require 'lua-midi.track',
    require 'lua-midi.tempo_map',
    require 'lua-midi.event_map',
    require 'lua-midi.measure_map',
    require 'lua-midi.channel_states',
    require 'lua-midi.message',
    require 'lua-midi.instrument',
    require 'lua-midi.percussion',
    require 'lua-midi.pitch',
    require 'lua-midi.controller',
    require 'lua-midi.validation',
    event=require 'lua-midi.event',
    sysex=require 'lua-midi.sysex',
  }
end)
