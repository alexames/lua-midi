-- test_map_notes.lua
-- Unit tests for changing the notes of tracks and files in place

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local MidiFile, Note, Track = midi.MidiFile, midi.Note, midi.Track
local on, off = event.NoteBeginEvent, event.NoteEndEvent
local program, control = event.ProgramChangeEvent, event.ControllerChangeEvent
local port, prefix = event.PortChannelPrefixEvent, event.PrefixAssignmentEvent
local text, END = event.TextEvent, event.EndOfTrackEvent

_ENV = unit.create_test_env(_ENV)

-- Check what a track becomes with a function that changes notes in place
local function expect_mapped(track, change, expected)
  local before = tostring(track)
  local result = track:map_notes(function(note)
    change(note)
    return note
  end)
  expect(tostring(result)).to.be_equal_to(tostring(expected))
  expect(result == expected).to.be_true()
  expect(tostring(track)).to.be_equal_to(before)
end

describe('Changing notes', function()
  it('should keep everything if nothing changes', function()
    local track = Track{
      text(0, 'a'), port(0, 1), prefix(0, 3), text(0, 'b'), program(0, 0, 5),
      on(5, 0, 60, 1), on(0, 0, 60, 2), off(0, 0, 61, 0), on(5, 0, 60, 0),
      control(0, 0, 64, 127), off(0, 0, 60, 9), on(0, 0, 60, 3), port(0, 0),
      prefix(0, 2), control(1, 0, 64, 0),
      on(1, 0, 60, 4), END(5)}
    local notes = {}
    expect(track:map_notes(function(note)
      table.insert(notes, note)
      return note
    end) == track).to.be_true()
    local expected = track:get_notes()
    expect(#notes).to.be_equal_to(4)
    for i, note in ipairs(notes) do
      expect(note == expected[i]).to.be_true()
    end
    -- Notes without a port are on port 0.
    local on_port_0 =
      Track{on(0, 0, 60, 1), program(0, 0, 5), off(5, 0, 60, 0), END(0)}
    expect_mapped(on_port_0, function(note) note.port = nil end, on_port_0)
    -- A channel prefix without data has no effect, and other channel events
    -- end one as well.
    for _, other in ipairs{
        Track{prefix(0, {}), text(1, 'a'), END(0)},
        Track{prefix(0, 3), program(0, 0, 5), text(0, 'a'), END(0)}} do
      expect_mapped(other, function() end, other)
    end
  end)

  it('should keep the place of notes that sound different', function()
    local function track(first, second, velocity, last)
      return Track{
        on(0, 0, first, velocity), program(0, 0, 5), on(0, 0, second, velocity),
        control(9, 0, 64, 127), off(0, 0, first, 7), program(0, 0, 6), last,
        END(5)}
    end
    local simple = track(60, 64, 1, on(0, 0, 64, 0))
    expect_mapped(simple, function(note) note.velocity = 99 end,
      track(60, 64, 99, on(0, 0, 64, 0)))
    expect_mapped(simple, function(note)
      note.note_number = note.note_number + 2
    end, track(62, 66, 1, on(0, 0, 66, 0)))
    expect_mapped(simple, function(note) note.release_velocity = 7 end,
      track(60, 64, 1, off(0, 0, 64, 7)))
    expect_mapped(track(60, 64, 1, off(0, 0, 64, 0)),
      function(note) note.note_number = midi.percussion.cowbell end,
      track(56, 56, 1, off(0, 0, 56, 0)))
  end)

  it('should put moved notes after what is there', function()
    local track = Track{
      on(0, 0, 60, 1), control(4, 0, 64, 127), off(2, 0, 60, 5),
      control(4, 0, 64, 0), text(0, 'a'), program(0, 1, 9), on(0, 0, 62, 2),
      off(5, 0, 62, 0), END(0)}
    expect_mapped(track, function(note)
      if note.start == 0 then note.start, note.duration = 10, 2 end
    end, Track{
      control(4, 0, 64, 127), control(6, 0, 64, 0), text(0, 'a'),
      program(0, 1, 9), on(0, 0, 62, 2), on(0, 0, 60, 1), off(2, 0, 60, 5),
      off(3, 0, 62, 0), END(0)})
    -- They end before what is there.
    expect_mapped(track, function(note)
      if note.start == 0 then note.duration = 10 end
    end, Track{
      on(0, 0, 60, 1), control(4, 0, 64, 127), off(6, 0, 60, 5),
      control(0, 0, 64, 0), text(0, 'a'), program(0, 1, 9), on(0, 0, 62, 2),
      off(5, 0, 62, 0), END(0)})
    -- The track gets longer if needed.
    expect_mapped(Track{on(0, 0, 60, 1), off(4, 0, 60, 0), END(1)},
      function(note) note.start = 3 end,
      Track{on(3, 0, 60, 1), off(4, 0, 60, 0), END(0)})
  end)

  it('should put notes on other channels and ports', function()
    local track = Track{
      on(0, 0, 60, 1), program(0, 1, 9), control(4, 1, 64, 127),
      off(0, 0, 60, 0), END(1)}
    expect_mapped(track, function(note) note.channel = 1 end, Track{
      program(0, 1, 9), on(0, 1, 60, 1), off(4, 1, 60, 0),
      control(0, 1, 64, 127), END(1)})
    expect_mapped(track, function(note) note.port = 2 end, Track{
      program(0, 1, 9), port(0, 2), on(0, 0, 60, 1), off(4, 0, 60, 0),
      port(0, 0), control(0, 1, 64, 127), END(1)})
  end)

  it('should leave out notes', function()
    local track = Track{
      prefix(0, 0), on(0, 0, 60, 1), on(0, 0, 62, 2), text(1, 'a'),
      off(4, 0, 60, 0), control(0, 0, 7, 1), off(0, 0, 62, 0)}
    -- The text still has no channel prefix.
    local expected = Track{text(1, 'a'), control(4, 0, 7, 1), END(0)}
    for _, nothing in ipairs{false, 'nil'} do
      expect(track:map_notes(function()
        if nothing == 'nil' then return nil end
        return nothing
      end) == expected).to.be_true()
    end
    expect(track:map_notes(function(note)
      return note.velocity == 2 and note
    end) == Track{
      prefix(0, 0), on(0, 0, 62, 2), text(1, 'a'), control(4, 0, 7, 1),
      off(0, 0, 62, 0), END(0)}).to.be_true()
  end)

  it('should not give a channel prefix to later text', function()
    local track = Track{
      on(0, 0, 60, 1), prefix(1, 0), off(3, 0, 60, 0), text(1, 'a'),
      prefix(0, 0), on(0, 0, 62, 2), text(1, 'b'), off(9, 0, 62, 0), END(0)}
    expect_mapped(track, function(note)
      if note.start == 0 then note.duration = 1 end
    end, Track{
      on(0, 0, 60, 1), off(1, 0, 60, 0), text(4, 'a'), prefix(0, 0),
      on(0, 0, 62, 2), text(1, 'b'), off(9, 0, 62, 0), END(0)})
    expect_mapped(track, function(note)
      if note.start == 5 then note.start, note.duration = 8, 7 end
    end, Track{
      on(0, 0, 60, 1), prefix(1, 0), off(3, 0, 60, 0), text(1, 'a'),
      text(1, 'b'), on(2, 0, 62, 2), off(7, 0, 62, 0), END(0)})
    -- A note off without a note ended the prefix.
    expect_mapped(Track{
      on(0, 0, 60, 1), prefix(1, 3), off(1, 0, 62, 0), text(1, 'a'),
      off(1, 0, 60, 0), END(0)}, function(note) note.note_number = 62 end,
      Track{on(0, 0, 62, 1), text(3, 'a'), off(1, 0, 62, 0), END(0)})
    -- The same goes for system exclusive messages.
    local message = event.SystemExclusiveEvent
    expect(Track{
      on(0, 0, 60, 1), prefix(1, 3), off(1, 0, 60, 0), message(1, {1, 2}),
      END(0)}:map_notes(function() end) ==
      Track{message(3, {1, 2}), END(0)}).to.be_true()
    -- Text with the prefix is at the same tick.
    expect(Track{
      prefix(0, 3), text(1, 'a'), on(0, 0, 60, 1), text(0, 'b'),
      off(1, 0, 60, 0), END(0)}:map_notes(function() end) == Track{
      text(1, 'b'), prefix(0, 3), text(0, 'a'), END(1)}).to.be_true()
    -- This cannot be helped if it is needed before.
    expect(Track{
      prefix(0, 3), text(1, 'a'), on(0, 0, 60, 1), off(1, 0, 60, 0),
      text(1, 'b'), END(0)}:map_notes(function() end) == Track{
      prefix(0, 3), text(1, 'a'), text(2, 'b'), END(0)}).to.be_true()
  end)

  it('should end notes before others of their key start', function()
    -- Only the note numbers change, so events move no further than needed.
    expect_mapped(Track{
      on(0, 0, 60, 1), on(5, 0, 62, 2), control(0, 0, 64, 127),
      off(0, 0, 60, 0), off(5, 0, 62, 0), END(0)},
      function(note) note.note_number = 60 end, Track{
      on(0, 0, 60, 1), off(5, 0, 60, 0), on(0, 0, 60, 2),
      control(0, 0, 64, 127), off(5, 0, 60, 0), END(0)})
    expect_mapped(Track{
      on(0, 0, 60, 1), on(5, 0, 62, 2), off(4, 0, 60, 0), off(1, 0, 62, 0),
      END(0)},
      function(note)
        note.duration = 5
        note.note_number = 62
      end, Track{
      on(0, 0, 62, 1), off(5, 0, 62, 0), on(0, 0, 62, 2), off(5, 0, 62, 0),
      END(0)})
  end)

  it('should end notes without length before others start', function()
    expect_mapped(Track{
      on(5, 0, 60, 1), on(0, 0, 62, 2), off(0, 0, 60, 7), off(5, 0, 62, 8),
      END(0)}, function(note) note.note_number = 60 end, Track{
      on(5, 0, 60, 1), off(0, 0, 60, 7), on(0, 0, 60, 2), off(5, 0, 60, 8),
      END(0)})
    -- Those that were together before can stay as they were, whatever has
    -- ended already.
    local function track(first)
      return Track{
        on(5, 0, first, 1), off(0, 0, first, 7), on(0, 0, 62, 2),
        on(0, 0, 62, 3), program(0, 0, 5), off(0, 0, 62, 8), off(5, 0, 62, 9),
        END(0)}
    end
    expect_mapped(track(60), function(note) note.note_number = 62 end,
      track(62))
  end)

  it('should end notes before all others that start', function()
    -- The second and the third one trade places, as that one now ends first.
    expect_mapped(Track{
      on(0, 0, 60, 1), off(3, 0, 60, 6), on(2, 0, 60, 2), program(0, 0, 5),
      on(0, 0, 60, 3), off(1, 0, 60, 7), off(1, 0, 60, 8), on(1, 0, 60, 4),
      off(1, 0, 60, 9), END(0)}, function(note)
      if note.velocity == 4 then note.start = 5 end
      note.duration = ({5, 8, 7, 9})[note.velocity]
    end, Track{
      on(0, 0, 60, 1), off(5, 0, 60, 6), on(0, 0, 60, 3), program(0, 0, 5),
      on(0, 0, 60, 2), on(0, 0, 60, 4), off(7, 0, 60, 8), off(1, 0, 60, 7),
      off(1, 0, 60, 9), END(0)})
    expect_mapped(Track{
      on(0, 0, 62, 1), on(4, 0, 60, 2), off(1, 0, 60, 0), on(0, 0, 60, 3),
      off(0, 0, 62, 9), off(5, 0, 60, 8), END(0)}, function(note)
      note.note_number = 60
      if note.start == 4 then note.start = 5 end
    end, Track{
      on(0, 0, 60, 1), off(5, 0, 60, 9), on(0, 0, 60, 2), on(0, 0, 60, 3),
      off(1, 0, 60, 0), off(4, 0, 60, 8), END(0)})
    expect_mapped(Track{
      on(0, 0, 62, 1), on(5, 0, 60, 2), on(0, 0, 60, 3), off(0, 0, 62, 9),
      off(1, 0, 60, 0), off(4, 0, 60, 8), END(0)},
      function(note) note.note_number = 60 end, Track{
      on(0, 0, 60, 1), off(5, 0, 60, 9), on(0, 0, 60, 2), on(0, 0, 60, 3),
      off(1, 0, 60, 0), off(4, 0, 60, 8), END(0)})
    -- They still do so before all else at the tick if they are moved.
    expect_mapped(Track{
      on(0, 0, 60, 1), off(4, 0, 60, 0), control(1, 0, 64, 127),
      on(0, 0, 60, 2), off(5, 0, 60, 0), END(0)}, function(note)
      if note.start == 0 then note.duration = 5 end
    end, Track{
      on(0, 0, 60, 1), off(5, 0, 60, 0), control(0, 0, 64, 127),
      on(0, 0, 60, 2), off(5, 0, 60, 0), END(0)})
    -- Those that were together before can stay as they were.
    local track = Track{
      on(0, 0, 60, 1), on(5, 0, 60, 2), off(0, 0, 60, 9), off(5, 0, 60, 8),
      END(0)}
    expect_mapped(track, function() end, track)
    expect_mapped(track, function(note) note.note_number = 61 end, Track{
      on(0, 0, 61, 1), on(5, 0, 61, 2), off(0, 0, 61, 9), off(5, 0, 61, 8),
      END(0)})
  end)

  it('should let each note keep its velocities', function()
    -- A grace note and its main note come to start together.
    expect_mapped(Track{
      on(9, 0, 60, 69), off(1, 0, 60, 0), on(0, 0, 60, 99), off(10, 0, 60, 0),
      END(0)}, function(note)
      if note.start == 9 then note.start, note.duration = 10, 0 end
    end, Track{
      on(10, 0, 60, 69), off(0, 0, 60, 0), on(0, 0, 60, 99), off(10, 0, 60, 0),
      END(0)})
    -- So do two notes without length.
    expect_mapped(Track{
      on(0, 0, 60, 1), off(2, 0, 60, 11), on(3, 0, 60, 2), off(0, 0, 60, 22),
      END(0)}, function(note)
      if note.start == 0 then note.start, note.duration = 5, 0 end
    end, Track{
      on(5, 0, 60, 1), off(0, 0, 60, 11), on(0, 0, 60, 2), off(0, 0, 60, 22),
      END(0)})
    expect_mapped(Track{
      on(5, 0, 60, 1), off(0, 0, 60, 11), on(3, 0, 60, 2), off(2, 0, 60, 22),
      END(0)}, function(note) note.start, note.duration = 5, 0 end, Track{
      on(5, 0, 60, 1), off(0, 0, 60, 11), on(0, 0, 60, 2), off(0, 0, 60, 22),
      END(5)})
    -- Notes come to end together.
    expect_mapped(Track{
      on(0, 0, 60, 1), on(5, 0, 60, 2), control(5, 0, 64, 127),
      off(0, 0, 60, 11), off(2, 0, 60, 22), END(0)},
      function(note) note.duration = 10 - note.start end, Track{
      on(0, 0, 60, 1), on(5, 0, 60, 2), control(5, 0, 64, 127),
      off(0, 0, 60, 11), off(0, 0, 60, 22), END(2)})
    -- Of three, the last one comes to start second.
    expect_mapped(Track{
      on(0, 0, 60, 1), on(1, 0, 60, 2), on(1, 0, 60, 3), off(3, 0, 60, 11),
      off(1, 0, 60, 22), off(1, 0, 60, 33), END(0)}, function(note)
      if note.velocity == 2 then note.start = 4 end
      note.duration = 10 - note.start
    end, Track{
      on(0, 0, 60, 1), on(2, 0, 60, 3), on(2, 0, 60, 2), off(6, 0, 60, 11),
      off(0, 0, 60, 33), off(0, 0, 60, 22), END(0)})
    -- The second one comes to start first.
    expect_mapped(Track{
      on(0, 0, 60, 1), on(5, 0, 60, 2), off(5, 0, 60, 11), off(0, 0, 60, 22),
      END(0)}, function(note)
      if note.start == 0 then note.start, note.duration = 7, 3 end
    end, Track{
      on(5, 0, 60, 2), on(2, 0, 60, 1), off(3, 0, 60, 22), off(0, 0, 60, 11),
      END(0)})
    -- The second one comes to end first.
    expect_mapped(Track{
      on(0, 0, 60, 1), program(0, 0, 5), on(0, 0, 60, 2), off(5, 0, 60, 11),
      off(5, 0, 60, 22), END(0)}, function(note)
      if note.velocity == 1 then note.duration = 15 end
    end, Track{
      on(0, 0, 60, 2), program(0, 0, 5), on(0, 0, 60, 1), off(10, 0, 60, 22),
      off(5, 0, 60, 11), END(0)})
    -- Only the first one still lasts until the end.
    expect_mapped(Track{
      on(0, 0, 60, 1), on(0, 0, 60, 2), off(9, 0, 60, 0), off(0, 0, 60, 8),
      END(0)}, function(note) note.is_terminated = note.velocity == 2 end,
      Track{on(0, 0, 60, 2), on(0, 0, 60, 1), off(9, 0, 60, 8), END(0)})
  end)

  it('should not move other notes for that', function()
    local track = Track{
      on(0, 0, 60, 1), off(4, 0, 60, 0), on(6, 0, 60, 2), program(0, 0, 5),
      off(9, 0, 60, 0), END(0)}
    -- The start goes right before the one that has to come later.
    expect_mapped(track, function(note)
      if note.start == 0 then note.start, note.duration = 10, 5 end
    end, Track{
      on(10, 0, 60, 1), on(0, 0, 60, 2), program(0, 0, 5), off(5, 0, 60, 0),
      off(4, 0, 60, 0), END(0)})
    expect_mapped(track, function(note)
      if note.start == 0 then note.start, note.duration = 10, 10 end
    end, Track{
      on(10, 0, 60, 2), program(0, 0, 5), on(0, 0, 60, 1), off(9, 0, 60, 0),
      off(1, 0, 60, 0), END(0)})
  end)

  it('should not move notes that are in order', function()
    local track = Track{
      on(0, 0, 60, 1), off(5, 0, 60, 7), on(0, 0, 60, 2),
      control(0, 0, 64, 127), off(0, 0, 60, 8), END(9)}
    expect_mapped(track, function() end, track)
    -- A note without length ends after the program change.
    expect_mapped(Track{
      on(3, 0, 60, 1), program(0, 0, 5), off(0, 0, 60, 7), text(0, 'a'),
      on(3, 0, 60, 2), off(1, 0, 60, 8), END(0)}, function(note)
      if note.velocity == 2 then note.start, note.duration = 3, 0 end
    end, Track{
      on(3, 0, 60, 1), program(0, 0, 5), off(0, 0, 60, 7), text(0, 'a'),
      on(0, 0, 60, 2), off(0, 0, 60, 8), END(4)})
    -- The pedal holds the second note.
    expect_mapped(Track{
      on(0, 0, 60, 1), off(3, 0, 60, 7), on(2, 0, 60, 2),
      control(0, 0, 64, 127), off(0, 0, 60, 8), END(9)}, function(note)
      if note.velocity == 1 then note.duration = 5 end
    end, Track{
      on(0, 0, 60, 1), off(5, 0, 60, 7), on(0, 0, 60, 2),
      control(0, 0, 64, 127), off(0, 0, 60, 8), END(9)})
    -- Here it holds the first one.
    expect_mapped(Track{
      on(0, 0, 60, 1), on(5, 0, 60, 2), control(0, 0, 64, 127),
      off(0, 0, 60, 7), off(4, 0, 60, 8), on(1, 0, 60, 3), off(5, 0, 60, 9),
      END(0)}, function(note)
      if note.velocity == 3 then note.start, note.duration = 5, 10 end
    end, Track{
      on(0, 0, 60, 1), on(5, 0, 60, 2), control(0, 0, 64, 127),
      off(0, 0, 60, 7), on(0, 0, 60, 3), off(4, 0, 60, 8), off(6, 0, 60, 9),
      END(0)})
    -- It still does so when the second one loses its length.
    expect_mapped(Track{
      on(5, 0, 60, 1), control(0, 0, 64, 127), off(0, 0, 60, 7),
      on(0, 0, 60, 2), off(5, 0, 60, 8), END(0)}, function(note)
      if note.velocity == 2 then note.duration = 0 end
    end, Track{
      on(5, 0, 60, 1), control(0, 0, 64, 127), off(0, 0, 60, 7),
      on(0, 0, 60, 2), off(0, 0, 60, 8), END(5)})
    -- One of two notes that start did not have the number of the one that ends.
    for _, numbers in ipairs{{60, 61}, {61, 60}} do
      expect_mapped(Track{
        on(0, 0, 61, 1), on(5, 0, numbers[1], 2), on(0, 0, numbers[2], 3),
        off(0, 0, 61, 7), off(1, 0, numbers[1], 8), off(1, 0, numbers[2], 9),
        END(0)}, function(note) note.note_number = 60 end, Track{
        on(0, 0, 60, 1), off(5, 0, 60, 7), on(0, 0, 60, 2), on(0, 0, 60, 3),
        off(1, 0, 60, 8), off(1, 0, 60, 9), END(0)})
    end
  end)

  it('should put notes that are moved together in their order', function()
    expect_mapped(Track{
      on(0, 0, 60, 1), on(1, 0, 62, 2), off(4, 0, 60, 0), off(0, 0, 62, 0),
      END(0)}, function(note) note.start, note.duration = 3, 2 end, Track{
      on(3, 0, 60, 1), on(0, 0, 62, 2), off(2, 0, 60, 0), off(0, 0, 62, 0),
      END(0)})
    expect_mapped(Track{
      on(0, 0, 60, 1), on(0, 0, 62, 2), on(0, 0, 60, 3), off(5, 0, 60, 0),
      off(0, 0, 62, 0), off(0, 0, 60, 0), END(0)},
      function(note) note.start = 1 end, Track{
      on(1, 0, 60, 1), on(0, 0, 62, 2), on(0, 0, 60, 3), off(5, 0, 60, 0),
      off(0, 0, 62, 0), off(0, 0, 60, 0), END(0)})
  end)

  it('should keep the place of ends if only the start moves', function()
    expect_mapped(Track{
      on(0, 0, 60, 1), control(5, 0, 64, 0), off(0, 0, 60, 0), END(0)},
      function(note) note.start, note.duration = 2, 3 end, Track{
      on(2, 0, 60, 1), control(3, 0, 64, 0), off(0, 0, 60, 0), END(0)})
  end)

  it('should keep the ends of notes without length after their starts',
  function()
    local track = Track{
      on(0, 0, 60, 1), text(0, 'a'), on(0, 0, 62, 2), off(4, 0, 60, 7),
      off(1, 0, 62, 8), text(1, 'b'), END(0)}
    expect_mapped(track, function(note) note.duration = 0 end, Track{
      on(0, 0, 60, 1), off(0, 0, 60, 7), text(0, 'a'), on(0, 0, 62, 2),
      off(0, 0, 62, 8), text(6, 'b'), END(0)})
    expect_mapped(track, function(note)
      note.start = note.start + note.duration
      note.duration = 0
    end, Track{
      text(0, 'a'), on(4, 0, 60, 1), off(0, 0, 60, 7), on(1, 0, 62, 2),
      off(0, 0, 62, 8), text(1, 'b'), END(0)})
    expect_mapped(Track{on(0, 0, 60, 1), off(2, 0, 60, 7), END(5)},
      function(note) note.start, note.duration = 4, 0 end,
      Track{on(4, 0, 60, 1), off(0, 0, 60, 7), END(3)})
    -- Also where they meet another note
    expect_mapped(Track{
      on(0, 0, 61, 1), off(2, 0, 61, 0), on(3, 0, 60, 2), off(4, 0, 60, 0),
      END(0)}, function(note)
      if note.start == 0 then
        note.start, note.duration, note.note_number = 5, 0, 60
      end
    end, Track{
      on(5, 0, 60, 1), off(0, 0, 60, 0), on(0, 0, 60, 2), off(4, 0, 60, 0),
      END(0)})
    local short = Track{on(3, 0, 60, 1), text(0, 'a'), off(0, 0, 60, 0), END(1)}
    expect_mapped(short, function(note) note.velocity = 5 end,
      Track{on(3, 0, 60, 5), text(0, 'a'), off(0, 0, 60, 0), END(1)})
    expect_mapped(short, function(note) note.duration = 1 end,
      Track{on(3, 0, 60, 1), text(0, 'a'), off(1, 0, 60, 0), END(0)})
  end)

  it('should add note offs to notes that do not last until the end', function()
    local track = Track{on(2, 0, 60, 1), on(4, 0, 62, 2), END(4)}
    expect_mapped(track, function(note) note.velocity = 3 end,
      Track{on(2, 0, 60, 3), on(4, 0, 62, 3), END(4)})
    expect_mapped(track, function(note)
      note.duration = math.floor(note.duration / 2)
    end, Track{
      on(2, 0, 60, 1), off(4, 0, 60, 0), on(0, 0, 62, 2), off(2, 0, 62, 0),
      END(2)})
    -- If the track gets longer, the others keep their length.
    expect_mapped(track, function(note)
      if note.velocity == 2 then note.duration = 9 end
    end, Track{
      on(2, 0, 60, 1), on(4, 0, 62, 2), off(4, 0, 60, 0), END(5)})
    expect_mapped(track, function(note) note.is_terminated = true end, Track{
      on(2, 0, 60, 1), on(4, 0, 62, 2), off(4, 0, 60, 0), off(0, 0, 62, 0),
      END(0)})
    expect_mapped(
      Track{on(0, 0, 60, 1), off(5, 0, 60, 0), END(0)},
      function(note) note.is_terminated = false end,
      Track{on(0, 0, 60, 1), END(5)})
  end)

  it('should not let other note offs end notes', function()
    local track = Track{
      off(5, 0, 60, 1), off(0, 0, 61, 2), on(5, 0, 60, 1), off(5, 0, 60, 0),
      on(5, 0, 60, 0), END(0)}
    expect_mapped(track, function(note) note.duration = 9 end, Track{
      off(5, 0, 60, 1), off(0, 0, 61, 2), on(5, 0, 60, 1), off(9, 0, 60, 0),
      on(1, 0, 60, 0), END(0)})
    local ended = Track{
      on(0, 0, 60, 1), on(5, 0, 60, 0), off(5, 0, 60, 0), END(0)}
    expect_mapped(ended, function(note) note.duration = 4 end, Track{
      on(0, 0, 60, 1), on(4, 0, 60, 0), off(6, 0, 60, 0), END(0)})
    expect_mapped(track, function(note)
      note.start, note.duration = 4, 20
    end, Track{on(4, 0, 60, 1), off(1, 0, 61, 2), off(19, 0, 60, 0), END(0)})
    -- The other one is within the second note when the first has ended.
    expect_mapped(Track{
      on(0, 0, 60, 1), on(1, 0, 60, 2), off(1, 0, 60, 3), off(1, 0, 61, 4),
      off(1, 0, 60, 5), END(0)}, function(note) note.note_number = 61 end,
      Track{on(0, 0, 61, 1), on(1, 0, 61, 2), off(1, 0, 61, 3),
      off(2, 0, 61, 5), END(0)})
    expect_mapped(track, function(note)
      note.start, note.port = 4, 1
    end, Track{
      port(4, 1), on(0, 0, 60, 1), port(1, 0), off(0, 0, 60, 1),
      off(0, 0, 61, 2), port(4, 1), off(0, 0, 60, 0), port(11, 0),
      on(0, 0, 60, 0), END(0)})
  end)

  it('should be possible until the last note', function()
    local last
    local track = Track{
      on(0, 0, 60, 1), off(1, 0, 60, 0), on(3, 0, 62, 1), off(1, 0, 62, 0),
      on(5, 0, 64, 1), off(2, 0, 64, 0), END(0)}
    local legato = track:map_notes(function(note)
      if last then last.duration = note.start - last.start end
      last = note
      return note
    end)
    expect(legato == Track{
      on(0, 0, 60, 1), off(4, 0, 60, 0), on(0, 0, 62, 1), off(6, 0, 62, 0),
      on(0, 0, 64, 1), off(2, 0, 64, 0), END(0)}).to.be_true()
    -- They only need to be valid then.
    last = nil
    expect(track:map_notes(function(note)
      if last then last.duration = 1 end
      last = note
      note.duration = note.start < 10 and -1 or 2
      return note
    end) == track).to.be_true()
  end)

  it('should accept other notes in their place', function()
    local track = Track{on(1, 0, 60, 1), off(1, 0, 60, 0), END(0)}
    local other = Note(5, 2, 1, 70, 9, 3, true, 1)
    expect(track:map_notes(function() return other end) == Track{
      port(5, 1), on(0, 1, 70, 9), off(2, 1, 70, 3), END(0)}).to.be_true()
  end)

  it('should reject what is not a note', function()
    local track = Track{on(1, 0, 60, 1), off(1, 0, 60, 0), END(0)}
    local file = MidiFile{format = 1, ticks = 96, tracks = {track}}
    local function expect_error(pattern, transform)
      for _, target in ipairs{track, file} do
        local ok, message = pcall(function()
          target:map_notes(transform)
          return true
        end)
        expect(ok).to.be_false()
        -- The error is where this was called.
        expect(message:match('test_map_notes%.lua:%d+: ' .. pattern))
          .to.be_truthy()
      end
    end
    for _, wrong in ipairs{true, 5, 'note', {}, track} do
      expect_error('Expected a Note or nil', function() return wrong end)
    end
    local function changing(field, value)
      return function(note)
        note[field] = value
        return note
      end
    end
    expect_error('Note start must be a whole number', changing('start', -1))
    expect_error('Note duration must be a whole number',
      changing('duration', 0.5))
    expect_error('The velocity of a note must be 1%-127, got 0',
      changing('velocity', 0))
    for field, value in pairs{velocity = 128, channel = 16, note_number = -1,
        release_velocity = 1.5} do
      expect(pcall(track.map_notes, track, changing(field, value)))
        .to.be_false()
    end
  end)

  it('should apply to the tracks of a file', function()
    local function file(velocity)
      return MidiFile{format = 2, ticks = 97, tracks = {
        Track{on(0, 0, 60, velocity), off(5, 0, 60, 0), END(0)}, Track{END(0)},
        Track{on(0, 0, 60, velocity * 3), off(5, 0, 60, 0), END(0)}}}
    end
    local original = file(1)
    expect(original:map_notes(function(note, track)
      note.velocity = track * 5
      return note
    end) == file(5)).to.be_true()
    expect(original == file(1)).to.be_true()
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
