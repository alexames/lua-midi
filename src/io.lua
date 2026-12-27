--- MIDI I/O Module.
-- This module provides low-level I/O functions for reading and writing
-- unsigned integers in big-endian format (network byte order).
-- These functions are used for reading/writing MIDI file headers and events.
--
-- @module lua-midi.io
-- @copyright 2024 Alexander Ames
-- @license MIT

local llx = require 'llx'
local compat = require 'llx.compat'

local band, bor = compat.band, compat.bor
local lshift, rshift = compat.lshift, compat.rshift

-- Names looked up in the module environment go through a function, which is
-- slow for those used on every event.
local assert, error, math, string, table = assert, error, math, string, table

-- Called directly, as llx looks up the methods of strings with a function
local byte, char = string.byte, string.char

-- Set up module environment
local _ENV, _M = llx.environment.create_module_environment()

--- Write a 32-bit unsigned integer to a file in big-endian byte order.
-- @param file file An open file handle for writing
-- @param i number The integer to write (0 <= i <= 0xFFFFFFFF)
function writeUInt32be(file, i)
  assert(i >= 0 and i <= 0xFFFFFFFF, 'writeUInt32be: value out of range')
  file:write(
    string.char(
      band(rshift(i, 24), 0xFF),
      band(rshift(i, 16), 0xFF),
      band(rshift(i, 8), 0xFF),
      band(i, 0xFF)))
end

--- Write a 32-bit unsigned integer to a file in little-endian byte order.
-- Used by the RIFF container of .rmi files.
-- @param file file An open file handle for writing
-- @param i number The integer to write (0 <= i <= 0xFFFFFFFF)
function writeUInt32le(file, i)
  assert(i >= 0 and i <= 0xFFFFFFFF, 'writeUInt32le: value out of range')
  file:write(
    string.char(
      band(i, 0xFF),
      band(rshift(i, 8), 0xFF),
      band(rshift(i, 16), 0xFF),
      band(rshift(i, 24), 0xFF)))
end

--- Write a 16-bit unsigned integer to a file in big-endian byte order.
-- @param file file An open file handle for writing
-- @param i number The integer to write (0 <= i <= 0xFFFF)
function writeUInt16be(file, i)
  assert(i >= 0 and i <= 0xFFFF, 'writeUInt16be: value out of range')
  file:write(
    string.char(
      band(rshift(i, 8), 0xFF),
      band(i, 0xFF)))
end

--- Write an 8-bit unsigned integer to a file.
-- @param file file An open file handle for writing
-- @param i number The integer to write (0 <= i <= 0xFF)
function writeUInt8be(file, i)
  assert(i >= 0 and i <= 0xFF, 'writeUInt8be: value out of range')
  file:write(char(i))
end

