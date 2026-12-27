-- test_note_pairing.lua
-- Unit tests for pairing notes by port and for quantizing overlapping notes

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local Note, Track = midi.Note, midi.Track
local on, off = event.NoteBeginEvent, event.NoteEndEvent
local port, END = event.PortChannelPrefixEvent, event.EndOfTrackEvent

_ENV = unit.create_test_env(_ENV)

-- 'port/start+duration:velocity' for each note
local function notes(track)
  local parts = {}
  for i, note in ipairs(track:get_notes()) do
    parts[i] = string.format('%d/%d+%d:%d',
      note.port, note.start, note.duration, note.velocity)
  end
  return table.concat(parts, ' ')
end

describe('Notes on different ports', function()
  local track = Track{
    on(0, 0, 60, 1), port(0, 1), on(10, 0, 60, 2), off(10, 0, 60, 0),
    port(0, 0), off(80, 0, 60, 0), END(0),
  }

  it('should be paired separately', function()
    expect(notes(track)).to.be_equal_to('0/0+100:1 1/10+10:2')
  end)

  it('should be built with their ports', function()
    expect(notes(Track.from_notes(track:get_notes())))
      .to.be_equal_to(notes(track))
    local note = Note(0, 1, 0, 60, 1, 0, true, 3)
    expect(note:clone() == note).to.be_true()
    expect(note == Note(0, 1, 0, 60, 1)).to.be_false()
  end)

  it('should be sliced separately', function()
    expect(notes(track:slice(15, 50))).to.be_equal_to('0/0+35:1 1/0+5:2')
  end)

  it('should keep their ports when quantized', function()
    expect(notes(track:quantize(8))).to.be_equal_to('0/0+100:1 1/8+10:2')
    local moved = Track{
      port(0, 0), on(6, 0, 60, 1), off(4, 0, 60, 0),
      port(1, 1), on(1, 0, 62, 2), off(4, 0, 62, 0),
    }:quantize(20)
    expect(notes(moved)).to.be_equal_to('0/0+4:1 1/20+4:2')
    -- The second note moves ahead of the event that selects its port.
    moved = Track{
      on(0, 1, 60, 1), port(5, 1), on(0, 0, 62, 2), off(4, 0, 62, 0),
      END(0),
    }:quantize(20)
    expect(notes(moved)).to.be_equal_to('0/0+9:1 1/0+4:2')
  end)
end)

describe('Quantizing overlapping notes of one pitch', function()
  local function quantized(grid, ...)
    return notes(Track.from_notes{...}:quantize(grid))
  end

  it('should not swap their ends', function()
    expect(quantized(100, Note(0, 100, 0, 60, 1), Note(49, 52, 0, 60, 2)))
      .to.be_equal_to('0/0+52:1 0/0+52:2')
  end)

  it('should shorten all those before', function()
    expect(quantized(100, Note(0, 100, 0, 60, 1), Note(10, 100, 0, 60, 2),
      Note(49, 62, 0, 60, 3)))
      .to.be_equal_to('0/0+62:1 0/0+62:2 0/0+62:3')
  end)

  it('should leave representable lengths alone', function()
    expect(quantized(10, Note(0, 100, 0, 60, 1), Note(50, 100, 0, 60, 2)))
      .to.be_equal_to('0/0+100:1 0/50+100:2')
    expect(quantized(10, Note(0, 100, 0, 60, 1), Note(50, 20, 0, 61, 2)))
      .to.be_equal_to('0/0+100:1 0/50+20:2')
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
