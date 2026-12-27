-- test_input_validation.lua
-- Unit tests for rejecting values that could not be written

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local Note, Track = midi.Note, midi.Track

_ENV = unit.create_test_env(_ENV)

local function expect_error(message, fn, ...)
  local ok, err = pcall(fn, ...)
  expect(ok).to.be_false()
  expect(tostring(err):find(message, 1, true) ~= nil).to.be_true()
end

local INVALID_TICKS = {-1, 1.5, math.huge, 0 / 0, '1'}

describe('Building tracks', function()
  it('should reject invalid ticks', function()
    for _, tick in ipairs(INVALID_TICKS) do
      expect_error('Tick must be', Track.from_absolute,
        {{tick = tick, event = event.TextEvent(0, 'a')}})
      expect_error('Note start must be', Track.from_notes,
        {Note(tick, 1, 0, 60, 1)})
      expect_error('Note duration must be', Track.from_notes,
        {Note(0, tick, 0, 60, 1)})
    end
    expect_error('Tick must be', Track.from_absolute,
      {{event = event.TextEvent(0, 'a')}})
  end)

  it('should reject notes with velocity 0', function()
    expect_error('velocity', Track.from_notes, {Note(0, 1, 0, 60, 0)})
  end)
end)

describe('An assigned pitch bend', function()
  it('should be validated when written', function()
    local written = {}
    local file = {write = function(_, s) table.insert(written, s) end}
    for _, value in ipairs{1.5, -1, 16384} do
      local bend = event.PitchWheelChangeEvent(0, 0, 0)
      bend.value = value
      expect_error('Pitch bend', bend.write, bend, file)
    end
    expect(#written).to.be_equal_to(0)
  end)
end)

describe('SMPTE frames', function()
  it('should be below the frame rate', function()
    for rate, frames in pairs{[24] = 23, [25] = 24, [29.97] = 29, [30] = 29} do
      local offset =
        event.SMPTEOffsetEvent(0, {frames = frames, frame_rate = rate})
      expect(offset.frames).to.be_equal_to(frames)
      expect_error('SMPTE frames must be 0-' .. frames,
        event.SMPTEOffsetEvent, 0, {frames = frames + 1, frame_rate = rate})
      expect(midi.validate_smpte_frames(frames + 1, rate)).to.be_false()
    end
    expect(midi.validate_smpte_frames(29)).to.be_true()
  end)

  it('should be kept as they are in files', function()
    local offset = event.SMPTEOffsetEvent(0, {0, 0, 0, 29, 0})
    expect(offset.frames).to.be_equal_to(29)
    expect(offset:clone() == offset).to.be_true()
    local parts = {}
    offset:write({write = function(_, s) table.insert(parts, s) end})
    expect(table.concat(parts)).to.be_equal_to('\0\255\84\5\0\0\0\29\0')
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
