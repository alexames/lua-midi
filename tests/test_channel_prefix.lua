-- test_channel_prefix.lua
-- Unit tests for keeping MIDI Channel Prefix events with their text

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local Track = midi.Track
local on, off = event.NoteBeginEvent, event.NoteEndEvent
local prefix, END = event.PrefixAssignmentEvent, event.EndOfTrackEvent
local text, name = event.TextEvent, event.TrackInstrumentNameEvent

_ENV = unit.create_test_env(_ENV)

local function expect_track(track, expected)
  expect(tostring(track)).to.be_equal_to(tostring(expected))
end

describe('Slicing', function()
  it('should repeat the instrument name of every channel', function()
    local track = Track{
      name(0, 'All'), prefix(0, 0), name(0, 'Old'), name(0, 'Piano'),
      prefix(0, 1), name(0, 'Bass'), on(10, 0, 60, 1), on(0, 1, 40, 1),
      off(10, 0, 60, 0), off(0, 1, 40, 0), END(0),
    }
    expect_track(track:slice(10), Track{
      name(0, 'All'), prefix(0, 0), name(0, 'Piano'), prefix(0, 1),
      name(0, 'Bass'), on(0, 0, 60, 1), on(0, 1, 40, 1),
      off(10, 0, 60, 0), off(0, 1, 40, 0), END(0),
    })
  end)

  it('should not give a prefix to a name without one', function()
    local track = Track{
      prefix(0, 1), name(0, 'Bass'), on(1, 1, 40, 1), off(1, 1, 40, 0),
      name(0, 'All'), text(10, 'end'), END(0),
    }
    expect_track(track:slice(5), Track{
      name(0, 'All'), prefix(0, 1), name(0, 'Bass'), text(7, 'end'), END(0),
    })
  end)
end)

describe('Merging', function()
  local named = Track{prefix(0, 3), name(0, 'A'), on(9, 3, 60, 1), END(0)}

  it('should not give a prefix to text without one', function()
    local merged = Track.merge{named, Track{text(0, 'B'), text(9, 'C')}}
    expect_track(merged, Track{
      text(0, 'B'), prefix(0, 3), name(0, 'A'), on(9, 3, 60, 1),
      text(0, 'C'), END(0),
    })
    local split = merged:split_channels()
    expect_track(split[1], Track{text(0, 'B'), text(9, 'C'), END(0)})
    expect_track(split[2], named)
  end)

  it('should keep text in place around channel events', function()
    local track = Track{
      prefix(0, 3), text(0, 'a'), on(0, 3, 60, 1), text(0, 'b'),
      prefix(0, 4), text(0, 'c'), on(0, 4, 60, 1), text(0, 'd'), END(0)}
    expect_track(Track.merge{track}, track)
  end)

  it('should keep the length of a track that ends in a prefix', function()
    expect(Track.merge{Track{prefix(7, 3)}}:get_length()).to.be_equal_to(7)
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
