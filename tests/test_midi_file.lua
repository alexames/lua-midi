-- test_midi_file.lua
-- Unit tests for midi.midi_file

local llx = require 'llx'
local unit = require 'llx.unit'

local MidiFile = require 'lua-midi.midi_file'.MidiFile
local Track = require 'lua-midi.track'.Track
local event = require 'lua-midi.event'
local NoteBeginEvent = event.NoteBeginEvent
local NoteEndEvent = event.NoteEndEvent
local EndOfTrackEvent = event.EndOfTrackEvent

_ENV = unit.create_test_env(_ENV)

describe('MidiFileTests', function()
  it('should set format when constructed with positional args', function()
    local mf = MidiFile(1, 96)
    expect(mf.format).to.be_equal_to(1)
  end)

  it('should set ticks when constructed with positional args', function()
    local mf = MidiFile(1, 96)
    expect(mf.ticks).to.be_equal_to(96)
  end)

  it('should have 480 ticks per quarter note by default', function()
    for _, mf in ipairs{MidiFile(), MidiFile(0), MidiFile{},
        MidiFile{format = 0, tracks = {Track{EndOfTrackEvent(0)}}}} do
      expect(mf.ticks).to.be_equal_to(480)
    end
    expect(MidiFile():__tobytes():sub(13, 14)).to.be_equal_to('\1\224')
  end)

  it('should have zero tracks when constructed with positional args', function()
    local mf = MidiFile(1, 96)
    expect(#mf.tracks).to.be_equal_to(0)
  end)

  it('should set format when constructed with table args', function()
    local mf = MidiFile { format = 2, ticks = 120 }
    expect(mf.format).to.be_equal_to(2)
  end)

  it('should set ticks when constructed with table args', function()
    local mf = MidiFile { format = 2, ticks = 120 }
    expect(mf.ticks).to.be_equal_to(120)
  end)

  it('should have zero tracks when constructed with table args', function()
    local mf = MidiFile { format = 2, ticks = 120 }
    expect(#mf.tracks).to.be_equal_to(0)
  end)

  it('should include MidiFile in tostring', function()
    local mf = MidiFile(0, 480)
    local str = tostring(mf)
    expect(str:match('MidiFile')).to.be_truthy()
  end)

  it('should include format in tostring', function()
    local mf = MidiFile(0, 480)
    local str = tostring(mf)
    expect(str:match('format=0')).to.be_truthy()
  end)

  it('should include ticks in tostring', function()
    local mf = MidiFile(0, 480)
    local str = tostring(mf)
    expect(str:match('ticks=480')).to.be_truthy()
  end)

  it('should return string type when tobytes is called', function()
    local mf = MidiFile(1, 96)
    local bin = mf:__tobytes()
    expect(type(bin) == 'string').to.be_truthy()
  end)

  it('should return binary data longer than 6 bytes'
    .. ' when tobytes is called',
  function()
    local mf = MidiFile(1, 96)
    local bin = mf:__tobytes()
    expect(#bin > 6).to.be_truthy()  -- Should at least include the MIDI header
  end)

  it('should not crash tostring for SMPTE timing', function()
    local mf = MidiFile(1, 96)
    mf:set_smpte_timing(25, 40)
    local str = tostring(mf)
    expect(str:match('MidiFile')).to.be_truthy()
    expect(str:match('SMPTE')).to.be_truthy()
    expect(str:match('25')).to.be_truthy()
  end)
end)

describe('MidiFileTracksTests', function()
  it('should be a List however the file is created', function()
    local track = Track{NoteBeginEvent(0, 0, 60, 100)}
    for _, file in ipairs{MidiFile(), MidiFile{tracks = {track}},
        MidiFile(1, 96, {track}), MidiFile{tracks = llx.List{track}}} do
      local count = #file.tracks
      file.tracks:insert(Track())
      expect(#file.tracks).to.be_equal_to(count + 1)
    end
  end)

  it('should be the elements of any kind of array', function()
    local tracks = llx.Table{name = 'Song'}
    tracks:insert(Track())
    expect(#MidiFile{tracks = tracks}.tracks).to.be_equal_to(1)
    expect(#MidiFile(1, 96, tracks).tracks).to.be_equal_to(1)
    expect(pcall(MidiFile, 1, 480, 'song.mid')).to.be_false()
  end)

  it('should be the List that is given but a copy of a table', function()
    local list, array = llx.List{Track()}, {Track()}
    expect(rawequal(MidiFile{tracks = list}.tracks, list)).to.be_true()
    local file = MidiFile{tracks = array}
    expect(rawequal(file.tracks[1], array[1])).to.be_true()
    file.tracks:insert(Track())
    expect(#array).to.be_equal_to(1)
  end)
end)

describe('MidiFileEqualityTests', function()
  it('should consider identical MidiFiles equal', function()
    local a = MidiFile(1, 96)
    local b = MidiFile(1, 96)
    expect(a == b).to.be_truthy()
  end)

  it('should consider MidiFiles with different formats unequal', function()
    local a = MidiFile(0, 96)
    local b = MidiFile(1, 96)
    expect(a == b).to.be_falsy()
  end)

  it('should consider MidiFiles with different ticks unequal', function()
    local a = MidiFile(1, 96)
    local b = MidiFile(1, 480)
    expect(a == b).to.be_falsy()
  end)

  it('should consider MidiFiles with identical tracks equal', function()
    local a = MidiFile(1, 96)
    table.insert(a.tracks, Track {
      NoteBeginEvent(0, 0, 60, 100),
      NoteEndEvent(96, 0, 60, 0),
      EndOfTrackEvent(0, {}),
    })
    local b = MidiFile(1, 96)
    table.insert(b.tracks, Track {
      NoteBeginEvent(0, 0, 60, 100),
      NoteEndEvent(96, 0, 60, 0),
      EndOfTrackEvent(0, {}),
    })
    expect(a == b).to.be_truthy()
  end)

  it('should consider MidiFiles with different track counts unequal', function()
    local a = MidiFile(1, 96)
    table.insert(a.tracks, Track { NoteBeginEvent(0, 0, 60, 100) })
    local b = MidiFile(1, 96)
    expect(a == b).to.be_falsy()
  end)

  it('should consider SMPTE MidiFiles with identical timing equal', function()
    local a = MidiFile(1, 96)
    a:set_smpte_timing(25, 40)
    local b = MidiFile(1, 96)
    b:set_smpte_timing(25, 40)
    expect(a == b).to.be_truthy()
  end)

  it('should consider SMPTE MidiFiles with different'
    .. ' frame rates unequal',
  function()
    local a = MidiFile(1, 96)
    a:set_smpte_timing(25, 40)
    local b = MidiFile(1, 96)
    b:set_smpte_timing(30, 40)
    expect(a == b).to.be_falsy()
  end)

  it('should reject ticks of zero', function()
    local ok = pcall(function() MidiFile(1, 0) end)
    expect(ok).to.be_falsy()
  end)

  it('should reject negative ticks', function()
    local ok = pcall(function() MidiFile(1, -1) end)
    expect(ok).to.be_falsy()
  end)

  it('should reject ticks exceeding 15-bit max', function()
    local ok = pcall(function() MidiFile(1, 0x8000) end)
    expect(ok).to.be_falsy()
  end)

  it('should accept ticks at boundaries', function()
    local mf1 = MidiFile(1, 1)
    expect(mf1.ticks).to.be_equal_to(1)
    local mf2 = MidiFile(1, 0x7FFF)
    expect(mf2.ticks).to.be_equal_to(0x7FFF)
  end)

  it('should reject ticks of zero with table constructor', function()
    local ok = pcall(function() MidiFile{format=1, ticks=0} end)
    expect(ok).to.be_falsy()
  end)

  it('should consider MidiFile equal after write-read round-trip', function()
    local original = MidiFile{format = 1, ticks = 96}
    table.insert(original.tracks, Track {
      NoteBeginEvent(0, 0, 60, 100),
      NoteEndEvent(96, 0, 60, 0),
      EndOfTrackEvent(0, {}),
    })

    local bytes = original:__tobytes()
    local tmp = io.tmpfile()
    tmp:write(bytes)
    tmp:seek('set', 0)
    local parsed = MidiFile.read(tmp)
    tmp:close()

    expect(original == parsed).to.be_truthy()
  end)
end)

describe('Playback events', function()
  local tempo, port = event.SetTempoEvent, event.PortChannelPrefixEvent

  local function expect_events(file, pattern, expected)
    local i = 0
    for seconds, played, tick, track, on_port in file:playback_events(pattern)
    do
      i = i + 1
      expect(math.abs(seconds - expected[i][1]) < 1e-9).to.be_true()
      expect(tostring(played)).to.be_equal_to(tostring(expected[i][2]))
      expect(tick).to.be_equal_to(expected[i][3])
      expect(track).to.be_equal_to(expected[i][4])
      expect(on_port).to.be_equal_to(expected[i][5])
    end
    expect(i).to.be_equal_to(#expected)
  end

  local function tracks()
    return {
      Track{tempo(0, 500000), tempo(100, 1000000), EndOfTrackEvent(100)},
      Track{NoteBeginEvent(0, 0, 60, 1), NoteEndEvent(100, 0, 60, 0)},
      Track{
        port(0, 1), NoteBeginEvent(50, 1, 62, 1), port(50, 2),
        NoteEndEvent(0, 1, 62, 0), EndOfTrackEvent(100),
      },
    }
  end

  it('should be in the order of ticks and tracks', function()
    local file = MidiFile{ticks = 100, tracks = tracks()}
    local expected = {
      {0, tempo(0, 500000), 0, 1, 0},
      {0, NoteBeginEvent(0, 0, 60, 1), 0, 2, 0},
      {0, port(0, 1), 0, 3, 1},
      {0.25, NoteBeginEvent(50, 1, 62, 1), 50, 3, 1},
      {0.5, tempo(100, 1000000), 100, 1, 0},
      {0.5, NoteEndEvent(100, 0, 60, 0), 100, 2, 0},
      {0.5, port(50, 2), 100, 3, 2},
      {0.5, NoteEndEvent(0, 1, 62, 0), 100, 3, 2},
      {1.5, EndOfTrackEvent(100), 200, 1, 0},
      {1.5, EndOfTrackEvent(100), 200, 3, 2},
    }
    expect_events(file, nil, expected)
    expect_events(file, 2, expected)  -- there are no patterns
    local _, first = file:playback_events()()
    expect(rawequal(first, file.tracks[1].events[1])).to.be_true()
  end)

  it('should give what a track has at a tick before the next one', function()
    local first, second = Track{}, Track{NoteBeginEvent(0, 1, 60, 1)}
    local expected = {}
    for i = 1, 20 do
      first.events[i] = NoteBeginEvent(0, 0, i, 1)
      expected[i] = {0, first.events[i], 0, 1, 0}
    end
    expected[21] = {0, second.events[1], 0, 2, 0}
    expect_events(MidiFile{tracks = {first, second}}, nil, expected)
  end)

  it('should have the port of their own track', function()
    local note = NoteBeginEvent(0, 0, 60, 1)
    local file = MidiFile{tracks = {
      Track{port(0, 1), port(0, {}), note}, Track{note}, Track{port(0, {})}}}
    expect_events(file, nil, {
      {0, port(0, 1), 0, 1, 1}, {0, port(0, {}), 0, 1, 1}, {0, note, 0, 1, 1},
      {0, note, 0, 2, 0}, {0, port(0, {}), 0, 3, 0},
    })
  end)

  it('should be those of one pattern in format 2', function()
    local file = MidiFile{format = 2, ticks = 100, tracks = tracks()}
    file.tracks[1].events[1].tempo = 250000  -- of another pattern
    expect_events(file, 2, {
      {0, NoteBeginEvent(0, 0, 60, 1), 0, 2, 0},
      {0.5, NoteEndEvent(100, 0, 60, 0), 100, 2, 0},
    })
    for track = 1, 3 do
      -- Lists count negative indexes from their end.
      for _, pattern in ipairs{track, track - 4} do
        local _, _, _, index = file:playback_events(pattern)()
        expect(index).to.be_equal_to(track)
      end
    end
    expect(pcall(file.playback_events, file)).to.be_false()
    expect(pcall(file.playback_events, file, 4)).to.be_false()
  end)

  it('should follow SMPTE time division', function()
    local file = MidiFile{tracks = tracks()}
    file:set_smpte_timing(25, 4)
    local last
    for seconds in file:playback_events() do last = seconds end
    expect(last).to.be_equal_to(2)
  end)

  it('should not follow changes to the tracks', function()
    local file = MidiFile{ticks = 100, tracks = tracks()}
    local times = {}
    for seconds, _, _, track in file:playback_events() do
      table.insert(times, string.format('%.2f', seconds))
      table.remove(file.tracks[track].events)
      file.tracks:insert(Track{tempo(0, 1)})
    end
    expect(table.concat(times, ' ')).to.be_equal_to(
      '0.00 0.00 0.00 0.25 0.50 0.50 0.50 0.50 1.50 1.50')
  end)

  it('should end', function()
    for _, file in ipairs{MidiFile(), MidiFile{tracks = tracks()}} do
      local next_event = file:playback_events()
      while next_event() do end
      expect(next_event()).to.be_nil()
    end
  end)
end)

describe('Texts', function()
  local tempo = event.SetTempoEvent
  local name, lyric = event.SequenceNameEvent, event.LyricEvent
  local marker, cue = event.MarkerEvent, event.CueEvent

  local function song()
    return MidiFile{ticks = 100, tracks = {
      Track{name(0, 'Song'), tempo(0, 500000), marker(100, 'A'),
        tempo(0, 1000000), marker(100, 'B')},
      Track{name(0, 'Voice'), NoteBeginEvent(50, 0, 60, 1), lyric(0, 'la'),
        lyric(50, 'li'), NoteEndEvent(150, 0, 60, 0), lyric(0, '')},
    }}
  end

  local function expect_texts(texts, expected)
    expect(#texts).to.be_equal_to(#expected)
    for i, text in ipairs(texts) do
      expect(text.text).to.be_equal_to(expected[i][1])
      expect(math.abs(text.seconds - expected[i][2]) < 1e-9).to.be_true()
      expect(text.tick).to.be_equal_to(expected[i][3])
      expect(text.track).to.be_equal_to(expected[i][4])
      expect(text.event:get_text()).to.be_equal_to(expected[i][1])
    end
  end

  it('should be listed in the order they are played', function()
    local file = song()
    local all = {
      {'Song', 0, 0, 1}, {'Voice', 0, 0, 2}, {'la', 0.25, 50, 2},
      {'A', 0.5, 100, 1}, {'li', 0.5, 100, 2}, {'B', 1.5, 200, 1},
      {'', 2, 250, 2},
    }
    expect_texts(file:get_texts(), all)
    expect_texts(file:get_texts(event.TextMetaEvent), all)
    expect(file == song()).to.be_true()
    local first = file:get_texts()[1].event
    expect(rawequal(first, file.tracks[1].events[1])).to.be_true()
    expect_texts(MidiFile():get_texts(), {})
    expect(file:get_texts():map(function(text) return text.text end)
      :sub(3, 6):concat(' ')).to.be_equal_to('la A li B')
  end)

  it('should be of the class that is asked for', function()
    local file = song()
    expect_texts(file:get_texts(marker),
      {{'A', 0.5, 100, 1}, {'B', 1.5, 200, 1}})
    expect_texts(file:get_texts(lyric),
      {{'la', 0.25, 50, 2}, {'li', 0.5, 100, 2}, {'', 2, 250, 2}})
    expect_texts(file:get_texts(cue), {})
    -- Classes derived from the one that is asked for count too.
    local Verse = llx.class 'Verse' : extends(lyric) {}
    file.tracks[1].events:insert(Verse(0, 'x'))
    file.tracks[1].events:insert(marker(0, 'C'))
    expect_texts(file:get_texts(Verse), {{'x', 1.5, 200, 1}})
    expect_texts(file:get_texts(lyric), {
      {'la', 0.25, 50, 2}, {'li', 0.5, 100, 2}, {'x', 1.5, 200, 1},
      {'', 2, 250, 2}})
    for _, wrong in ipairs{
      NoteBeginEvent, event.MetaEvent, event.SetTempoEvent, {}, 1, 'marker',
    } do
      local ok, message = pcall(function() file:get_texts(wrong) end)
      expect(ok).to.be_false()
      expect(message:match('test_midi_file%.lua:%d+: Class must be'))
        .to.be_truthy()
    end
  end)

  it('should be those of one pattern in format 2', function()
    local file = song()
    file.format = 2
    -- Without the tempo of the other pattern
    expect_texts(file:get_texts(lyric, 2),
      {{'la', 0.25, 50, 2}, {'li', 0.5, 100, 2}, {'', 1.25, 250, 2}})
    expect_texts(file:get_texts(nil, 1),
      {{'Song', 0, 0, 1}, {'A', 0.5, 100, 1}, {'B', 1.5, 200, 1}})
    for _, pattern in ipairs{0, 3, 'x', 'none'} do
      if pattern == 'none' then pattern = nil end
      for _, get in ipairs{
        function() file:get_texts(lyric, pattern) end,
        function() file:get_duration(pattern) end,
        function() file:playback_events(pattern) end,
      } do
        local ok, message = pcall(get)
        expect(ok).to.be_false()
        expect(message:match('test_midi_file%.lua:%d+: Format 2 files need'))
          .to.be_truthy()
      end
    end
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
