rockspec_format = "3.0"
package = "lua-midi-luajit"
version = "scm-1"

source = {
   url = "git+https://github.com/alexames/lua-midi.git",
   branch = "main",
}

description = {
   summary = "MIDI file reading, parsing, and writing for LuaJIT",
   detailed = [[
A comprehensive library for reading, writing, and manipulating MIDI files.
Supports all standard MIDI events, tracks, instruments, and file formats.

The same sources as the lua-midi rock, declared against LuaJIT 2.x.
   ]],
   homepage = "https://github.com/alexames/lua-midi",
   license = "MIT",
   maintainer = "Alexander Ames <Alexander.Ames@gmail.com>",
   labels = {
      "midi",
      "music",
      "audio",
   },
}

dependencies = {
   "luajit >= 2.0",
   "llx-luajit >= 4.0.0",
}

test = {
   type = "command",
   command = "cd tests && export LUA_INIT=@support/use_sources.lua && for f in test_*.lua; do echo \"=== $f ===\"; luajit \"$f\" || exit 1; done",
}

build = {
   type = "builtin",
   modules = {
      ["lua-midi"] = "src/init.lua",
      ["lua-midi.arguments"] = "src/arguments.lua",
      ["lua-midi.channel_states"] = "src/channel_states.lua",
      ["lua-midi.controller"] = "src/controller.lua",
      ["lua-midi.event"] = "src/event.lua",
      ["lua-midi.event_map"] = "src/event_map.lua",
      ["lua-midi.instrument"] = "src/instrument.lua",
      ["lua-midi.io"] = "src/io.lua",
      ["lua-midi.percussion"] = "src/percussion.lua",
      ["lua-midi.measure_map"] = "src/measure_map.lua",
      ["lua-midi.message"] = "src/message.lua",
      ["lua-midi.midi_file"] = "src/midi_file.lua",
      ["lua-midi.pitch"] = "src/pitch.lua",
      ["lua-midi.playback_state"] = "src/playback_state.lua",
      ["lua-midi.sysex"] = "src/sysex.lua",
      ["lua-midi.tempo_map"] = "src/tempo_map.lua",
      ["lua-midi.track"] = "src/track.lua",
      ["lua-midi.validation"] = "src/validation.lua",
   },
}
