-- test_argument_errors.lua
-- Unit tests for wrong arguments, which are reported where the call is

local llx = require 'llx'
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
    expect_error('Ticks must be a whole number of ticks from 0, got -1',
      function() local _ = new_track():shift(-1) end)
    expect_error('Ticks must be a whole number of ticks from 0, got string',
      function() local _ = new_track():shift('1') end)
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

  it('should be allowed to be false in place of options', function()
    -- As in `is_strict and {notes = 'drop'}`
    each(function(target)
      expect(target:quantize(5, false) == target:quantize(5)).to.be_true()
      expect(target:slice(0, 5, false) == target:slice(0, 5)).to.be_true()
      expect(target:transpose(1, false) == target:transpose(1)).to.be_true()
    end)
    expect(midi.note_name(61, false)).to.be_equal_to('C#4')
    expect(midi.note_number('C#4', false)).to.be_equal_to(61)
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
      expect_error('Finish', function() local _ = target:slice(5, false) end)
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
    for _, value in ipairs{5, 'x', true, {}, new_track()} do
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

  it('should be checked for the notes that map_notes gets', function()
    for field, values in pairs{
      start = {-1, 0.5, 'x'}, duration = {-1, 0.5, 'x'},
      channel = {-1, 16, 'x'}, note_number = {-1, 128, 'x', {}},
      velocity = {-1, 0, 128, 'x'}, release_velocity = {-1, 128, 'x'},
      port = {-1, 256, 'x'},
    } do
      for _, value in ipairs(values) do
        local function change(note)
          note[field] = value
          return note
        end
        each(function(target)
          expect_error('', function() local _ = target:map_notes(change) end)
        end)
        local note = Note(0, 5, 0, 60, 90)
        note[field] = value
        expect_error('', function() local _ = Track.from_notes{note} end)
      end
    end
    -- These two are 0 if they are missing.
    local note = Note(0, 5, 0, 60, 90)
    note.release_velocity, note.port = nil, nil
    expect(Track.from_notes{note} == Track.from_notes{Note(0, 5, 0, 60, 90)})
      .to.be_true()
    local track = Track{event.NoteBeginEvent(0, 0, 60, 90),
      event.NoteBeginEvent(5, 0, 60, 0), event.EndOfTrackEvent(0)}
    expect(track:map_notes(function() return note end) == track).to.be_true()
    local function get_130() return Note(0, 5, 0, 130, 90) end
    each(function(target)
      expect_error('Note must be 0-127, got 130',
        function() local _ = target:map_notes(get_130) end)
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
    for _, value in ipairs{
      5, 'x', true, new_file(1), Note(0, 5, 0, 60, 90),
      {tick = 0, event = marker}, {midi.rpn_events(0, 0, 0, 0)}, {marker, 5},
      {5, marker},
    } do
      expect_error('Events must be an event, an array of events or a track',
        function() local _ = track:insert(0, value) end)
    end
    expect_error('Events', function() local _ = track:insert(0) end)
    for _, value in ipairs{
      marker, {marker}, llx.List{marker}, Track{marker}, {}, llx.List{},
      Track{}, midi.rpn_events(0, 0, 0, 0), {name = 'x'},
    } do
      expect(pcall(track.insert, track, 0, value)).to.be_true()
    end
  end)

  it('should not fill the memory', function()
    -- A gap takes one event for every 2^28 ticks.
    local track, marker = new_track(), event.MarkerEvent(0, 'a')
    for _, huge in ipairs{2 ^ 40 + 1, 1e300} do
      expect_error('Tick must be at most 2^40, got ',
        function() local _ = track:insert(huge, marker) end)
      local notes = {Note(0, huge, 0, 60, 1)}
      expect_error('Note duration must be at most 2^40, got ',
        function() local _ = Track.from_notes(notes) end)
      local entries = {{tick = huge, event = marker}}
      expect_error('Events must not be more than 2^40 ticks apart',
        function() local _ = Track.from_absolute(entries) end)
      local function move(note)
        note.start = huge
        return note
      end
      for _, target in ipairs{track, new_file(1), new_file(2)} do
        expect_error('Ticks must be at most 2^40, got ',
          function() local _ = target:shift(huge) end)
        expect_error('Grid must be at most 2^40, got ',
          function() local _ = target:quantize(huge) end)
        expect_error('Note start must be at most 2^40, got ',
          function() local _ = target:map_notes(move) end)
        local ok, problem = pcall(target.scale_ticks, target, huge)
        expect(ok).to.be_false()
        expect(problem).to.match_pattern('more than 2%^40 ticks apart$')
      end
    end
    -- A track can be longer than that, as long as its gaps are not.
    local distant = Track{}:insert(2 ^ 40, marker):insert(2 ^ 40, Track{
      event.MarkerEvent(5, 'b')})
    expect(distant:get_length()).to.be_equal_to(2 ^ 40 + 5)
    expect(distant:shift(1):get_length()).to.be_equal_to(2 ^ 40 + 6)
  end)

  it('should not be shown in full', function()
    local events = {}
    for i = 1, 100 do events[i] = event.MarkerEvent(0, 'a') end
    local ok, problem = pcall(Track.insert, new_track(), Track(events), 960)
    expect(ok).to.be_false()
    expect(problem).to.be_equal_to(
      'Tick must be a whole number of ticks from 0, got Track')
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
    expect_error('Tracks must be an array, got MidiFile',
      function() local _ = Track.merge(file) end)
    expect_error('Files must be an array, got Track',
      function() local _ = MidiFile.concatenate(track) end)
    expect_error('Notes must be an array, got Track',
      function() local _ = Track.from_notes(track) end)
    expect_error('Entries must be an array, got Track',
      function() local _ = Track.from_absolute(track) end)
    local entry = {tick = 0, event = track.events[1]}
    expect_error('Entries must be an array, got table',
      function() local _ = Track.from_absolute(entry) end)
    for _, build in ipairs{
      function() return Track(track.events[1]) end,
      function() return Track(event.MarkerEvent(0, 'a')) end,
      function() return Track(track) end,
      function() return Track{events = track.events} end,
      function() return MidiFile{tracks = track} end,
      function() return MidiFile(1, 96, track) end,
    } do
      local ok, problem = pcall(build)
      expect(ok).to.be_false()
      expect(tostring(problem)).to.match_pattern('must be an array, got %w+$')
    end
  end)

  it('should hold what they are for', function()
    local track, file = new_track(), new_file(1)
    for _, value in ipairs{5, 'x', file, file.tracks, {}} do
      expect_error('Element 1 of tracks must be a track',
        function() local _ = Track.merge{value} end)
      expect_error('Element 2 of tracks must be a track',
        function() local _ = Track.concatenate{track, value} end)
    end
    for _, value in ipairs{5, 'x', track, {file}, {}} do
      expect_error('Element 1 of files must be a MIDI file',
        function() local _ = MidiFile.merge{value} end)
      expect_error('Element 2 of files must be a MIDI file',
        function() local _ = MidiFile.concatenate{file, value} end)
    end
    for _, value in ipairs{5, 'x', track, {}} do
      expect_error('Element 1 of notes must be a note',
        function() local _ = Track.from_notes{value} end)
    end
    for _, value in ipairs{
      5, 'x', track, {}, {tick = 1}, {tick = 1, event = 5},
      {tick = 1, event = track},
    } do
      expect_error('Element 1 of entries must have a tick and an event',
        function() local _ = Track.from_absolute{value} end)
    end
    for _, tick in ipairs{-1, 1.5, INFINITE, NAN, 'x', {}} do
      local entry = {tick = tick, event = event.MarkerEvent(0, 'a')}
      expect_error('Tick must be a whole number of ticks from 0, got ',
        function() local _ = Track.from_absolute{entry} end)
    end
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
    -- They can have other fields: `table.pack()`, for example, gives {n = 0}.
    local named = llx.List{}
    named.name = 'lead'
    for _, array in ipairs{
      {}, llx.List{}, {n = 0}, {count = 0, name = 'x'}, {[0] = 0}, named,
      llx.Tuple{},
    } do
      for _, combine in ipairs{Track.merge, Track.concatenate,
          Track.from_notes, Track.from_absolute} do
        expect(combine(array) == Track{event.EndOfTrackEvent(0)}).to.be_true()
      end
      expect(#Track(array).events).to.be_equal_to(0)
      expect(#MidiFile{tracks = array}.tracks).to.be_equal_to(0)
      expect_error('At least one file is needed',
        function() local _ = MidiFile.merge(array) end)
    end
  end)

  it('should be allowed to have any field if they are not empty', function()
    local track = new_track()
    local expected = Track.merge{track}
    expect(Track.merge{track, events = 1, tracks = 1, event = 1} == expected)
      .to.be_true()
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
    local file, marker = new_file(1), event.MarkerEvent(0, 'a')
    local states = file:get_channel_states(0)
    for _, value in ipairs{'x', {}, true} do
      expect_error('Tick must be a number',
        function() local _ = file:get_channel_states(value) end)
      expect_error('Channel must be a number',
        function() local _ = states:get(value) end)
      expect_error('Port must be a number',
        function() local _ = states:get(0, value) end)
      expect_error('Port must be a number',
        function() states:advance(marker, value) end)
      expect_error('Event expected', function() states:advance(value) end)
    end
    expect_error('Channel must be 0-15, got 16',
      function() local _ = states:get(16) end)
    -- Neither a channel event nor a reset may be sent to such a port.
    for _, sent in ipairs{
      event.ControllerChangeEvent(0, 0, 7, 100), midi.sysex.gm_reset(),
    } do
      expect_error('Port must be 0-255, got 256',
        function() states:advance(sent, 256) end)
      expect_error('Port must be an integer, got 0.5',
        function() states:advance(sent, 0.5) end)
    end
  end)

  it('should be checked for get_pattern', function()
    local file = new_file(2)
    expect(file:get_pattern(1)).to.be_equal_to(file.tracks[1])
    -- There is no such pattern, but lists have a method of that name.
    for _, index in ipairs{'insert', 'class', {}, true, 2, 0, 1.5} do
      expect(file:get_pattern(index)).to.be_nil()
    end
    expect(file:get_pattern()).to.be_nil()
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
    expect_error('Tick', function() local _ = tempos:tick_to_seconds() end)
    expect_error('Seconds', function() local _ = tempos:seconds_to_tick() end)
    expect_error('Beat',
      function() local _ = measures:position_to_tick(1, 5) end)
  end)

  it('should be the start by default', function()
    local file = MidiFile{ticks = 96, tracks = {Track{
      event.SetTempoEvent(0, 400000),
      event.KeySignatureEvent(0, {sharps_flats = 2, is_minor = true}),
      event.SetTempoEvent(9, 300000), event.KeySignatureEvent(0),
      event.SetTempoEvent(9, 200000), event.KeySignatureEvent(0)}}}
    expect(file:get_tempo_map():get_bpm()).to.be_equal_to(150)
    expect(file:get_tempo_map():get_tempo()).to.be_equal_to(400000)
    expect(file:get_key_signature_map():get().sharps_flats).to.be_equal_to(2)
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
    tempo:set_bpm(150)
    expect(tempo.tempo).to.be_equal_to(400000)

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

describe('Methods that a subclass has of its own', function()
  it('should be called', function()
    local Drums = llx.class 'Drums' : extends(Track) {
      transpose = function(self) return self:clone() end}
    local file = MidiFile{ticks = 96, tracks = {
      Drums{event.NoteBeginEvent(0, 3, 36, 100)}, new_track()}}
    local transposed = file:transpose(2)
    expect(transposed.tracks[1].events[1].note_number).to.be_equal_to(36)
    expect(transposed.tracks[2].events[1].note_number).to.be_equal_to(62)

    local SlowTempo = llx.class 'SlowTempo' : extends(event.SetTempoEvent) {
      set_tempo = function(self, tempo)
        event.SetTempoEvent.set_tempo(self, math.max(tempo, 300000))
      end}
    local tempo = SlowTempo(0, 500000)
    tempo:set_bpm(300)
    expect(tempo.tempo).to.be_equal_to(300000)
  end)
end)

describe('Arguments of functions', function()
  it('should be checked for when and where events are sent', function()
    for _, build in ipairs{
      midi.rpn_events, midi.nrpn_events, midi.controller_14bit_events,
    } do
      expect_error('Time delta must be 0-268435455, got -1',
        function() local _ = build(-1, 0, 0, 0) end)
      expect_error('Time delta must be a number',
        function() local _ = build(nil, 0, 0, 0) end)
      expect_error('Channel must be 0-15, got 16',
        function() local _ = build(0, 16, 0, 0) end)
      expect_error('Channel must be a number',
        function() local _ = build(0, {}, 0, 0) end)
    end
    for _, name in ipairs{
      'gm_reset', 'gm_off', 'gm2_reset', 'gs_reset', 'xg_reset',
      'master_volume',
    } do
      local build = midi.sysex[name]
      expect_error('Time delta must be 0-268435455, got -1',
        function() local _ = build(-1, 0) end)
      expect_error('Time delta must be a number',
        function() local _ = build('x', 0) end)
      expect(build(nil, 0).time_delta).to.be_equal_to(0)
      expect(build(5, 0).time_delta).to.be_equal_to(5)
    end
  end)

  it('should be checked for what is read', function()
    for _, value in ipairs{5, 'x', true, {}, new_file(1), new_track().events} do
      expect_error('Track expected',
        function() local _ = midi.parameter_changes(value) end)
      expect_error('Track expected',
        function() local _ = midi.controller_14bit_changes(value) end)
    end
    for _, value in ipairs{5, 'x', true} do
      expect_error('Event expected',
        function() local _ = midi.sysex.is_reset(value) end)
      expect_error('Options must be a table',
        function() local _ = midi.note_name(61, value) end)
      expect_error('Options must be a table',
        function() local _ = midi.note_number('C4', value) end)
    end
    expect(midi.sysex.is_reset(new_track())).to.be_false()
    for _, value in ipairs{{}, new_track(), true, 'x'} do
      expect_error('Note must be a number',
        function() local _ = midi.note_name(value) end)
      expect_error('Parameter number must be a number',
        function() local _ = midi.rpn_events(0, 0, value, 0) end)
      expect_error('Controller must be a number',
        function() local _ = midi.controller_14bit_events(0, 0, value, 0) end)
    end
    expect(midi.note_name(midi.percussion.cowbell)).to.be_equal_to('G#3')
  end)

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
    -- An integer where Lua has them
    expect(tostring(midi.note_number('C4', {middle_c_octave = 3.0})))
      .to.be_equal_to('72')
    expect_error('Note name must be a string',
      function() local _ = midi.note_number(5) end)
    expect_error('Sharps/flats', function() local _ = midi.key_name(8) end)
    expect_error('Key name must be a string',
      function() local _ = midi.parse_key(5) end)
    expect_error('Master volume must be 0-16383, got 16384',
      function() local _ = midi.sysex.master_volume(0, 16384) end)
    expect_error('Event expected',
      function() local _ = midi.encode_message(5) end)
    expect_error('Bytes must be a string',
      function() local _ = midi.decode_messages(5) end)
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
