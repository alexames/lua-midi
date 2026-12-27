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

local function file_of_format(format, count, ...)
  return 'MThd\0\0\0\6\0' .. string.char(format) .. '\0'
    .. string.char(count) .. '\0\96' .. table.concat({...})
end

local function file(count, ...)
  return file_of_format(1, count, ...)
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
  local function read_with(rest)
    local data = file(2, chunk(NOTE .. END_BYTES .. rest),
      chunk(NOTE .. END_BYTES))
    local strict, warnings = MidiFile.from_bytes(data)
    expect(#strict.tracks).to.be_equal_to(2)
    expect(strict.tracks[1] == whole).to.be_true()
    expect(strict.tracks[2] == whole).to.be_true()
    expect(warnings).to.be_nil()
    return data, expect_tracks(data, whole, whole)
  end

  it('should be ignored', function()
    for _, padding in ipairs{'\0', '\0\0', '\0\0\0', '\0\0\0\0\0\0'} do
      local _, warnings = read_with(padding)
      expect(#warnings).to.be_equal_to(0)
    end
  end)

  it('should give a warning if they are not padding', function()
    for _, rest in ipairs{NOTE, '\0\0\1', '\255'} do
      local data, warnings = read_with(rest)
      expect(#warnings).to.be_equal_to(1)
      expect(warnings[1].track).to.be_equal_to(1)
      expect(warnings[1].message)
        .to.be_equal_to('Ignored data after the End of Track event')
      -- Also if another track is damaged
      warnings = expect_tracks(data:sub(1, -5), whole, Track{on(0, 0, 60, 1)})
      expect(#warnings).to.be_equal_to(2)
      expect(warnings[1].track).to.be_equal_to(1)
      expect(warnings[2].track).to.be_equal_to(2)
    end
  end)

  it('should not be confused with the data of that event', function()
    local data = file(1, chunk(NOTE .. '\0\255\47\1\7'))
    expect(#select(2, MidiFile.from_bytes(data, LENIENT))).to.be_equal_to(0)
  end)

  it('should give a warning if the length is wrong too', function()
    local sound = chunk(NOTE .. END_BYTES)
    local extended = NOTE .. END_BYTES .. '\0\0' .. NOTE
    local function expect_ignored(data, ...)
      local warnings = expect_tracks(data, ...)
      expect(#warnings).to.be_equal_to(2)
      expect(warnings[1].track).to.be_equal_to(1)
      expect(warnings[1].message).to.be_equal_to('Track has a wrong length')
      expect(warnings[2].track).to.be_equal_to(1)
      expect(warnings[2].message)
        .to.be_equal_to('Ignored data after the End of Track event')
    end
    expect_ignored(file(1, chunk(extended)):sub(1, -2), whole)
    expect_ignored(file(1, chunk(NOTE .. END_BYTES .. '\1', 0xFFFFFFFF)), whole)
    expect_ignored(file(1, chunk(extended, 0xFFFFFFFF)), whole)
    for _, length in ipairs{0, 4, 0xFFFFFFFF} do
      expect_ignored(file(2, chunk(extended, length), sound), whole, whole)
    end
    local warnings = expect_tracks(file(2, chunk(extended, 4)), whole)
    expect(#warnings).to.be_equal_to(3)
    expect(warnings[2].message)
      .to.be_equal_to('Ignored data after the End of Track event')
    -- Zeros are only padding, and what follows a track may be of any kind.
    local padded = NOTE .. END_BYTES .. '\0\0'
    local short = chunk(NOTE .. END_BYTES, 4)
    for _, result in ipairs{
      expect_tracks(file(1, chunk(padded, 0xFFFFFFFF)), whole),
      expect_tracks(file(1, chunk(padded, 11)):sub(1, -2), whole),
      expect_tracks(file(1, short, NOTE), whole),
      expect_tracks(file(2, chunk(padded, 4), sound), whole, whole),
      expect_tracks(file(2, short, 'XFIH\0\0\0\1a', sound), whole, whole),
    } do
      expect(#result).to.be_equal_to(1)
      expect(result[1].message).to.be_equal_to('Track has a wrong length')
    end
  end)

  it('should be ignored if another track is damaged', function()
    local damaged = chunk(NOTE .. END_BYTES, 4)
    local padded = chunk(NOTE .. END_BYTES .. '\0\0')
    local other = 'XFKM' .. uint32(16) .. chunk(NOTE .. END_BYTES)
    for _, warnings in ipairs{
      expect_tracks(file(2, damaged, padded), whole, whole),
      expect_tracks(file(2, damaged, padded, other), whole, whole),
      expect_tracks(file(3, damaged, padded, chunk(NOTE .. END_BYTES)),
        whole, whole, whole),
    } do
      expect(#warnings).to.be_equal_to(1)
      expect(warnings[1].message).to.be_equal_to('Track has a wrong length')
    end
  end)
end)

describe('More tracks than the header declares', function()
  it('should be ignored with a warning', function()
    local body = NOTE .. END_BYTES
    for _, first in ipairs{chunk(body), chunk(body, 4), chunk(body, 900)} do
      local data = file(1, first, chunk(body), 'XFIH\0\0\0\1a', chunk(body))
      local warnings = expect_tracks(data, whole)
      expect(warnings[#warnings].track).to.be_nil()
      expect(warnings[#warnings].message)
        .to.be_equal_to('Expected 1 tracks, ignored 2 more')
    end
    local warnings = expect_tracks(file(0, chunk(body)))
    expect(#warnings).to.be_equal_to(1)
    expect(warnings[1].message)
      .to.be_equal_to('Expected 0 tracks, ignored 1 more')
  end)

  it('should be counted whatever the lengths are', function()
    local body = NOTE .. END_BYTES
    local function expect_ignored(count, ...)
      local warnings = expect_tracks(file(1, ...), whole)
      expect(warnings[#warnings].message)
        .to.be_equal_to('Expected 1 tracks, ignored ' .. count .. ' more')
      return #warnings
    end
    -- The first track seems to end within the others, or after them.
    for _, length in ipairs{0, 4, 11, 16, 24, 40, 900, 0xFFFFFFFF} do
      expect(expect_ignored(
        2, chunk(body, length), chunk(body), chunk(body))).to.be_equal_to(2)
    end
    for _, length in ipairs{0, 4, 900, 0xFFFFFFFF} do
      expect(expect_ignored(
        2, chunk(body), chunk(body, length), chunk(body))).to.be_equal_to(1)
      expect(expect_ignored(
        2, chunk(body), chunk(body), chunk(body, length))).to.be_equal_to(1)
    end
    local other = 'XFKM' .. uint32(8 + #body) .. chunk(body)
    expect(expect_ignored(1, chunk(body), chunk(body), other))
      .to.be_equal_to(1)
    for _, junk in ipairs{
      '\1\2', '\1\2\3\4\0\0\0\1', '\1\2\3\4\0\0\0\16', 'XFIH\0\0\4\0',
    } do
      expect(expect_ignored(1, chunk(body), junk, chunk(body)))
        .to.be_equal_to(1)
    end
    -- Here the length is beyond the data of a track that cannot be read.
    local unreadable = file(1, chunk('\0\60\1' .. body, 900), chunk(body))
    local warnings = expect_tracks(unreadable, Track{})
    expect(#warnings).to.be_equal_to(2)
    expect(warnings[2].message)
      .to.be_equal_to('Expected 1 tracks, ignored 1 more')
    -- The text looks like a track.
    warnings =
      expect_tracks(file(0, chunk('\0\255\1\8MTrk\0\0\0\0' .. END_BYTES)))
    expect(#warnings).to.be_equal_to(1)
    expect(warnings[1].message)
      .to.be_equal_to('Expected 0 tracks, ignored 1 more')
    -- There is no track without a length.
    expect(#expect_tracks(file(1, chunk(body), 'MTrk'), whole))
      .to.be_equal_to(0)
  end)

  it('should be found after chunks of other types with wrong lengths',
  function()
    local body = NOTE .. END_BYTES
    local function count(length, data, ...)
      local warnings = expect_tracks(
        file(1, chunk(body), 'XFIH' .. uint32(length) .. data, ...), whole)
      expect(#warnings).to.be_equal_to(1)
      return tonumber(warnings[1].message
        :match('^Expected 1 tracks, ignored (%d+) more$'))
    end
    for length = 0, 17 do
      for zeros = 0, 3 do  -- as padding
        local track = chunk(body .. string.rep('\0', zeros))
        expect(count(length, 'ab', track)).to.be_equal_to(1)
        expect(count(length, 'ab', track, '\0\0')).to.be_equal_to(1)
      end
      expect(count(length, 'ab', chunk(body), chunk(body), chunk(body)))
        .to.be_equal_to(3)
    end
    expect(count(2, 'a', chunk(body))).to.be_equal_to(1)
    expect(count(1, '', chunk(body))).to.be_equal_to(1)
    expect(count(1, 'a\1', chunk(body, 900))).to.be_equal_to(1)
    -- What looks like the start of a track, but is not
    expect(count(4, 'MTrk\0', chunk(body))).to.be_equal_to(1)
    expect(count(9, 'MTrk\0\0\0\0', chunk(body))).to.be_equal_to(1)
    -- Whole tracks within a chunk are part of its data.
    for length = 18, 33 do
      expect(count(length, 'ab', chunk(body), chunk(body), chunk(body)))
        .to.be_equal_to(2)
    end
    expect(count(33, 'a' .. chunk(body) .. chunk(body), '\1', chunk(body)))
      .to.be_equal_to(1)
  end)

  it('should not be mistaken for the data of other chunks', function()
    local body = NOTE .. END_BYTES
    local other = 'XFKM' .. uint32(8 + #body) .. chunk(body)
    for _, rest in ipairs{'', '\r', 'FNRc\0\0\0\2a'} do
      expect(#expect_tracks(file(1, chunk(body), other, rest), whole))
        .to.be_equal_to(0)
    end
    expect(#expect_tracks(
      file(1, chunk(body), 'XFIH\0\0\0\0', other), whole)).to.be_equal_to(0)
    -- These would end after the chunk, but not with an End of Track event
    -- that does, or after the data.
    for _, rest in ipairs{
      uint32(8) .. 'MTrk' .. uint32(9) .. '\r', uint32(6) .. 'MTrk\0\0\0\0',
      uint32(16) .. 'MTrk' .. uint32(9) .. END_BYTES .. END_BYTES .. '\0\0\0',
      uint32(8) .. 'MTrk' .. uint32(6) .. END_BYTES,
      uint32(8) .. 'MTrk' .. uint32(5) .. END_BYTES .. '\1',
      uint32(8) .. 'MTrk' .. uint32(3) .. string.sub(END_BYTES, 1, 3),
    } do
      expect(#expect_tracks(file(1, chunk(body), 'XFKM' .. rest), whole))
        .to.be_equal_to(0)
    end
    -- Also if the track ends at an unreadable event
    expect(#expect_tracks(file(1, chunk('\0\60\1' .. body), other), Track{}))
      .to.be_equal_to(1)
    local warnings = expect_tracks(file(2, chunk(body), other), whole)
    expect(#warnings).to.be_equal_to(1)
    expect(warnings[1].message).to.be_equal_to('Expected 2 tracks, found 1')
  end)
end)

describe('A format that does not fit the tracks', function()
  local body = chunk(NOTE .. END_BYTES)

  it('should be read as 1', function()
    for _, case in ipairs{
      {file_of_format(0, 2, body, body), 2, 'Format 0 requires exactly 1 '
        .. 'track, but has 2 track(s)'},
      {file_of_format(0, 0), 0, 'Format 0 requires exactly 1 track, but '
        .. 'has 0 track(s)'},
      {file_of_format(7, 1, body), 1,
        'Invalid format number: 7 (must be 0, 1, or 2)'},
    } do
      local result, warnings = MidiFile.from_bytes(case[1], LENIENT)
      expect(result.format).to.be_equal_to(1)
      expect(#result.tracks).to.be_equal_to(case[2])
      expect(#warnings).to.be_equal_to(1)
      expect(warnings[1].track).to.be_nil()
      expect(warnings[1].message)
        .to.be_equal_to('Read as format 1: ' .. case[3])
      expect(MidiFile.from_bytes(result:__tobytes()) == result).to.be_true()
    end
  end)

  it('should be kept if it fits', function()
    for _, data in ipairs{
      file_of_format(0, 1, body), file_of_format(2, 2, body, body),
      file_of_format(2, 0),
    } do
      local result, warnings = MidiFile.from_bytes(data, LENIENT)
      expect(#warnings).to.be_equal_to(0)
      expect(result == MidiFile.from_bytes(data)).to.be_true()
    end
  end)
end)

describe('RIFF files in RIFF files', function()
  it('should be rejected', function()
    local data = riff(file(1, chunk(NOTE .. END_BYTES)))
    expect_tracks(data, whole)
    for _, options in ipairs{{}, LENIENT} do
      expect(pcall(MidiFile.from_bytes, riff(data), options)).to.be_false()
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
    expect(#warnings).to.be_equal_to(2)
    expect(warnings[1].track).to.be_equal_to(2)
    expect(warnings[2].message)
      .to.be_equal_to('RIFF file ends before its data chunk does')
  end)

  it('should be reported if only their size is wrong', function()
    local midi_data = file(1, chunk(NOTE .. END_BYTES))
    local function with_size(size)
      return (riff(midi_data)
        :gsub('data....', 'data' .. size .. '\0\0\0', 1))
    end
    expect(MidiFile.from_bytes(with_size('\30'))
      == MidiFile.from_bytes(midi_data)).to.be_true()
    expect(#midi_data).to.be_equal_to(30)
    expect(#expect_tracks(with_size('\30'), whole)).to.be_equal_to(0)
    for _, size in ipairs{'\31', '\32', '\200'} do
      local warnings = expect_tracks(with_size(size), whole)
      expect(#warnings).to.be_equal_to(1)
      expect(warnings[1].track).to.be_nil()
      expect(pcall(MidiFile.from_bytes, with_size(size))).to.be_false()
    end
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
    expect(#expect_tracks(file(1, chunk(body), '\1\2MTr'), whole))
      .to.be_equal_to(0)
    expect(#expect_tracks(file(1, chunk(body), '\1\2MTrk\0\0\0\0'), whole))
      .to.be_equal_to(1)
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
    for i, data in ipairs{
      file(1, chunk('\0\144MTrk\0\0\60\1' .. END_BYTES)),
      file(2, chunk(body .. '\0\255\1\5MTrk\0'), chunk(body)),
    } do
      local result, warnings = MidiFile.from_bytes(data, LENIENT)
      expect(result == MidiFile.from_bytes(data)).to.be_true()
      expect(#warnings).to.be_equal_to(i - 1)  -- text after the end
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
    -- Texts that are longer than all that follows
    local long = 'MTrk\0\255\255\255\0\255\1\255\255\255\127'
      .. string.rep('x', 1000)
    expect_fast(function() return long end, 6000)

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
  it('should tell about data between the tracks', function()
    local body = NOTE .. END_BYTES
    local warnings = expect_tracks(file(2, chunk(body), 'junk'), whole)
    expect(#warnings).to.be_equal_to(2)
    expect(warnings[1].message)
      .to.be_equal_to('Skipped data that is not a chunk')
    expect(warnings[2].message).to.be_equal_to('Expected 2 tracks, found 1')
    -- The type of a chunk can hold any printable characters.
    warnings = expect_tracks(
      file(2, chunk(body), 'a b \0\0\0\1x', chunk(body, 4)), whole, whole)
    expect(#warnings).to.be_equal_to(1)
    expect(warnings[1].message).to.be_equal_to('Track has a wrong length')
  end)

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
      chunk('\0\144\60\200' .. '\0\255\81\1\1' .. '\0\249'
        .. '\0\243\129' .. '\0\255\89\4\0\0\1\2' .. '\0\255\89\3\8\0\1'
        .. END_BYTES),
      chunk(NOTE .. '\0\144'))
    local result, warnings = MidiFile.from_bytes(data, LENIENT)
    local lines = {}
    for i, warning in ipairs(warnings) do
      lines[i] = tostring(warning.track) .. ' ' .. warning.message
    end
    expect(#lines).to.be_equal_to(8)
    expect(lines[1]).to.be_equal_to('1 Data byte 0xC8 was read as 127')
    expect(lines[2]).to.be_equal_to('1 Meta event 0x51 was read as empty '
      .. 'text: SetTempoEvent expects 0 or 3 data bytes, got 1')
    expect(lines[3]).to.be_equal_to(
      '1 Undefined status byte 0xF9 was kept as an escape')
    expect(lines[4]).to.be_equal_to('1 Data byte 0x81 was read as 127')
    expect(lines[5]).to.be_equal_to(
      '1 Meta event 0x59 was read without its last 2 bytes')
    expect(lines[6]:find(
      '^1 Meta event 0x59 was read as empty text: %u') ~= nil).to.be_true()
    expect(lines[7]:find(
      '^2 Track ends at an unreadable event: Unexpected end') ~= nil)
      .to.be_true()
    expect(lines[8]).to.be_equal_to('nil Expected 3 tracks, found 2')

    -- What was repaired can be written and read without being lenient.
    local repaired = MidiFile.from_bytes(result:__tobytes())
    expect(#repaired.tracks).to.be_equal_to(2)
    expect(repaired.tracks[1] == result.tracks[1]).to.be_true()
    expect(#select(2, MidiFile.from_bytes(result:__tobytes(), LENIENT)))
      .to.be_equal_to(0)
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
