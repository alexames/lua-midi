-- test_argument_errors.lua
-- Unit tests for wrong arguments, which are reported where the call is

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local MidiFile, Track, Note = midi.MidiFile, midi.Track, midi.Note

local INFINITE, NAN = math.huge, math.huge - math.huge

_ENV = unit.create_test_env(_ENV)

local function new_track()
  return Track{
    event.NoteBeginEvent(0, 0, 60, 90), event.NoteEndEvent(9, 0, 60, 0)}
end

local function new_file(format)
  return MidiFile{format = format, ticks = 96, tracks = {new_track()}}
end

-- Expects a function to raise an error at the line where it is defined. It
-- must not return the result of a call directly, as Lua forgets the line of
-- such a call.
local function expect_error(message, fn, ...)
  local ok, problem = pcall(fn, ...)
  expect(ok).to.be_false()
  local file, line, text = tostring(problem):match('([%w_]+%.lua):(%d+): (.*)$')
  expect(file).to.be_equal_to('test_argument_errors.lua')
  expect(tonumber(line)).to.be_equal_to(debug.getinfo(fn, 'S').linedefined)
  expect(text:sub(1, #message)).to.be_equal_to(message)
end

describe('Arguments of methods of tracks and files', function()
  local function each(run)
    for _, target in ipairs{new_track(), new_file(1), new_file(2)} do
      run(target)
    end
  end

  it('should be checked for loop', function()
    for _, count in ipairs{0, -1, 1.5, INFINITE, NAN, 'x', {}, true} do
      each(function(target)
        expect_error('Count must be a whole number from 1',
          function() local _ = target:loop(count) end)
      end)
    end
    each(function(target)
      expect_error('Count', function() local _ = target:loop() end)
    end)
    local patterns = new_file(2)
    expect_error('Format 2 files cannot be joined',
      function() local _ = patterns:loop(2) end)
  end)

  it('should be checked for shift', function()
    for _, ticks in ipairs{-1, 1.5, INFINITE, NAN, 'x', {}, true} do
      each(function(target)
        expect_error('Ticks must be a whole number of ticks from 0, got ',
          function() local _ = target:shift(ticks) end)
      end)
    end
  end)

  it('should be checked for scale_ticks', function()
    for _, factor in ipairs{0, -1, INFINITE, NAN, 'x', {}, true} do
      each(function(target)
        expect_error('Factor must be a positive number',
          function() local _ = target:scale_ticks(factor) end)
      end)
    end
  end)

  it('should be checked for quantize', function()
    for _, grid in ipairs{0, -1, 1.5, INFINITE, NAN, 'x', {}, true} do
      each(function(target)
        expect_error('Grid must be a positive whole number of ticks',
          function() local _ = target:quantize(grid) end)
      end)
    end
    for _, strength in ipairs{-0.1, 1.1, NAN, 'x', {}, true} do
      each(function(target)
        expect_error('Strength must be 0-1',
          function() local _ = target:quantize(5, {strength = strength}) end)
      end)
    end
    each(function(target)
      expect_error('Options must be a table',
        function() local _ = target:quantize(5, 0.5) end)
      expect(pcall(target.quantize, target, 5, {strength = 0})).to.be_true()
      expect(pcall(target.quantize, target, 5, {strength = 1})).to.be_true()
    end)
  end)

  it('should be checked for slice', function()
    for _, tick in ipairs{-1, 1.5, INFINITE, NAN, 'x', {}, true} do
      each(function(target)
        expect_error('Start must be a tick',
          function() local _ = target:slice(tick) end)
        expect_error('Finish must be a tick that is not before the start',
          function() local _ = target:slice(0, tick) end)
      end)
    end
    each(function(target)
      expect_error('Finish', function() local _ = target:slice(5, 4) end)
      expect(pcall(target.slice, target, 5, 5)).to.be_true()
      for _, notes in ipairs{'x', 5, {}, true} do
        expect_error("The notes option must be 'cut' or 'drop'",
          function() local _ = target:slice(0, 5, {notes = notes}) end)
      end
      expect_error('Options must be a table',
        function() local _ = target:slice(0, 5, 'drop') end)
    end)
  end)

  it('should be checked for transpose', function()
    for _, semitones in ipairs{1.5, 65536, -65536, NAN, 'x', {}, true} do
      each(function(target)
        expect_error('Semitones must be a whole number within 65535',
          function() local _ = target:transpose(semitones) end)
      end)
    end
    each(function(target)
      for _, option in ipairs{'x', 5, {}, true} do
        expect_error(
          "out_of_range must be 'error', 'octave', 'clamp' or 'drop'",
          function() local _ = target:transpose(1, {out_of_range = option}) end)
      end
      expect_error('Options must be a table',
        function() local _ = target:transpose(1, 'octave') end)
      expect_error('Note must be 0-127, got 128',
        function() local _ = target:transpose(68) end)
      expect_error('Note must be 0-127, got -1',
        function() local _ = target:transpose(-61, {}) end)
    end)
  end)

  it('should be checked for filter and map_notes', function()
    for _, value in ipairs{5, 'x', true} do
      each(function(target)
        expect_error('Predicate must be a function, got ',
          function() local _ = target:filter(value) end)
        expect_error('Transform must be a function, got ',
          function() local _ = target:map_notes(value) end)
      end)
    end
    each(function(target)
      expect_error('Predicate must be a function, got nil',
        function() local _ = target:filter() end)
      expect_error('Transform must be a function, got nil',
        function() local _ = target:map_notes() end)
      -- Objects can be called as well.
      local object = setmetatable({}, {
        __call = function(_, value) return value end})
      expect(target:filter(object) == target:filter(function() return true end))
        .to.be_true()
      expect(pcall(target.map_notes, target, object)).to.be_true()
    end)
  end)
end)

describe('Arguments of methods of tracks', function()
  it('should be checked for insert', function()
    local track, marker = new_track(), event.MarkerEvent(0, 'a')
    for _, tick in ipairs{-1, 1.5, INFINITE, NAN, 'x', {}, true} do
      expect_error('Tick must be a whole number of ticks from 0, got ',
        function() local _ = track:insert(tick, marker) end)
    end
    for _, value in ipairs{5, 'x', true} do
      expect_error('Events must be an event, an array of events or a track',
        function() local _ = track:insert(0, value) end)
    end
    expect_error('Events', function() local _ = track:insert(0) end)
  end)

  it('should be checked for names', function()
    local track = new_track()
    for _, value in ipairs{5, {}, true} do
      expect_error('Name must be a string',
        function() track:set_name(value) end)
      expect_error('Text must be a string',
        function() event.MarkerEvent(0, 'a'):set_text(value) end)
    end
  end)
end)

describe('Arrays', function()
  it('should not be mistaken for what they hold', function()
    local track, file = new_track(), new_file(1)
    -- Each of these would give an empty result.
    expect_error('Tracks must be an array',
      function() local _ = track:merge(track) end)
    expect_error('Tracks must be an array',
      function() local _ = Track.concatenate(track, track) end)
    expect_error('Files must be an array',
      function() local _ = file:merge(file) end)
    expect_error('Files must be an array',
      function() local _ = MidiFile.concatenate(file, file) end)
    expect_error('Notes must be an array',
      function() local _ = Track.from_notes(Note(0, 1, 0, 60, 1)) end)
  end)

  it('should be tables', function()
    for _, value in ipairs{5, 'x', true} do
      expect_error('Tracks', function() local _ = Track.merge(value) end)
      expect_error('Tracks', function() local _ = Track.concatenate(value) end)
      expect_error('Files', function() local _ = MidiFile.merge(value) end)
      expect_error('Files',
        function() local _ = MidiFile.concatenate(value) end)
      expect_error('Notes', function() local _ = Track.from_notes(value) end)
      expect_error('Entries must be an array',
        function() local _ = Track.from_absolute(value) end)
    end
  end)

  it('should be allowed to be empty', function()
    for _, combine in ipairs{Track.merge, Track.concatenate, Track.from_notes,
        Track.from_absolute} do
      expect(combine{} == Track{event.EndOfTrackEvent(0)}).to.be_true()
    end
  end)
end)

describe('Arguments of methods of files', function()
  it('should be checked for the time division', function()
    local file = new_file(1)
    for _, ticks in ipairs{0, -1, 1.5, 32768, 'x', {}, true} do
      expect_error('Ticks per quarter note must be',
        function() local _ = file:change_resolution(ticks) end)
    end
    file.ticks = 0
    expect_error('Ticks per quarter note must be 1-32767, got 0',
      function() local _ = file:change_resolution(96) end)
    expect_error('Invalid SMPTE frame rate: 26',
      function() file:set_smpte_timing(26, 40) end)
    expect_error('Ticks per frame must be 1-255, got 0',
      function() file:set_smpte_timing(25, 0) end)
    file:set_smpte_timing(25, 40)
    file.ticks.frame_rate = 26
    expect_error('Invalid SMPTE frame rate: 26',
      function() local _ = file:to_ticks_per_quarter() end)
  end)

  it('should be checked for patterns', function()
    local file = new_file(2)
    local METHODS = {
      'get_tempo_map', 'get_time_signature_map', 'get_key_signature_map',
      'get_measure_map', 'get_length', 'get_duration', 'playback_events',
    }
    -- The name of a method of lists gives something too.
    for _, pattern in ipairs{0, 2, -2, 1.5, NAN, 'insert', {}, true} do
      for _, name in ipairs(METHODS) do
        expect_error('Format 2 files need the index of one of their patterns',
          function() local _ = file[name](file, pattern) end)
      end
      expect_error('Format 2 files need the index',
        function() local _ = file:get_channel_states(0, pattern) end)
      expect_error('Format 2 files need the index',
        function() local _ = file:get_texts(nil, pattern) end)
    end
    for _, name in ipairs(METHODS) do
      expect_error('Format 2 files need the index',
        function() local _ = file[name](file) end)
      expect(pcall(file[name], file, 1)).to.be_true()
      expect(pcall(file[name], file, -1)).to.be_true()
    end
  end)

  it('should be checked for channel states', function()
    local file = new_file(1)
    local states = file:get_channel_states(0)
    for _, value in ipairs{'x', {}, true} do
      expect_error('Tick must be a number',
        function() local _ = file:get_channel_states(value) end)
      expect_error('Channel must be a number',
        function() local _ = states:get(value) end)
      expect_error('Port must be a number',
        function() local _ = states:get(0, value) end)
    end
    expect_error('Channel must be 0-15, got 16',
      function() local _ = states:get(16) end)
  end)
end)

describe('Arguments of methods of maps', function()
  it('should be checked', function()
    local file = new_file(1)
    local tempos, measures = file:get_tempo_map(), file:get_measure_map()
    local signatures = file:get_time_signature_map()
    for _, value in ipairs{'x', {}, true} do
      expect_error('Tick must be a number',
        function() local _ = tempos:tick_to_seconds(value) end)
      expect_error('Seconds must be a number',
        function() local _ = tempos:seconds_to_tick(value) end)
      expect_error('Tick must be a number',
        function() local _ = tempos:get_tempo(value) end)
      expect_error('Tick must be a number',
        function() local _ = tempos:get_bpm(value) end)
      expect_error('Tick must be a number',
        function() local _ = signatures:get(value) end)
      expect_error('Tick must be a number from 0',
        function() local _ = measures:tick_to_position(value) end)
      expect_error('Measure must be a whole number from 1',
        function() local _ = measures:position_to_tick(value) end)
      expect_error('Beat must be a whole number from 1',
        function() local _ = measures:position_to_tick(1, value) end)
      expect_error('Offset must be a number from 0',
        function() local _ = measures:position_to_tick(1, 1, value) end)
    end
    expect_error('Tick', function() local _ = tempos:get_bpm() end)
    expect_error('Tick', function() local _ = signatures:get() end)
    expect_error('Beat',
      function() local _ = measures:position_to_tick(1, 5) end)
  end)
end)

describe('Arguments of methods of events', function()
  it('should be checked', function()
    local tempo = event.SetTempoEvent(0, 500000)
    expect_error('Tempo must be', function() tempo:set_tempo(-1) end)
    expect_error('BPM must be a positive number',
      function() tempo:set_bpm(0) end)
    expect_error('Tempo must be', function() tempo:set_bpm(0.001) end)
    expect(tempo.tempo).to.be_equal_to(500000)

    local offset = event.SMPTEOffsetEvent(0)
    expect_error('SMPTE hours', function() offset:set_offset(24, 0, 0, 0) end)
    expect_error('SMPTE minutes', function() offset:set_offset(0, 60, 0, 0) end)
    expect_error('SMPTE seconds', function() offset:set_offset(0, 0, 60, 0) end)
    expect_error('SMPTE frames', function() offset:set_offset(0, 0, 0, 30) end)
    expect_error('SMPTE fractional frames',
      function() offset:set_offset(0, 0, 0, 0, 100) end)
    expect_error('SMPTE frame rate',
      function() offset:set_offset(0, 0, 0, 0, 0, 26) end)

    local signature = event.TimeSignatureEvent(0)
    expect_error('Numerator',
      function() signature:set_time_signature(256, 4) end)
    expect_error('Denominator',
      function() signature:set_time_signature(4, 3) end)
    expect_error('Clocks per metronome click',
      function() signature:set_time_signature(4, 4, 256) end)
    expect_error('Thirty-seconds per quarter',
      function() signature:set_time_signature(4, 4, 24, 256) end)

    local key = event.KeySignatureEvent(0)
    expect_error('Sharps/flats', function() key:set_key_signature(8, true) end)
    expect_error('is_minor', function() key:set_key_signature(0, 'x') end)
  end)
end)

describe('Arguments of functions', function()
  it('should be checked for parameters and controllers', function()
    for _, build in ipairs{midi.rpn_events, midi.nrpn_events} do
      expect_error('Parameter number must be 0-16383, got 16384',
        function() local _ = build(0, 0, 16384, 0) end)
      expect_error('Parameter value must be 0-16383, got -1',
        function() local _ = build(0, 0, 0, -1) end)
    end
    expect_error('Controller must be 0-127, got 128',
      function() local _ = midi.controller_14bit_events(0, 0, 128, 0) end)
    expect_error('Only controllers 0-31 have 14-bit values',
      function() local _ = midi.controller_14bit_events(0, 0, 32, 0) end)
    expect_error('Controller value must be 0-16383, got -1',
      function() local _ = midi.controller_14bit_events(0, 0, 1, -1) end)
  end)

  it('should be checked for names and messages', function()
    expect_error('Note must be 0-127, got 128',
      function() local _ = midi.note_name(128) end)
    expect_error('The octave of middle C must be a whole number',
      function() local _ = midi.note_name(60, {middle_c_octave = 1.5}) end)
    expect_error('The octave of middle C must be a whole number',
      function() local _ = midi.note_number('C4', {middle_c_octave = 'x'}) end)
    expect_error('Note name must be a string',
      function() local _ = midi.note_number(5) end)
    expect_error('Sharps/flats', function() local _ = midi.key_name(8) end)
    expect_error('Key name must be a string',
      function() local _ = midi.parse_key(5) end)
    expect_error('Master volume must be 0-16383, got 16384',
      function() local _ = midi.sysex.master_volume(0, 16384) end)
    expect_error('Event expected',
      function() local _ = midi.encode_message(5) end)
    local message = event.SystemExclusiveEvent(0, {1})
    message.data[1] = 128
    expect_error('System exclusive data byte must be 0-127, got 128',
      function() local _ = midi.encode_message(message) end)
    expect_error('Bytes must be a string',
      function() local _ = midi.MessageParser():feed(5) end)
  end)
end)

describe('Fields of a SMPTE time division', function()
  it('should be checked for the playing time', function()
    local file = new_file(1)
    file:set_smpte_timing(25, 40)
    expect(math.abs(file:get_duration() - 0.009) < 1e-9).to.be_true()
    for field, values in pairs{
      frame_rate = {0, -25, 26, 'x', NAN, false},
      ticks_per_frame = {0, -1, 256, 1.5, 'x', NAN, false},
    } do
      for _, value in ipairs(values) do
        file:set_smpte_timing(25, 40)
        file.ticks[field] = value
        expect(pcall(file.get_duration, file)).to.be_false()
        expect(pcall(file.get_tempo_map, file)).to.be_false()
        expect(pcall(file.to_ticks_per_quarter, file)).to.be_false()
        expect(pcall(file.__tobytes, file)).to.be_false()
      end
    end
  end)

  it('should be shown whatever they are', function()
    local division = midi.SmpteDivision(29.97, 40)
    expect(tostring(division)).to.be_equal_to('SMPTE(29.97 fps, 40 tpf)')
    division.frame_rate = nil
    expect(tostring(division)).to.be_equal_to('SMPTE(nil fps, 40 tpf)')
    division.frame_rate, division.ticks_per_frame = 25, 1.5
    expect(tostring(division)).to.be_equal_to('SMPTE(25 fps, 1.5 tpf)')
    division.ticks_per_frame = 'x'
    expect(tostring(division)).to.be_equal_to('SMPTE(25 fps, x tpf)')
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
