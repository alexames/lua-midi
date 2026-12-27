-- test_lenient_reading.lua
-- Unit tests for the end of tracks and for recovering damaged files

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local MidiFile, Track = midi.MidiFile, midi.Track
local on, END = event.NoteBeginEvent, event.EndOfTrackEvent

_ENV = unit.create_test_env(_ENV)

local LENIENT = {lenient = true}
local NOTE = '\0\144\60\1'
local END_BYTES = '\0\255\47\0'

local function uint32(n)
  return string.char(
    math.floor(n / 0x1000000) % 256, math.floor(n / 0x10000) % 256,
    math.floor(n / 0x100) % 256, n % 256)
end

local function chunk(data, length)
  return 'MTrk' .. uint32(length or #data) .. data
end

local function file(count, ...)
  return 'MThd\0\0\0\6\0\1\0' .. string.char(count) .. '\0\96'
    .. table.concat({...})
end

local function riff(data)
  local size = string.char(#data % 256, math.floor(#data / 256), 0, 0)
  return 'RIFF\0\0\0\0RMIDdata' .. size .. data
end

local whole = Track{on(0, 0, 60, 1), END(0)}

-- Reads leniently and compares the tracks; returns the warnings
local function expect_tracks(data, ...)
  local result, warnings = MidiFile.from_bytes(data, LENIENT)
  expect(#result.tracks).to.be_equal_to(select('#', ...))
  for i, track in ipairs{...} do
    expect(tostring(result.tracks[i])).to.be_equal_to(tostring(track))
  end
  return warnings
end

describe('Bytes after End of Track', function()
  it('should be ignored', function()
    for _, padding in ipairs{'\0', '\0\0', '\0\0\0', '\0\0\0\0\0\0', NOTE} do
      local data = file(2, chunk(NOTE .. END_BYTES .. padding),
        chunk(NOTE .. END_BYTES))
      local strict, warnings = MidiFile.from_bytes(data)
      expect(#strict.tracks).to.be_equal_to(2)
      expect(strict.tracks[1] == whole).to.be_true()
      expect(strict.tracks[2] == whole).to.be_true()
      expect(warnings).to.be_nil()
      expect(#expect_tracks(data, whole, whole)).to.be_equal_to(0)
    end
  end)
end)

describe('Truncated RIFF files', function()
  it('should be read leniently', function()
    local data = riff(file(2, chunk(NOTE .. END_BYTES),
      chunk(NOTE .. END_BYTES)))
    expect(#expect_tracks(data, whole, whole)).to.be_equal_to(0)
    local short = data:sub(1, -5)
    expect(pcall(MidiFile.from_bytes, short)).to.be_false()
    local warnings = expect_tracks(short, whole, Track{on(0, 0, 60, 1)})
    expect(#warnings).to.be_equal_to(1)
    expect(warnings[1].track).to.be_equal_to(2)
  end)
end)

describe('Wrong track lengths', function()
  local body = NOTE .. END_BYTES

  it('should not lose the track or those after it', function()
    for _, length in ipairs{0, 1, 4, 5, 7, 9, 12, 17, 20, 1000, 0xFFFFFFF} do
      local warnings = expect_tracks(
        file(3, chunk(body, length), chunk(body), chunk(body)),
        whole, whole, whole)
      expect(#warnings).to.be_equal_to(1)
      expect(warnings[1].track).to.be_equal_to(1)
      expect(warnings[1].message).to.be_equal_to('Track has a wrong length')
    end
  end)

  it('should be repaired in the last track', function()
    for _, length in ipairs{0, 4, 6, 9, 1000} do
      local warnings =
        expect_tracks(file(2, chunk(body), chunk(body, length)), whole, whole)
      expect(#warnings).to.be_equal_to(1)
      expect(warnings[1].track).to.be_equal_to(2)
    end
  end)

  it('should be found if the track is damaged too', function()
    expect_tracks(file(2, chunk(NOTE .. '\0\60\200\0', 50), chunk(body)),
      Track{on(0, 0, 60, 1), on(0, 0, 60, 127)}, whole)
  end)

  it('should ignore what follows the last track', function()
    expect(#expect_tracks(file(1, chunk(body), '\1\2MTrk\0\0\0\0'), whole))
      .to.be_equal_to(0)
    expect(#expect_tracks(file(1, chunk(NOTE), '\1\2\3'),
      Track{on(0, 0, 60, 1)})).to.be_equal_to(0)
  end)

  it('should skip chunks of other types', function()
    local other = 'XFIH' .. uint32(3) .. '\1\2\3'
    expect(#expect_tracks(
      file(2, other, chunk(body), other, other, chunk(body), other),
      whole, whole)).to.be_equal_to(0)
    expect_tracks(file(2, chunk(body), 'XFIH' .. uint32(900) .. '\1',
      chunk(body)), whole, whole)
  end)
end)

describe('Warnings', function()
  it('should tell what was repaired', function()
    local data = file(3,
      chunk('\0\144\60\200' .. '\0\255\81\1\1' .. '\0\249' .. END_BYTES),
      chunk(NOTE .. '\0\144'))
    local _, warnings = MidiFile.from_bytes(data, LENIENT)
    local lines = {}
    for i, warning in ipairs(warnings) do
      lines[i] = tostring(warning.track) .. ' ' .. warning.message
    end
    expect(#lines).to.be_equal_to(5)
    expect(lines[1]).to.be_equal_to('1 Data byte 0xC8 was read as 127')
    expect(lines[2]).to.be_equal_to('1 Meta event 0x51 has invalid data')
    expect(lines[3]).to.be_equal_to(
      '1 Undefined status byte 0xF9 was kept as an escape')
    expect(lines[4]:find('^2 Track ends at an unreadable event') ~= nil)
      .to.be_true()
    expect(lines[5]).to.be_equal_to('nil Expected 3 tracks, found 2')
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
