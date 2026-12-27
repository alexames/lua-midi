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
    for _, length in ipairs{0, 1, 4, 5, 7, 9, 12, 17, 20, 24, 40, 1000,
        0xFFFFFFF, 0xFFFFFFFF} do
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
      Track{on(0, 0, 60, 1)})).to.be_equal_to(1)
  end)

  it('should be repaired without an End of Track event', function()
    local notes = NOTE .. NOTE .. NOTE
    local expected = Track{on(0, 0, 60, 1), on(0, 0, 60, 1), on(0, 0, 60, 1)}
    for _, length in ipairs{0, 6, 13, 0xFFFFFFFF} do
      expect(#expect_tracks(file(1, chunk(notes, length)), expected) > 0)
        .to.be_true()
    end
    for _, length in ipairs{0, 4, 6, 28, 0xFFFFFFFF} do
      expect(#expect_tracks(
        file(2, chunk(notes, length), chunk(body)), expected, whole))
        .to.be_equal_to(1)
    end
    -- Nothing tells whether what follows belongs to the track.
    expect(#expect_tracks(file(1, chunk(notes, 4)), Track{on(0, 0, 60, 1)}))
      .to.be_equal_to(1)
  end)

  it('should not mistake text for a track', function()
    local text = '\0\255\1\5MTrk\0' .. body
    local expected =
      Track{event.TextEvent(0, 'MTrk\0'), on(0, 0, 60, 1), END(0)}
    expect(#expect_tracks(file(1, chunk(text), '\0'), expected))
      .to.be_equal_to(0)
    expect(#expect_tracks(file(2, chunk(text), 'XF-1' .. uint32(1) .. '\1',
      chunk(text)), expected, expected)).to.be_equal_to(0)
  end)

  it('should not make up events from what follows', function()
    local one = Track{on(0, 0, 60, 1)}
    local data = file(2, chunk(NOTE), 'X\163IH' .. uint32(2) .. 'ab',
      chunk(body))
    expect(MidiFile.from_bytes(data).tracks[1] == one).to.be_true()
    expect_tracks(data, one, whole)
    expect_tracks(file(2, chunk(NOTE), 'MTr'), one)
    expect_tracks(file(2, chunk(NOTE), 'XFIH' .. uint32(900) .. 'abc',
      chunk(body)), one, whole)
    expect_tracks(file(1, chunk(''), '\0\0\0\0'), Track{})
  end)

  it('should not search the data of a sound file for tracks', function()
    for _, data in ipairs{
      file(1, chunk('\0\144MTrk\0\0\60\1' .. END_BYTES)),
      file(2, chunk(body .. '\0\255\1\5MTrk\0'), chunk(body)),
    } do
      local result, warnings = MidiFile.from_bytes(data, LENIENT)
      expect(result == MidiFile.from_bytes(data)).to.be_true()
      expect(#warnings).to.be_equal_to(0)
    end
  end)

  it('should not read a cut event into a track of unset length', function()
    expect_tracks(file(3, chunk(NOTE .. '\0\144', 0xFFFFFFFF),
      chunk(body, 0xFFFFFFFF), chunk(body, 0xFFFFFFFF)),
      Track{on(0, 0, 60, 1)}, whole, whole)
  end)

  it('should keep text that looks like a track', function()
    local TEXT = '\0\255\1\5MTrk\0'
    local text = event.TextEvent(0, 'MTrk\0')
    local note = on(0, 0, 60, 1)
    expect_tracks(file(1, chunk(TEXT .. NOTE), '\0'), Track{text, note})
    local data = file(2, chunk(body), chunk(NOTE .. TEXT .. NOTE .. body))
    expect_tracks(string.sub(data, 1, -3), whole,
      Track{note, text, note, note})
    expect_tracks(file(2, chunk(NOTE .. TEXT .. NOTE), '\1\2',
      chunk(body)), Track{note, text, note}, whole)
    expect_tracks(file(2, chunk(''), 'X\207IH' .. uint32(2) .. 'ab',
      chunk(body)), Track{}, whole)
  end)

  it('should take linear time', function()
    local function expect_fast(part, count)
      local parts = {'MThd\0\0\0\6\0\1\255\255\0\96'}
      for i = 1, count do parts[i + 1] = part(count - i) end
      local data = table.concat(parts)
      local start = os.clock()
      MidiFile.from_bytes(data, LENIENT)
      expect(os.clock() - start < 5).to.be_true()
    end
    expect_fast(function()
      return 'MTrk\1\0\0\0' .. END_BYTES
    end, 12000)
    for _, length in ipairs{'\0\0\0\1', '\255\255\255\255'} do
      expect_fast(function(following)
        local rest = following * 15
        return 'MTrk' .. length .. '\0\255\1' .. string.char(
          128 + math.floor(rest / 0x200000) % 128,
          128 + math.floor(rest / 0x4000) % 128,
          128 + math.floor(rest / 0x80) % 128, rest % 128)
      end, 6000)
    end

    local count = 3000
    local run = string.rep('AAAA\0\0\0\0', 4 * count) .. '\1'
    local parts = {'MThd\0\0\0\6\0\1\255\255\0\96'}
    for i = 1, count do
      table.insert(parts, 'MTrk' .. uint32(8 * (count - i)))
    end
    local start = os.clock()
    MidiFile.from_bytes(table.concat(parts) .. run, LENIENT)
    expect(os.clock() - start < 5).to.be_true()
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

describe('Reading a damaged file by name', function()
  it('should return the warnings too', function()
    local name = os.tmpname()
    local handle = assert(io.open(name, 'wb'))
    handle:write(file(1, chunk(NOTE .. END_BYTES, 3)))
    handle:close()
    local result, warnings = MidiFile.read(name, LENIENT)
    os.remove(name)
    expect(result.tracks[1] == whole).to.be_true()
    expect(#warnings).to.be_equal_to(1)
  end)
end)

describe('Warnings', function()
  it('should tell about data before the first track', function()
    for _, junk in ipairs{'\1\2', 'XFIH\1\0\0\0'} do
      local warnings =
        expect_tracks(file(1, junk, chunk(NOTE .. END_BYTES)), whole)
      expect(#warnings).to.be_equal_to(1)
      expect(warnings[1].message)
        .to.be_equal_to('Skipped data that is not a chunk')
    end
  end)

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
    expect(lines[4]:find(
      '^2 Track ends at an unreadable event: Unexpected end') ~= nil)
      .to.be_true()
    expect(lines[5]).to.be_equal_to('nil Expected 3 tracks, found 2')
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
