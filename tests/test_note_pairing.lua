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

  it('should end a note before the next one starts at its tick', function()
    local result = Track.from_notes{
      Note(0, 100, 0, 60, 1), Note(20, 180, 0, 60, 2, 5),
      Note(95, 200, 0, 60, 3), Note(98, 210, 0, 60, 4),
    }:quantize(100)
    expect(result == Track{
      on(0, 0, 60, 1), on(0, 0, 60, 2), off(100, 0, 60, 0),
      on(0, 0, 60, 3), on(0, 0, 60, 4), off(80, 0, 60, 5),
      off(120, 0, 60, 0), off(10, 0, 60, 0), END(0)}).to.be_true()
    -- It does not come ahead of what was before the note on already.
    result = Track{on(0, 0, 60, 1), off(100, 0, 60, 0),
      event.ControllerChangeEvent(0, 0, 64, 127), on(0, 0, 60, 2),
      off(100, 0, 60, 0)}
    expect(result:quantize(100) == Track{
      on(0, 0, 60, 1), off(100, 0, 60, 0),
      event.ControllerChangeEvent(0, 0, 64, 127), on(0, 0, 60, 2),
      off(100, 0, 60, 0), END(0)}).to.be_true()
  end)

  it('should leave the order of what it does not move together', function()
    local touching = Track{on(0, 0, 60, 1), on(100, 0, 60, 2),
      off(0, 0, 60, 3), off(100, 0, 60, 4), END(0)}
    expect(touching:quantize(100) == touching).to.be_true()
    expect(touching:quantize(100, {ends = true}) == touching).to.be_true()
    -- The first note ends at a pedal event, and the second moves away.
    local pedal = event.ControllerChangeEvent(0, 0, 64, 127)
    expect(Track{
      on(0, 0, 60, 1), on(400, 0, 60, 2), pedal, off(0, 0, 60, 0),
      off(400, 0, 60, 0)}:quantize(240) == Track{
        on(0, 0, 60, 1), event.ControllerChangeEvent(400, 0, 64, 127),
        off(0, 0, 60, 0), on(80, 0, 60, 2), off(400, 0, 60, 0), END(0)})
      .to.be_true()
  end)

  it('should not make a note run into one it did not overlap', function()
    -- The second note starts before the first one ends, but at its tick.
    expect(quantized(96, Note(0, 100, 0, 60, 1), Note(100, 100, 0, 60, 2)))
      .to.be_equal_to('0/0+96:1 0/96+100:2')
    expect(notes(Track{on(0, 0, 60, 1), on(100, 0, 60, 2), off(0, 0, 60, 0),
      off(100, 0, 60, 0)}:quantize(96)))
      .to.be_equal_to('0/0+96:1 0/96+100:2')
    -- Two notes are left out with their note offs.
    expect(Track{
      on(60, 0, 60, 1), on(10, 0, 60, 2), off(40, 0, 60, 0),
      off(10, 0, 60, 0), on(0, 0, 60, 3), off(80, 0, 60, 0)}:quantize(100)
      == Track{on(100, 0, 60, 3), off(80, 0, 60, 0), END(0)}).to.be_true()
    -- The second note is left out, but the first must not last longer.
    expect(quantized(100, Note(65, 10, 0, 60, 1), Note(65, 40, 0, 60, 2),
      Note(135, 65, 0, 60, 3))).to.be_equal_to('0/100+65:3')
    -- The second note never ends.
    expect(notes(Track{on(0, 0, 60, 1), on(50, 0, 60, 2), off(10, 0, 60, 0),
      on(10, 0, 60, 3), END(30)}:quantize(50)))
      .to.be_equal_to('0/0+50:1 0/50+50:2 0/50+50:3')
  end)

  it('should not let a note off without a note end one', function()
    local result = Track{
      off(120, 0, 60, 7), on(20, 0, 60, 1), off(50, 0, 60, 0)}:quantize(100)
    expect(result == Track{
      off(100, 0, 60, 7), on(0, 0, 60, 1), off(50, 0, 60, 0), END(0)})
      .to.be_true()
    result = Track{
      on(60, 0, 60, 1), off(30, 0, 60, 0), off(20, 0, 60, 7),
      off(10, 0, 61, 7)}:quantize(100)
    expect(result == Track{
      on(100, 0, 60, 1), off(20, 0, 61, 7), off(10, 0, 60, 0),
      off(0, 0, 60, 7), END(0)}).to.be_true()
    -- It need not follow a note that is left out, or one of another pitch.
    result = Track{
      on(60, 0, 61, 3), on(0, 0, 60, 1), off(10, 0, 60, 0), off(10, 0, 60, 7),
      on(10, 0, 60, 2), off(60, 0, 60, 0), off(20, 0, 61, 0)}:quantize(100)
    expect(result == Track{
      off(80, 0, 60, 7), on(20, 0, 61, 3), on(0, 0, 60, 2), off(60, 0, 60, 0),
      off(50, 0, 61, 0), END(0)}).to.be_true()
    -- It follows the end of the note before the ones that are left out.
    result = Track{
      on(95, 0, 60, 1), on(95, 0, 60, 2), off(1, 0, 60, 3), off(1, 0, 60, 4),
      off(0, 0, 60, 5), off(0, 0, 60, 6), on(0, 0, 60, 7)}:quantize(100)
    expect(result == Track{
      on(100, 0, 60, 1), off(96, 0, 60, 3), off(0, 0, 60, 5),
      off(0, 0, 60, 6), on(4, 0, 60, 7), END(0)}).to.be_true()
  end)

  it('should ignore notes that are left out', function()
    expect(Track{
      on(2, 0, 60, 1), on(2, 0, 60, 2), on(1, 0, 60, 3), off(0, 0, 60, 4),
    }:quantize(100) == Track{on(0, 0, 60, 2), on(0, 0, 60, 3), END(0)})
      .to.be_true()
  end)