--- Read exactly n bytes from a file, or error on short/EOF read.
-- @param file file An open file handle for reading
-- @param n number The number of bytes to read
-- @return string The bytes read
-- @raise error if fewer than n bytes are available
-- @local
local function _read_bytes(file, n)
  local bytes = file:read(n)
  if not bytes or #bytes ~= n then
    error(compat.format(
      'Unexpected end of MIDI data (wanted %d bytes, got %d)',
      n, bytes and #bytes or 0), 3)
  end
  return bytes
end

--- Read one byte from a file.
-- @local
local function _read_byte(file)
  return byte(_read_bytes(file, 1), 1)
end

--- Read as many bytes from a file as there are, but not more than n.
-- Reads in bounded pieces, so that a corrupt length does not reserve memory
-- for data that is not there.
-- @local
local function _read_available(file, n)
  local parts = {}
  while n > 0 do
    local bytes = file:read(math.min(n, 65536))
    if not bytes or #bytes == 0 then break end
    parts[#parts + 1] = bytes
    n = n - #bytes
  end
  return table.concat(parts)
end

--- Read a run of bytes from a file.
-- @param file file An open file handle for reading
-- @param n number The number of bytes to read
-- @return string The bytes read
-- @raise error on unexpected EOF
function readBytes(file, n)
  -- The reader of a string knows how much is left. What is not enough is not
  -- read, as every event of a damaged file could ask for all that follows.
  local count = file.available and file:available()
  local bytes
  if not count or count >= n then
    bytes = _read_available(file, n)
    count = #bytes
  end
  if count ~= n then
    -- %d is limited to 31 bits in some versions of Lua.
    error(compat.format(
      'Unexpected end of MIDI data (wanted %.0f bytes, got %d)', n, count), 2)
  end
  return bytes
end

--- Read a run of bytes from a file, or as many of them as there are.
-- @param file file An open file handle for reading
-- @param n number The number of bytes to read
-- @return string The bytes read, fewer than n if the file ends first
function readAvailable(file, n)
  return _read_available(file, n)
end

--- Write a run of bytes to a file.
-- File handles report a failure by returning nil and a message. Writers
-- that return nothing at all are taken to have succeeded.
-- @param file file An open file handle for writing
-- @param bytes string The bytes to write
-- @raise error if the file reports a failure
function writeBytes(file, bytes)
  local ok, message = file:write(bytes)
  if not ok and message then error(message, 2) end
end

--- Read a 32-bit unsigned integer from a file in big-endian byte order.
-- @param file file An open file handle for reading
-- @return number The 32-bit integer value
-- @raise error on unexpected EOF
function readUInt32be(file)
  local a, b, c, d = byte(_read_bytes(file, 4), 1, 4)
  return bor(bor(lshift(a, 24), lshift(b, 16)), bor(lshift(c, 8), d))
end

--- Read a 32-bit unsigned integer from a file in little-endian byte order.
-- Used by the RIFF container of .rmi files.
-- @param file file An open file handle for reading
-- @return number The 32-bit integer value
-- @raise error on unexpected EOF
function readUInt32le(file)
  local a, b, c, d = byte(_read_bytes(file, 4), 1, 4)
  return a + b * 0x100 + c * 0x10000 + d * 0x1000000
end

--- Read a 16-bit unsigned integer from a file in big-endian byte order.
-- @param file file An open file handle for reading
-- @return number The 16-bit integer value
-- @raise error on unexpected EOF
function readUInt16be(file)
  local a, b = byte(_read_bytes(file, 2), 1, 2)
  return bor(lshift(a, 8), b)
end

--- Read an 8-bit unsigned integer from a file.
-- @param file file An open file handle for reading
-- @return number The 8-bit integer value
-- @raise error on unexpected EOF
function readUInt8be(file)
  return _read_byte(file)
end

--- Write a 14-bit value as two 7-bit bytes, LSB first.
-- Used by MIDI pitch bend and song position pointer.
-- @param file file An open file handle for writing
-- @param i number The value to write (0 <= i <= 16383)
function writeUInt14le(file, i)
  assert(i >= 0 and i <= 0x3FFF, 'writeUInt14le: value out of range')
  writeUInt8be(file, band(i, 0x7F))
  writeUInt8be(file, band(rshift(i, 7), 0x7F))
end

--- Read a 14-bit value from two 7-bit bytes, LSB first.
-- Used by MIDI pitch bend and song position pointer.
-- @param file file An open file handle for reading
-- @return number The 14-bit value (0-16383)
-- @raise error on unexpected EOF
function readUInt14le(file)
  local lsb = readUInt8be(file)
  local msb = readUInt8be(file)
  return bor(lshift(msb, 7), lsb)
end

--- Read a MIDI variable-length quantity (VLQ) from a file.
-- VLQ uses 7 bits per byte with MSB as continuation flag.
-- Used for both event time deltas and meta event data lengths.
-- @param file file An open file handle for reading
-- @return number The decoded value (0 to 0x0FFFFFFF)
-- @raise error on unexpected EOF, or if the quantity exceeds four bytes
function readVLQ(file)
  local value = 0
  for _ = 1, 4 do
    local next_byte = _read_byte(file)
    if next_byte < 0x80 then return value * 0x80 + next_byte end
    value = value * 0x80 + next_byte - 0x80
  end
  error('Variable-length quantity is longer than 4 bytes', 2)
end

--- Write a MIDI variable-length quantity (VLQ) to a file.
-- VLQ uses 7 bits per byte with MSB as continuation flag.
-- Used for both event time deltas and meta event data lengths.
-- @param file file An open file handle for writing
-- @param value number The value to encode (0 to 0x0FFFFFFF)
-- @raise error if the value is not an integer in that range
function writeVLQ(file, value)
  assert(value >= 0 and value <= 0x0FFFFFFF and value % 1 == 0,
    'writeVLQ: value out of range')
  if value <= 0x7F then  -- by far the most common case
    file:write(char(value))
    return
  end
  -- Emit continuation bytes as needed (MSB = 1).
  -- Each continuation byte carries 7 bits of the value with MSB set.
  -- Uses cascading if (not elseif) so all necessary bytes are written.
  if value > 0x1FFFFF then
    writeUInt8be(file, bor(band(rshift(value, 21), 0x7F), 0x80))
  end
  if value > 0x3FFF then
    writeUInt8be(file, bor(band(rshift(value, 14), 0x7F), 0x80))
  end
  writeUInt8be(file, bor(band(rshift(value, 7), 0x7F), 0x80))
  -- Final byte (MSB = 0)
  writeUInt8be(file, band(value, 0x7F))
end

--- Create a file-like reader over a string.
-- The returned object supports `read(n)`, returning nil at the end, and
-- `seek()`, returning the current offset. `available()` returns the number of
-- bytes left, and `limit(finish)` changes the offset to stop before.
-- @param bytes string The data to read
-- @param offset number Offset to start at (default 0)
-- @param finish number Offset to stop before (default: the end)
-- @return table A reader positioned at the offset
function string_reader(bytes, offset, finish)
  local position = offset or 0
  finish = finish or #bytes
  return {
    read = function(_, n)
      if position >= finish and n > 0 then return nil end
      local result =
        string.sub(bytes, position + 1, math.min(position + n, finish))
      position = position + #result
      return result
    end,
    seek = function()
      return position
    end,
    available = function()
      return finish - position
    end,
    limit = function(_, new_finish)
      finish = new_finish
    end,
  }
end

--- Create a counting writer that tallies bytes written without storing them.
-- The returned object has a file-like `write` method and a `count` field.
-- @return table A counting writer with write(self, s) and count fields
function counting_writer()
  return {
    count = 0,
    write = function(self, s)
      self.count = self.count + #s
    end,
  }
end

return _M
