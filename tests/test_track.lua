-- test_track.lua
-- Unit tests for midi.track

local llx = require 'llx'
local unit = require 'llx.unit'

local Track = require 'lua-midi.track'.Track
local NoteBeginEvent = require 'lua-midi.event'.NoteBeginEvent
local NoteEndEvent = require 'lua-midi.event'.NoteEndEvent

_ENV = unit.create_test_env(_ENV)

describe('TrackTests', function()
  it('should construct empty track with zero events', function()
    local track = Track()
    expect(#track.events).to.be_equal_to(0)
  end)

  it('should include Track in tostring when track has events', function()
    local e = NoteBeginEvent(0, 0, 60, 100)
    local track = Track { e }
    local str = tostring(track)
    expect(str:match('Track{events={')).to.be_truthy()
  end)

  it('should include NoteBeginEvent in tostring'
    .. ' when track has events',
  function()
    local e = NoteBeginEvent(0, 0, 60, 100)
    local track = Track { e }
    local str = tostring(track)
    expect(str:match('NoteBeginEvent')).to.be_truthy()
  end)

  it('should write MTrk header and correct length', function()
    local buffer = {}
    local file = { write = function(_, s) table.insert(buffer, s) end }
    local e = NoteBeginEvent(0, 0, 60, 100)
    local track = Track { e }
    track:write(file)
    local out = table.concat(buffer)
    -- MTrk header (4 bytes) + length (4 bytes) + event data
    expect(out:sub(1, 4)).to.be_equal_to('MTrk')
    -- NoteBeginEvent(0, 0, 60, 100) =
    --   delta(1) + command(1) + note(1) + velocity(1) = 4 bytes
    -- End of Track, added on write = delta(1) + FF 2F 00 (3) = 4 bytes
    -- Track length should be 8, stored as big-endian UInt32
    expect(out:byte(5)).to.be_equal_to(0)
    expect(out:byte(6)).to.be_equal_to(0)
    expect(out:byte(7)).to.be_equal_to(0)
    expect(out:byte(8)).to.be_equal_to(8)
    -- Total output: 4 (MTrk) + 4 (length) + 8 (events) = 16 bytes
    expect(#out).to.be_equal_to(16)
  end)
end)

describe('TrackEventsTests', function()
  local note_on = NoteBeginEvent(0, 0, 60, 100)
  local note_off = NoteEndEvent(96, 0, 60, 0)

  it('should be a List however the track is created', function()
    for _, track in ipairs{Track(), Track{note_on}, Track(llx.List{note_on}),
        Track{note_on}:clone()} do
      local count = #track.events
      track.events:insert(note_off)
      expect(#track.events).to.be_equal_to(count + 1)
      expect(track.events[count + 1] == note_off).to.be_true()
    end
  end)

  it('should be the elements of any kind of array', function()
    local named = llx.Table{name = 'Piano'}
    named:insert(note_on)
    named:insert(note_off)
    local callable = setmetatable(
      {note_on, note_off}, {__call = function() end})
    for _, events in ipairs{named, callable, {note_on, note_off, nil, 1}} do
      expect(#Track(events).events).to.be_equal_to(2)
      expect(Track(events) == Track{note_on, note_off}).to.be_true()
    end
    for _, events in ipairs{'Piano', 1, true, function() end} do
      expect(pcall(Track, events)).to.be_false()
    end
  end)

  it('should be the elements that ipairs gives', function()
    -- Since Lua 5.3 those include what __index gives.
    local lazy = setmetatable({note_on}, {__index = function(_, i)
      return i == 2 and note_off or nil
    end})
    local count = 0
    for _ in ipairs(lazy) do count = count + 1 end
    expect(#Track(lazy).events).to.be_equal_to(count)
  end)

  it('should be the List that is given but a copy of a table', function()
    local list = llx.List{note_on}
    expect(rawequal(Track(list).events, list)).to.be_true()
    local array = {note_on}
    local track = Track(array)
    expect(rawequal(track.events[1], note_on)).to.be_true()
    track.events:insert(note_off)
    expect(#array).to.be_equal_to(1)
  end)
end)

describe('TrackEqualityTests', function()
  it('should consider identical tracks equal', function()
    local a = Track {
      NoteBeginEvent(0, 0, 60, 100),
      NoteEndEvent(96, 0, 60, 0),
    }
    local b = Track {
      NoteBeginEvent(0, 0, 60, 100),
      NoteEndEvent(96, 0, 60, 0),
    }
    expect(a == b).to.be_truthy()
  end)

  it('should consider empty tracks equal', function()
    expect(Track() == Track()).to.be_truthy()
  end)

  it('should consider tracks with different events unequal', function()
    local a = Track { NoteBeginEvent(0, 0, 60, 100) }
    local b = Track { NoteBeginEvent(0, 0, 60, 127) }
    expect(a == b).to.be_falsy()
  end)

  it('should consider tracks with different lengths unequal', function()
    local a = Track { NoteBeginEvent(0, 0, 60, 100) }
    local b = Track {
      NoteBeginEvent(0, 0, 60, 100),
      NoteEndEvent(96, 0, 60, 0),
    }
    expect(a == b).to.be_falsy()
  end)
end)

describe('TrackCloneTests', function()
  it('should clone a track with equal events', function()
    local original = Track()
    table.insert(original.events, NoteBeginEvent(0, 0, 60, 100))
    table.insert(original.events, NoteEndEvent(480, 0, 60, 0))
    local copy = original:clone()
    expect(copy == original).to.be_truthy()
  end)

  it('should produce an independent track clone', function()
    local original = Track()
    table.insert(original.events, NoteBeginEvent(0, 0, 60, 100))
    local copy = original:clone()
    table.insert(copy.events, NoteEndEvent(480, 0, 60, 0))
    expect(#original.events).to.be_equal_to(1)
    expect(#copy.events).to.be_equal_to(2)
  end)

  it('should produce independent event clones within track', function()
    local original = Track()
    table.insert(original.events, NoteBeginEvent(0, 0, 60, 100))
    local copy = original:clone()
    copy.events[1].time_delta = 240
    expect(original.events[1].time_delta).to.be_equal_to(0)
  end)
end)

describe('Track names', function()
  local midi = require 'lua-midi'
  local event = midi.event
  local name = event.SequenceNameEvent
  local prefix = event.PrefixAssignmentEvent
  local note = event.NoteBeginEvent(0, 3, 60, 100)
  local END = event.EndOfTrackEvent

  it('should be read from the first name', function()
    expect(Track():get_name()).to.be_nil()
    expect(Track{
      event.TextEvent(0, 'a'), event.TrackInstrumentNameEvent(0, 'b'), note}
      :get_name()).to.be_nil()
    expect(Track{note, name(5, 'Bass'), name(0, 'b')}:get_name())
      .to.be_equal_to('Bass')
    expect(Track{name(0, '')}:get_name()).to.be_equal_to('')
    expect(Track{name(0, ' a\0b ')}:get_name()).to.be_equal_to(' a\0b ')
  end)

  it('should not be those of channels if there is another', function()
    local track = Track{
      prefix(0, 3), name(0, 'Bass'), prefix(0, 4), name(0, 'Lead'), note}
    expect(track:get_name()).to.be_equal_to('Bass')
    track.events:insert(name(0, 'Song'))
    expect(track:get_name()).to.be_equal_to('Song')
    -- A prefix lasts until the next channel event.
    track = Track{
      prefix(0, 3), name(0, 'Bass'), event.PortChannelPrefixEvent(0, 1),
      event.SystemExclusiveEvent(0, {1}), name(0, 'Slap'),
      event.ProgramChangeEvent(0, 3, 32), name(0, 'Song')}
    expect(track:get_name()).to.be_equal_to('Song')
  end)

  it('should stay the same in a part of the track', function()
    local track = Track{
      name(0, 'Song'), name(0, 'by me'), prefix(0, 3), name(0, 'Bass'),
      name(0, 'Slap'), note, name(9, 'Coda'), event.TextEvent(9, 'end')}
    for start, expected in pairs{'Song', [8] = 'Song', [9] = 'Coda',
        [10] = 'Coda'} do
      expect(track:slice(start):get_name()).to.be_equal_to(expected)
    end
    expect(track:slice(8) == Track{
      name(0, 'Song'), prefix(0, 3), name(0, 'Bass'), note,
      name(1, 'Coda'), event.TextEvent(9, 'end'), END(0)}).to.be_true()
    track:set_name('My Song')
    expect(track:slice(8):get_name()).to.be_equal_to('My Song')
  end)

  it('should be repeated in the parts of a file', function()
    local text, instrument = event.TextEvent, event.TrackInstrumentNameEvent
    local part = midi.MidiFile{ticks = 96, tracks = {
      Track{name(5, 'Song'), instrument(0, 'a'), instrument(0, 'b'),
        text(20, '')},
      Track{prefix(0, 3), name(0, 'Bass'), prefix(0, 4), name(0, 'Lead'),
        prefix(0, 3), name(0, 'Slap'), text(25, '')},
      Track{name(5, 'Drums'), text(20, '')},
      -- Those at the start replace earlier ones.
      Track{name(5, 'a'), instrument(0, 'b'), name(5, 'Coda'),
        instrument(0, 'Horn'), text(15, '')},
    }}:slice(10)
    expect(part.tracks[1] == Track{name(0, 'Song'), instrument(0, 'b'),
      text(15, ''), END(0)}).to.be_true()
    expect(part.tracks[2] == Track{prefix(0, 3), name(0, 'Bass'),
      prefix(0, 4), name(0, 'Lead'), prefix(15, 3), text(0, ''), END(0)})
      .to.be_true()
    expect(part.tracks[3]:get_name()).to.be_equal_to('Drums')
    expect(part.tracks[4] == Track{name(0, 'Coda'), instrument(0, 'Horn'),
      text(15, ''), END(0)}).to.be_true()
  end)

  it('should only be replaced by names of the same kind', function()
    local text, instrument = event.TextEvent, event.TrackInstrumentNameEvent
    local track = Track{
      name(0, 'Song'), instrument(0, 'Piano'), prefix(0, 3), name(0, 'Bass'),
      prefix(0, 4), name(0, 'Lead'), prefix(10, 3), name(0, 'Slap'),
      event.NoteEndEvent(5, 3, 60, 0), name(5, 'Coda'), text(10, '')}
    -- The name of channel 3 is replaced at the start, or one tick before it.
    for _, start in ipairs{10, 11} do
      expect(track:slice(start, 15) == Track{
        name(0, 'Song'), instrument(0, 'Piano'), prefix(0, 4),
        name(0, 'Lead'), prefix(0, 3), name(0, 'Slap'), END(15 - start)})
        .to.be_true()
    end
    -- That of the track leaves the others alone.
    expect(track:slice(20) == Track{
      instrument(0, 'Piano'), name(0, 'Coda'), prefix(0, 4), name(0, 'Lead'),
      prefix(0, 3), name(0, 'Slap'), text(10, ''), END(0)}).to.be_true()
  end)

  it('should be those of the right song in a part of joined files', function()
    local function song(title, part)
      return midi.MidiFile{ticks = 96, tracks = {
        Track{name(0, title), name(0, 'by me'), END(100)},
        Track{name(0, part), note, END(100)},
      }}
    end
    local joined = midi.MidiFile.concatenate{
      song('One', 'Piano'), song('Two', 'Drums')}
    for start, expected in pairs{[0] = 'One Piano', [99] = 'One Piano',
        [100] = 'Two Drums', [101] = 'Two Drums'} do
      local tracks = joined:slice(start).tracks
      expect(tracks[1]:get_name() .. ' ' .. tracks[2]:get_name())
        .to.be_equal_to(expected)
    end
  end)

  it('should be changed in place', function()
    local track = Track{note, name(5, 'a'), name(0, 'b')}
    track:set_name('Bass')
    expect(track == Track{note, name(5, 'Bass'), name(0, 'b')}).to.be_true()
    expect(track:get_name()).to.be_equal_to('Bass')
    track:set_name('')
    expect(track:get_name()).to.be_equal_to('')
  end)

  it('should be added at the start', function()
    local track, other = Track(), Track()
    track:set_name('a')
    other:set_name('b')
    expect(track == Track{name(0, 'a')}).to.be_true()

    local number = event.SetSequenceNumberEvent(0, 7)
    track = Track{number, event.TextEvent(9, 'b')}
    track:set_name('a')
    expect(track == Track{number, name(0, 'a'), event.TextEvent(9, 'b')})
      .to.be_true()

    -- The other events keep their times.
    track = Track{event.TextEvent(9, 'b'), note}
    track:set_name('a')
    expect(track == Track{name(0, 'a'), event.TextEvent(9, 'b'), note})
      .to.be_true()

    track = Track{prefix(0, 3), name(0, 'Bass'), note}
    track:set_name('Song')
    expect(track == Track{
      name(0, 'Song'), prefix(0, 3), name(0, 'Bass'), note}).to.be_true()
    expect(track:get_name()).to.be_equal_to('Song')
  end)

  it('should be strings', function()
    local track = Track{note}
    for _, invalid in ipairs{5, {65}, true, 'none'} do
      if invalid == 'none' then invalid = nil end
      local ok, message = pcall(function() track:set_name(invalid) end)
      expect(ok).to.be_false()
      expect(message:find('Name must be a string', 1, true)).to.be_truthy()
    end
    expect(track == Track{note}).to.be_true()
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
