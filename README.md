# lua-midi

MIDI file reading, parsing, and writing for Lua.

A comprehensive library for reading, writing, and manipulating MIDI files.
Supports all standard MIDI events, tracks, instruments, and file formats.

## Installation

```sh
luarocks install --server=https://alexames.github.io/luarocks-repository lua-midi
```

## Usage

```lua
local midi = require 'lua-midi'

-- Read a MIDI file
local song = midi.MidiFile.read('song.mid')
print(song:get_format_name())

-- Create events
local note_on = midi.event.NoteBeginEvent(0, 0, 60, 100)
local violin = midi.event.ProgramChangeEvent(0, 0, midi.instrument.violin)
local tempo = midi.event.SetTempoEvent(0, 500000)  -- or {bpm = 120}
local waltz = midi.event.TimeSignatureEvent(0, {numerator = 3, denominator = 4})
local title = midi.event.SequenceNameEvent(0, 'My Song')

-- Write a MIDI file; End of Track events are added where missing
local track = midi.Track{title, tempo, waltz, violin, note_on}
midi.MidiFile{format = 0, ticks = 480, tracks = {track}}:write('new.mid')

-- Convert to and from strings
local copy = midi.MidiFile.from_bytes(song:__tobytes())

-- Read and write RIFF MIDI files; only their MIDI data is kept
midi.MidiFile.read('song.rmi'):write('new.rmi', {riff = true})

-- Inspect timing and notes
print(song:get_duration(), 'seconds')
local tempo_map = song:get_tempo_map()
for _, note in ipairs(song.tracks[1]:get_notes()) do
  print(tempo_map:tick_to_seconds(note.start), note)
end

-- Read and change track names
for _, named in ipairs(song.tracks) do print(named:get_name()) end
song.tracks[1]:set_name('My Song')

-- Go through the events of all tracks in the order they are played
for seconds, event, tick, track, port in song:playback_events() do
  if event.class == midi.event.ProgramChangeEvent then
    print(seconds, event.channel, event.new_program_number)
  end
end

-- List markers, lyrics or other text with their times
for _, marker in ipairs(song:get_texts(midi.event.MarkerEvent)) do
  print(marker.seconds, marker.text)
end

-- Look up the time and key signature in effect at a tick
local signature = song:get_time_signature_map():get(960)
print(signature.numerator, signature.denominator)
print(song:get_key_signature_map():get(960).sharps_flats)

-- Look up the programs, controllers and pitch bends in effect at a tick
for channel, port, state in song:get_channel_states(960):channels() do
  print(port, channel, state.program, state.pitch_bend,
    state.controllers[midi.controller.volume.value])
end

-- Name notes and keys; note 60 is C4
print(midi.note_name(61), midi.note_number('Eb3'), midi.key_name(-2, false))
local key = midi.event.KeySignatureEvent(0, midi.parse_key('F# minor'))

-- Convert between ticks and measures and beats, which count from 1
local measure_map = song:get_measure_map()
local measure, beat, offset = measure_map:tick_to_position(2000)
print(measure_map:position_to_tick(5, 3))

-- Build a track from notes: start, duration, channel, number, velocity
local melody = midi.Track.from_notes{
  midi.Note(0, 480, 0, 60, 100), midi.Note(480, 480, 0, 64, 100)}

-- Events hold plain numbers; compare them with the value of an enum member
local is_violin = violin.new_program_number == midi.instrument.violin.value

-- Edit; each of these returns a new file
local edited = song:transpose(2):quantize(120):to_format_0()
local finer = song:change_resolution(960)
local converted = song:to_ticks_per_quarter()  -- from SMPTE time division
local lower = song:transpose(-30,
  {out_of_range = 'octave', key_signatures = true})

-- Stretch a file to twice its length, leave four beats empty at its start
-- (at 480 ticks per quarter note), and play two files together
local slower = song:scale_ticks(2)
local later = song:shift(4 * 480)
local together = midi.MidiFile.merge{slower, later}

-- Change notes without touching anything else, or leave some out with nil
local staccato = song:map_notes(function(note)
  note.duration = math.ceil(note.duration / 2)
  return note
end)

-- Add, remove, join and repeat; these return new tracks and files too
local marked = track:insert(960, midi.event.MarkerEvent(0, 'Chorus'))
local without_bends = song:filter(function(event, tick)
  return event.class ~= midi.event.PitchWheelChangeEvent
end)
local medley = midi.MidiFile.concatenate{song, edited}:loop(2)

-- Cut out ticks 1920 to 3840. Notes are cut at the edges, and the tempo,
-- programs and controllers in effect at the start are repeated there
local part = song:slice(1920, 3840)

-- Read RPN, NRPN and 14-bit controller sequences back
for _, change in ipairs(midi.parameter_changes(song.tracks[1])) do
  print(change.tick, change.channel, change.parameter, change.value)
end

-- Convert to and from the bytes sent over a live MIDI connection
local message = midi.encode_message(note_on)
local parser = midi.MessageParser()
for _, received in ipairs(parser:feed(message)) do print(received) end

-- Reset a General MIDI device
local reset = midi.sysex.gm_reset()

-- Read damaged files, keeping what is readable
local damaged, warnings = midi.MidiFile.read('damaged.mid', {lenient = true})
for _, warning in ipairs(warnings) do
  print(warning.track, warning.message)
end
```

## Dependencies

- [Lua](https://www.lua.org/) 5.1 through 5.5, or [LuaJIT](https://luajit.org/) 2.x
- [llx](https://github.com/alexames/llx) >= 4.0.0 -- Lua extensions library

`lua-midi-scm-1.rockspec` declares Lua 5.1 through 5.5;
`lua-midi-luajit-scm-1.rockspec` ships the same modules against LuaJIT and
`llx-luajit`.

## Supported Lua Versions

lua-midi runs unchanged on Lua 5.1, 5.2, 5.3, 5.4, 5.5 and LuaJIT. Its
sources are written in the Lua 5.1 syntax subset: the byte packing uses
`llx.compat`'s `band`, `bor`, `lshift` and `rshift` rather than the 5.3
integer operators, and files are closed through `llx.contextlib.with`
rather than `<close>`. `tests/test_portability.lua` fails on any source
that uses syntax or a library name one of those interpreters lacks.

## Documentation

API documentation is generated with [LDoc](https://github.com/lunarmodules/LDoc)
and published to [GitHub Pages](https://alexames.github.io/lua-midi).

To generate locally:

```sh
luarocks install ldoc
ldoc .
```

## Running Tests

Each test file runs on its own, with llx on the package path, on any
supported interpreter. `support/use_sources.lua` loads lua-midi from `src/`;
without it, an installed lua-midi would be tested instead:

```sh
cd tests
export LUA_INIT=@support/use_sources.lua
lua5.4 test_event.lua
luajit test_portability.lua
```

## License

[MIT](LICENSE)