end)

describe('Scaling the ticks of overlapping notes of one pitch', function()
  local track = Track{
    on(0, 0, 60, 1), on(95, 0, 60, 2), off(5, 0, 60, 3), on(0, 0, 60, 4),
    off(100, 0, 60, 5), off(0, 0, 60, 6), END(0)}

  it('should end a note before the next one starts at its tick', function()
    expect(track:scale_ticks(0.1) == Track{
      on(0, 0, 60, 1), off(10, 0, 60, 3), on(0, 0, 60, 2), on(0, 0, 60, 4),
      off(10, 0, 60, 5), off(0, 0, 60, 6), END(0)}).to.be_true()
    -- A note that gets no length has to start before it ends.
    expect(track:scale_ticks(0.001) == Track{
      on(0, 0, 60, 1), off(0, 0, 60, 3), on(0, 0, 60, 2),
      off(0, 0, 60, 5), on(0, 0, 60, 4), off(0, 0, 60, 6), END(0)})
      .to.be_true()
  end)

  it('should keep the order of the ends', function()
    expect(Track{
      on(0, 0, 60, 1), on(10, 0, 60, 2), on(86, 0, 60, 3), off(1, 0, 60, 4),
      off(1, 0, 60, 5), off(102, 0, 60, 6)}:scale_ticks(0.1) == Track{
        on(0, 0, 60, 1), on(1, 0, 60, 2), off(9, 0, 60, 4), off(0, 0, 60, 5),
        on(0, 0, 60, 3), off(10, 0, 60, 6), END(0)}).to.be_true()
    -- The first note ends at the tick where the third starts already.
    expect(Track{
      on(0, 0, 60, 1), on(10, 0, 60, 2), on(86, 0, 60, 3), off(0, 0, 60, 4),
      off(2, 0, 60, 5), off(102, 0, 60, 6)}:scale_ticks(0.1) == Track{
        on(0, 0, 60, 1), on(1, 0, 60, 2), off(9, 0, 60, 4), off(0, 0, 60, 5),
        on(0, 0, 60, 3), off(10, 0, 60, 6), END(0)}).to.be_true()
  end)

  it('should keep the order of what does not come together', function()
    expect(track:scale_ticks(1) == track).to.be_true()
    -- The notes overlap, but do not meet where the first one ends.
    local overlapping = Track{
      on(0, 0, 60, 1), on(50, 0, 60, 2),
      event.ControllerChangeEvent(50, 0, 64, 127), off(0, 0, 60, 0),
      off(50, 0, 60, 0), END(0)}
    expect(overlapping:scale_ticks(1) == overlapping).to.be_true()
    local touching = Track{
      on(0, 0, 60, 1), on(5, 0, 60, 2), off(0, 0, 60, 0), END(5)}
    expect(touching:scale_ticks(2) == Track{
      on(0, 0, 60, 1), on(10, 0, 60, 2), off(0, 0, 60, 0), END(10)})
      .to.be_true()
    expect(touching:scale_ticks(5):scale_ticks(0.2) == touching).to.be_true()
    expect(touching:scale_ticks(0.1) == Track{
      on(0, 0, 60, 1), on(1, 0, 60, 2), off(0, 0, 60, 0), END(0)})
      .to.be_true()
  end)

  it('should keep the prefix of text', function()
    local prefix, text = event.PrefixAssignmentEvent, event.TextEvent
    -- The first note off ends the prefix, so it is not moved.
    expect(Track{
      on(0, 0, 60, 1), on(96, 0, 60, 2), prefix(0, 5), text(0, 'five'),
      off(2, 0, 60, 0), text(9, 'all'), off(93, 0, 60, 0)}:scale_ticks(0.1)
      == Track{
        on(0, 0, 60, 1), on(10, 0, 60, 2), prefix(0, 5), text(0, 'five'),
        off(0, 0, 60, 0), text(1, 'all'), off(9, 0, 60, 0), END(0)})
      .to.be_true()
    -- Here two are moved, but not past the prefix.
    expect(Track{
      on(0, 0, 60, 1), on(5, 0, 60, 2), on(90, 0, 60, 3), prefix(0, 5),
      text(0, 'five'), on(1, 0, 60, 4), text(0, 'all'), off(1, 0, 60, 5),
      off(1, 0, 60, 6), off(100, 0, 60, 7), off(0, 0, 60, 8)}:scale_ticks(0.1)
      == Track{
        on(0, 0, 60, 1), on(1, 0, 60, 2), on(9, 0, 60, 3), prefix(0, 5),
        text(0, 'five'), off(0, 0, 60, 5), off(0, 0, 60, 6), on(0, 0, 60, 4),
        text(0, 'all'), off(10, 0, 60, 7), off(0, 0, 60, 8), END(0)})
      .to.be_true()
    -- The second note moves in between, so its text needs another prefix.
    expect(Track{
      on(5, 0, 60, 1), on(92, 0, 60, 2), prefix(1, 5), text(2, 'five'),
      off(5, 0, 60, 0), text(5, 'all'), off(90, 0, 60, 0)}:quantize(100)
      == Track{
        on(0, 0, 60, 1), prefix(98, 5), on(2, 0, 60, 2), prefix(0, 5),
        text(0, 'five'), off(0, 0, 60, 0), text(10, 'all'), off(93, 0, 60, 0),
        END(0)}).to.be_true()
  end)

  it('should put ends first on any port', function()
    expect(Track{
      port(0, 1), on(0, 0, 60, 1), on(95, 0, 60, 2), off(10, 0, 60, 3),
      off(90, 0, 60, 4), END(0)}:quantize(100, {ends = true})
      == Track{
        port(0, 1), on(0, 0, 60, 1), off(100, 0, 60, 3), on(0, 0, 60, 2),
        off(100, 0, 60, 4), END(0)}).to.be_true()
  end)

  it('should only move the ends of notes that come to meet', function()
    local pan = event.ControllerChangeEvent(0, 0, 10, 9)
    -- Two notes start where the first two end.
    expect(Track{
      on(0, 0, 60, 1), on(2, 0, 60, 2), on(0, 0, 60, 3), off(0, 0, 60, 4),
      off(1, 0, 60, 5)}:scale_ticks(0.1) == Track{
        on(0, 0, 60, 1), on(0, 0, 60, 2), off(0, 0, 60, 4), off(0, 0, 60, 5),
        on(0, 0, 60, 3), END(0)}).to.be_true()
    -- The first note ends before the second one starts already.
    expect(Track{
      on(95, 0, 60, 1), off(2, 0, 60, 2), on(3, 0, 60, 3), on(2, 0, 60, 4),
      off(2, 0, 60, 5), on(3, 0, 60, 6)}:scale_ticks(0.1) == Track{
        on(10, 0, 60, 1), off(0, 0, 60, 2), on(0, 0, 60, 3), off(0, 0, 60, 5),
        on(0, 0, 60, 4), on(1, 0, 60, 6), END(0)}).to.be_true()
    -- Another event keeps its port.
    expect(Track{
      on(0, 0, 60, 1), on(96, 0, 60, 2), port(0, 1), pan, port(0, 0),
      off(2, 0, 60, 3), off(100, 0, 60, 4)}:scale_ticks(0.1) == Track{
        on(0, 0, 60, 1), off(10, 0, 60, 3), on(0, 0, 60, 2), port(0, 1), pan,
        port(0, 0), off(10, 0, 60, 4), END(0)}).to.be_true()
    -- The notes have different channels.
    expect(Track{
      on(95, 0, 60, 1), on(0, 1, 60, 2), off(2, 0, 60, 3)}:scale_ticks(0.1)
      == Track{
        on(10, 0, 60, 1), on(0, 1, 60, 2), off(0, 0, 60, 3), END(0)})
      .to.be_true()
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
