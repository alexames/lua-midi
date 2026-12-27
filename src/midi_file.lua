--- MIDI File Module.
-- This module defines a `MidiFile` class for reading and writing MIDI files.
-- A MIDI file consists of a header (format, ticks per beat)
-- and a list of tracks.
-- Each track contains MIDI events, such as notes, control
-- changes, and metadata.
--
-- MIDI file formats:
--
-- * Format 0: Single track containing all MIDI data
-- * Format 1: Multiple tracks, played synchronously (most common)
-- * Format 2: Multiple independent patterns/sequences
--
-- @module lua-midi.midi_file
-- @copyright 2024 Alexander Ames
-- @license MIT
-- @usage
-- local midi_file = require 'lua-midi.midi_file'
--
-- -- Read an existing MIDI file
-- local song = midi_file.MidiFile.read('song.mid')
-- print(song:get_format_name())
-- print('Tracks:', #song.tracks)
--
-- -- Create a new MIDI file
-- local new_song = midi_file.MidiFile{format=1, ticks=480}
-- new_song:write('output.mid')

local llx = require 'llx'
local compat = require 'llx.compat'
local arguments = require 'lua-midi.arguments'
local channel_states = require 'lua-midi.channel_states'
local midi_io = require 'lua-midi.io'
local midi_event = require 'lua-midi.event'
local event_map = require 'lua-midi.event_map'
local measure_map = require 'lua-midi.measure_map'
local playback_state = require 'lua-midi.playback_state'
local sysex = require 'lua-midi.sysex'
local midi_track = require 'lua-midi.track'
local tempo_map = require 'lua-midi.tempo_map'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class
local decorated, property = llx.decorator.decorated, llx.property.property
local with = llx.contextlib.with

local band, rshift = compat.band, compat.rshift

-- SMPTE frame rate lookup tables
local _frame_rate_to_code = {
  [24] = 24,
  [25] = 25,
  [29.97] = 29,
  [30] = 30,
}

local _code_to_frame_rate = {
  [24] = 24,
  [25] = 25,
  [29] = 29.97,
  [30] = 30,
}

--- SMPTE time division.
-- Represents SMPTE-based timing (frames per second + ticks per frame)
-- as a proper value type with equality, cloning, and string conversion.
-- @type SmpteDivision
-- @field frame_rate number Frame rate (24, 25, 29.97, or 30)
-- @field ticks_per_frame number Ticks per frame (sub-frame resolution)
-- @field encoded number Signed 16-bit encoding for the MIDI header, given
--   by the other fields (read-only)
SmpteDivision = class 'SmpteDivision' {
  --- Create a new SmpteDivision.
  -- @function SmpteDivision:__init
  -- @param frame_rate number Frame rate (24, 25, 29.97, or 30)
  -- @param ticks_per_frame number Ticks per frame (1-255)
  -- @raise error if frame_rate is not a valid SMPTE rate, or
  --   ticks_per_frame does not fit in a byte
  __init = function(self, frame_rate, ticks_per_frame)
    validation.assert_smpte_division(frame_rate, ticks_per_frame)
    self.frame_rate = frame_rate
    self.ticks_per_frame = ticks_per_frame
  end,

  [decorated('encoded', property)] = {
    get = function(self)
      -- The fields may have been assigned since the constructor checked them.
      validation.assert_smpte_division(self.frame_rate, self.ticks_per_frame)
      -- The high byte is the negative frame rate in two's complement; the
      -- low byte is the unsigned ticks per frame.
      return -_frame_rate_to_code[self.frame_rate] * 256
        + self.ticks_per_frame
    end,
  },

  __eq = function(self, other)
    return self.class == other.class
       and self.frame_rate == other.frame_rate
       and self.ticks_per_frame == other.ticks_per_frame
  end,

  clone = function(self)
    return SmpteDivision(self.frame_rate, self.ticks_per_frame)
  end,

  __tostring = function(self)
    -- Anything may have been assigned to the fields.
    local function text(value)
      if type(value) ~= 'number' then return tostring(value) end
      return compat.format('%g', value)
    end
    return compat.format(
      'SMPTE(%s fps, %s tpf)',
      text(self.frame_rate), text(self.ticks_per_frame))
  end,
}

--- Decode a raw 16-bit ticks value into a SmpteDivision.
-- @param ticks_raw number The raw unsigned 16-bit value from the MIDI header
-- @return SmpteDivision SMPTE timing object
-- @local
local function _decode_smpte(ticks_raw)
  local frame_rate_code = 256 - rshift(ticks_raw, 8)
  local ticks_per_frame = band(ticks_raw, 0xFF)
  local frame_rate = _code_to_frame_rate[frame_rate_code] or frame_rate_code
  return SmpteDivision(frame_rate, ticks_per_frame)
end

--- Extract the MIDI file held by a RIFF MIDI (.rmi) file.
-- @param file file File handle positioned after the 'RIFF' identifier
-- @param options table Optional; see `MidiFile.read`
-- @return string Contents of the 'data' chunk, as much of it as there is
--   in a lenient read
-- @return boolean Whether the file ends before the chunk does
-- @raise error if the file holds no MIDI data
-- @local
local function _read_riff(file, options)
  local read_data = options and options.lenient
    and midi_io.readAvailable or midi_io.readBytes
  midi_io.readUInt32le(file)  -- container size; the chunks have their own
  assert(file:read(4) == 'RMID', 'RIFF file does not hold MIDI data')
  while true do
    local chunk_type = file:read(4)
    assert(chunk_type and #chunk_type == 4, 'RIFF file has no data chunk')
    local size = midi_io.readUInt32le(file)
    -- Chunks are padded to an even length, but the last one may not be.
    if chunk_type == 'data' then
      local data = read_data(file, size)
      if size % 2 == 1 then file:read(1) end
      return data, #data < size
    end
    midi_io.readBytes(file, size + size % 2)
  end
end

--- Put a MIDI file into a RIFF container; the counterpart of `_read_riff`.
-- @param bytes string Contents of a MIDI file
-- @return string Contents of a RIFF MIDI (.rmi) file
-- @local
local function _to_riff(bytes)
  local parts = {}
  local buffer = {
    write = function(_, s) table.insert(parts, s) end
  }
  -- Chunks are padded to an even length, which their own size leaves out.
  local padding = string.rep('\0', #bytes % 2)
  buffer:write('RIFF')
  midi_io.writeUInt32le(buffer, #'RMIDdata' + 4 + #bytes + #padding)
  buffer:write('RMIDdata')
  midi_io.writeUInt32le(buffer, #bytes)
  buffer:write(bytes)
  buffer:write(padding)
  return table.concat(parts)
end

--- Get the big-endian 32-bit integer at a position of a string.
-- @return number|nil The integer, or nil if the string ends before it
-- @local
local function _uint32_at(data, position)
  local a, b, c, d = string.byte(data, position, position + 3)
  return d and ((a * 256 + b) * 256 + c) * 256 + d
end

-- The length of a chunk whose real one was never filled in
local UNSET_LENGTH = 0xFFFFFFFF

--- Find the next track chunk by its header.
-- The bytes 'MTrk' may occur in other data, so they have to be followed by
-- a length below 16 MiB, or by one that was never set.
-- @return number|nil Position of the chunk
-- @local
local function _find_track(data, position)
  while true do
    position = string.find(data, 'MTrk', position, true)
    if not position then return nil end
    local length = _uint32_at(data, position + 4)
    if length and (length < 0x1000000 or length == UNSET_LENGTH) then
      return position
    end
    position = position + 4
  end
end

--- Whether a position of the data looks like the start of a chunk, or is the
-- one after the end of the data.
-- @local
local function _is_chunk(data, position)
  return position == #data + 1
    or _uint32_at(data, position + 4) ~= nil
      and string.find(data, '^[ -~][ -~][ -~][ -~]', position) ~= nil
end

--- Create a function that follows chunks from a position to the next track.
-- It returns the position of the track, or the one after the end of the
-- data; nil if the position does not hold a chunk that fits the data.
-- Results are kept, so that no chunk is followed twice.
-- @local
local function _chunk_follower(data)
  local results = {}  -- by position; false for nil
  return function(position)
    local visited = {}
    local result
    while true do
      if results[position] ~= nil then
        result = results[position]
        break
      end
      table.insert(visited, position)
      if position == #data + 1
          or string.sub(data, position, position + 3) == 'MTrk' then
        result = position
        break
      end
      if not _is_chunk(data, position) then
        result = false
        break
      end
      position = position + 8 + _uint32_at(data, position + 4)
    end
    for _, visited_position in ipairs(visited) do
      results[visited_position] = result
    end
    return result or nil
  end
end

--- Warn about data after the End of Track event of a track, other than zeros
-- that pad its chunk.
-- @param data string Everything after the header chunk
-- @param position number The position after the event
-- @param finish number The position after the chunk, or after what is left
--   of it
-- @param index number The index of the track
-- @param warnings table Array to add to
-- @local
local function _check_padding(data, position, finish, index, warnings)
  local found = string.find(data, '[\1-\255]', position)
  if found and found < finish then
    table.insert(warnings, {
      track = index, message = 'Ignored data after the End of Track event'})
  end
end

--- Read tracks where the header and the chunks say they are.
-- @param data string Everything after the header chunk
-- @param tracks_count number Number of tracks the header declares
-- @param options table See `MidiFile.read`
-- @param warnings table Array to add to
-- @return List|nil The tracks, or nil if the chunks do not fit the data or
--   a track does not lead to an End of Track event
-- @return number|nil The position from which to look for more tracks
-- @local
local function _read_declared_tracks(data, tracks_count, options, warnings)
  local tracks = llx.List{}
  local position = 1
  while #tracks < tracks_count do
    local length = _uint32_at(data, position + 4)
    local start = position + 8
    if not length or start + length > #data + 1 then return nil end
    if string.sub(data, position, position + 3) == 'MTrk' then
      local index = #tracks + 1
      local track, offset = midi_track.Track._read_events(
        midi_io.string_reader(data, start - 1, start - 1 + length), options, {
          warn = function(message)
            table.insert(warnings, {track = index, message = message})
          end,
        })
      local last = track.events[#track.events]
      if not last or last.class ~= midi_event.EndOfTrackEvent then
        return nil
      end
      _check_padding(data, offset + 1, start + length, index, warnings)
      table.insert(tracks, track)
      if #tracks == tracks_count then
        -- A length that is too long can hide other tracks.
        local hidden = _find_track(data, offset + 1)
        if hidden and hidden < start + length then return tracks, hidden end
      end
    end
    position = start + length
  end
  return tracks, position
end

--- Whether four bytes could be the type of a chunk rather than events.
-- They are if at least three of them are letters or digits.
-- @local
local function _is_like_chunk_type(data, position)
  local bytes = string.sub(data, position, position + 3)
  return select(2, string.gsub(bytes, '%w', '')) >= 3
end

--- Find the tracks of a damaged file.
-- Tracks are read event by event until their End of Track event, the header
-- of another track or an unreadable event. Their length is only relied on
-- where that agrees with what is found. The parameters are those of
-- `_read_declared_tracks`.
-- @return List The tracks
-- @return number The position from which to look for more tracks
-- @local
local function _recover_tracks(data, tracks_count, options, warnings)
  local tracks = llx.List{}
  local finish = 1  -- the position from which to look for more tracks
  local follow_chunks = _chunk_follower(data)

  local function warn(message, index)
    table.insert(warnings, {track = index, message = message})
  end

  -- Remembers the last search, so that nothing is searched twice.
  local searched_from, last_found
  local function find_track(position)
    if not searched_from or position < searched_from
        or last_found and position > last_found then
      searched_from, last_found = position, _find_track(data, position)
    end
    return last_found
  end

  -- Whether the length of the track with a header at a position is right.
  local function is_followed_track(position)
    return follow_chunks(position + 8 + _uint32_at(data, position + 4)) ~= nil
  end

  -- Find the track after a position, which should hold a chunk.
  local function next_track(position)
    local found = follow_chunks(position)
    if not found then
      warn('Skipped data that is not a chunk')
      found = find_track(position)
    end
    return found
  end

  -- Read the track with a header at a position; returns the position of
  -- the next one.
  local function read_track(position, length)
    local index = #tracks + 1
    local is_last = index == tracks_count
    local start = position + 8
    local declared = start + length  -- the position after the track
    local is_followed = follow_chunks(declared) ~= nil
    local reader = midi_io.string_reader(data, start - 1)

    -- Where the track ends by its length, unless more of it turns up
    local ending
    local events_read = 0

    -- Get the position that the next event may not run past, given that of
    -- the next header, so that it does not run into what follows the track.
    local function get_limit(header)
      if is_followed then return declared end
      if not header then return #data + 1 end
      if header < declared and length ~= UNSET_LENGTH
          and _uint32_at(data, header + 4) ~= UNSET_LENGTH
          and not is_followed_track(header) then
        -- This may just be text within the track.
        return math.min(declared, #data + 1)
      end
      return header
    end

    local function is_end(offset)
      local at = offset + 1
      local header = find_track(at)
      if at == header or at == declared and is_followed then return true end
      if at == declared then
        ending = {
          offset = offset, events = events_read, warnings = #warnings}
      end
      events_read = events_read + 1
      reader:limit(get_limit(header) - 1)
      return false
    end

    local track, offset, problem = midi_track.Track._read_events(
      reader, options, {
        warn = function(message) warn(message, index) end,
        is_end = is_end,
      })
    table.insert(tracks, track)

    local last = track.events[#track.events]
    local is_complete = last ~= nil
      and last.class == midi_event.EndOfTrackEvent
    if ending and not is_complete then
      -- What follows the declared end is only part of the track if it leads
      -- to its end or to another track, and is not a chunk of its own.
      local is_part = (length == 0 and #track.events > 0
          or not is_last and not problem
            and find_track(offset + 1) == offset + 1)
        and not _is_like_chunk_type(data, declared)
      if not is_part then
        while #track.events > ending.events do table.remove(track.events) end
        while #warnings > ending.warnings do table.remove(warnings) end
        offset, problem = ending.offset, nil
      end
    end
    local after = offset + 1
    finish = after

    if problem then
      warn('Track ends at an unreadable event: ' .. problem, index)
      -- A length that is too long can hide other tracks.
      local hidden = find_track(after)
      if is_followed
          and not (hidden and hidden < declared and is_followed_track(hidden))
      then
        finish = declared
        return follow_chunks(declared)
      end
      return hidden
    end

    if is_complete and after < declared and declared <= #data + 1 then
      -- What is left should be padding.
      local hidden = find_track(after)
      if not hidden or hidden >= declared then
        _check_padding(data, after, declared, index, warnings)
        finish = declared
        if is_last then return nil end
        return next_track(declared)
      end
    elseif after == declared then
      if is_last then
        if not is_complete and declared <= #data and not is_followed then
          warn('Ignored data after a track without an end', index)
        end
        return nil
      end
      return next_track(declared)
    end
    warn('Track has a wrong length', index)
    local following = follow_chunks(after)
    if not following then
      following = find_track(after)
      _check_padding(data, after,
        following or (is_last and declared or math.huge), index, warnings)
    end
    return following
  end

  local position = tracks_count > 0 and next_track(1) or nil
  while #tracks < tracks_count and position do
    local length = _uint32_at(data, position + 4)
    if not length then break end
    position = read_track(position, length)
  end

  if #tracks < tracks_count then
    warn(compat.format(
      'Expected %d tracks, found %d', tracks_count, #tracks))
  end
  return tracks, finish
end

--- Find the track after a chunk whose length is wrong.
-- If it is too long, that is a track that starts within the chunk and ends
-- after it, with an End of Track event. Other tracks within the chunk are
-- part of its data.
-- @param data string Everything after the header chunk
-- @param start number The position of the data of the chunk
-- @param finish number The position after the chunk according to its length
-- @return number|nil The position of the track, or nil if there is none
-- @local
local function _find_track_after(data, start, finish)
  local track = _find_track(data, start)
  while track and track < finish do
    local track_end = track + 8 + _uint32_at(data, track + 4)
    -- The event has to end after the chunk; up to three zeros may pad it.
    local ending = string.sub(
      data, math.max(track_end - 6, finish - 2), track_end - 1)
    if track_end <= #data + 1
        and string.find(ending, '\255\47[^\1-\255]+$') then
      break
    end
    track = _find_track(data, track + 4)
  end
  return track
end

--- Count the tracks from a position on.
-- Those in the data of other chunks do not count.
-- @param data string Everything after the header chunk
-- @param position number The position to start at
-- @return number The number of tracks
-- @local
local function _count_tracks(data, position)
  local count = 0
  while position do
    local length = _uint32_at(data, position + 4)
    if not length then break end
    local after = position + 8 + length
    if string.sub(data, position, position + 3) == 'MTrk' then
      count = count + 1
      if not _is_chunk(data, after) then
        after = _find_track(data, position + 8)
      end
    elseif not _is_chunk(data, position) or after > #data + 1 then
      after = _find_track(data, position)
    elseif not _is_chunk(data, after) then
      after = _find_track_after(data, position + 8, after)
    end
    position = after
  end
  return count
end

-- Get the class of an event. That of a plain meta event is the class for its
-- type, if there is one.
local function _class_of(event)
  return event.class == midi_event.MetaEvent
    and midi_event.MetaEvent.types[event.meta_command] or event.class
end

-- Events that apply to a whole file, whatever track they are in
local IS_FILE_SETTING = {
  [midi_event.SetTempoEvent] = true,
  [midi_event.TimeSignatureEvent] = true,
  [midi_event.KeySignatureEvent] = true,
  [midi_event.SetSequenceNumberEvent] = true,
  [midi_event.SMPTEOffsetEvent] = true,
}

--- Give files that are to be combined the time division of the first one.
-- @param files table Array of MIDI files
-- @return table A new array; files that do not change are not copied
-- @raise error if there are no files, if a file has format 2, or if files
--   with SMPTE time division are among files with another time division
-- @local
local function _with_same_division(files)
  if #files == 0 then error('At least one file is needed', 3) end
  local first = files[1]
  local converted = {}
  for i, file in ipairs(files) do
    if file:is_format_2() then
      error('Format 2 files cannot be joined', 3)
    end
    if file.ticks ~= first.ticks then
      if first:is_smpte() or file:is_smpte() then
        error('Files with different SMPTE time division cannot be joined', 3)
      end
      file = file:change_resolution(first.ticks)
    end
    converted[i] = file
  end
  return converted
end

--- List the events of tracks that play together in the order they are played.
-- Simultaneous events come in the order of the tracks.
-- @param tracks table Array of tracks
-- @return table Array of tables with an `event`, its absolute `tick`, the
--   index of its `track` and the `port` it is sent to
-- @local
local function _in_playing_order(tracks)
  local entries = {}
  for i, track in ipairs(tracks) do
    local port = 0
    for tick, event in track:absolute_events() do
      if event.class == midi_event.PortChannelPrefixEvent then
        port = event:get_port() or port
      end
      table.insert(entries, {
        tick = tick, order = #entries, event = event, track = i, port = port})
    end
  end
  table.sort(entries, function(a, b)
    if a.tick ~= b.tick then return a.tick < b.tick end
    return a.order < b.order
  end)
  return entries
end

--- Find the messages with which a file resets devices before it plays, and
-- what it sends before them.
-- These resets come before the first note on their MIDI port. If there is no
-- note, they come up to the tick of the first other message to the port, as
-- what is sent before a later one can be for the notes of other files.
-- @param file MidiFile The file
-- @return table Array of entries in the order they are played, each with a
--   message or channel event as `event`, its `tick`, its `port` and whether it
--   `is_undone` by a reset that most devices respond to
-- @local
local function _find_opening(file)
  local entries = _in_playing_order(file.tracks)
  -- By port, what comes before the first note, and the tick of the first
  -- message that is not a reset
  local sent = {}
  for _, entry in ipairs(entries) do
    local event = entry.event
    local list = sent[entry.port] or {tick = math.huge}
    sent[entry.port] = list
    if not list.has_note and not midi_event.MetaEvent:__isinstance(event) then
      table.insert(list, entry)
      if not sysex.is_reset(event) then
        list.tick = math.min(list.tick, entry.tick)
      end
      list.has_note =
        event.class == midi_event.NoteBeginEvent and event.velocity > 0
    end
  end

  for _, list in pairs(sent) do
    local is_opening, is_undone = false, false
    for i = #list, 1, -1 do
      local entry = list[i]
      local event = entry.event
      if (list.has_note or entry.tick <= list.tick)
          and sysex.is_reset(event) then
        is_opening = true
        is_undone = is_undone or playback_state.resets_most(event)
      end
      entry.is_opening, entry.is_undone = is_opening, is_undone
    end
  end

  local opening = {}
  for _, entry in ipairs(entries) do
    if entry.is_opening then table.insert(opening, entry) end
  end
  return opening
end

-- Meta events that apply to what follows them
local IS_ROUTING = {
  [midi_event.PortChannelPrefixEvent] = true,
  [midi_event.PrefixAssignmentEvent] = true,
}

--- Put messages at the start of a track, before everything that is sent.
-- They come after the meta events that describe the track. The track and the
-- messages are changed.
-- @param track Track The track
-- @param messages table Array of tables with an `event` and the `port` to
--   send it to
-- @local
local function _send_first(track, messages)
  local events = track.events
  local ordered = llx.List{}
  local position = 1
  while events[position] and events[position].time_delta == 0
      and midi_event.MetaEvent:__isinstance(events[position])
      and events[position].class ~= midi_event.EndOfTrackEvent
      and not IS_ROUTING[events[position].class] do
    table.insert(ordered, events[position])
    position = position + 1
  end

  local port = 0
  local function change_port(new_port)
    if new_port == port then return end
    port = new_port
    table.insert(ordered, midi_event.PortChannelPrefixEvent(0, {port}))
  end
  for _, message in ipairs(messages) do
    change_port(message.port)
    message.event.time_delta = 0
    table.insert(ordered, message.event)
  end
  change_port(0)

  for i = position, #events do table.insert(ordered, events[i]) end
  track.events = ordered
end

--- List the events a file needs at its start when it follows another.
-- @param file MidiFile The file
-- @param previous MidiFile The file before it
-- @return table Array of tempo, time and key signature events
-- @local
local function _settings_after(file, previous)
  local is_set = {}
  for _, track in ipairs(file.tracks) do
    for tick, event in track:absolute_events() do
      if tick > 0 then break end
      is_set[event.class] = true
    end
  end
  local settings = {}
  local finish = previous:get_length()
  for _, default in ipairs{
    midi_event.SetTempoEvent(0),
    midi_event.TimeSignatureEvent(0),
    midi_event.KeySignatureEvent(0),
  } do
    if not is_set[default.class] then
      local value = event_map.EventMap(default, file.tracks):get(0)
      local before = event_map.EventMap(default, previous.tracks):get(finish)
      -- A time signature is needed even if it does not change, since it
      -- starts a measure.
      if value ~= before or default.class == midi_event.TimeSignatureEvent then
        table.insert(settings, value)
      end
    end
  end
  return settings
end

-- Ticks per quarter note of a file that is given no other time division, the
-- same as in many other programs. The parts of a quarter note down to 128th
-- notes, triplets and quintuplets all take a whole number of them.
local DEFAULT_TICKS = 480

--- MidiFile class for reading and writing Standard MIDI Files (SMF).
-- @type MidiFile
-- @field format number Format type (0, 1, or 2)
-- @field ticks number|table Number of ticks per beat, or SMPTE timing table
-- @field tracks List List of Track objects
MidiFile = class 'MidiFile' {
  --- Create a new MidiFile.
  -- Accepts either positional arguments (format, ticks, tracks)
  -- or a single table with keys {format=, ticks=, tracks=}.
  -- @function MidiFile:__init
  -- @param args_or_format number|table Either the format
  --   number (0, 1, or 2), or a table with keys
  -- @param ticks number Number of ticks per quarter note (default 480)
  -- @param tracks List|table Array of Track objects (default empty). A List
  --   is used as it is, and any other array is copied into one.
  -- @return MidiFile A new MidiFile instance
  -- @usage
  -- -- Table constructor
  -- local midi = MidiFile{format=1, ticks=480}
  -- -- Positional arguments
  -- local midi = MidiFile(1, 480)
  __init = function(self, args_or_format, ticks, tracks)
    local format = args_or_format
    if type(args_or_format) == 'table' then
      format, ticks = args_or_format.format, args_or_format.ticks
      tracks = args_or_format.tracks
    end
    self.format = format or 1
    self.ticks = ticks or DEFAULT_TICKS
    self.tracks = midi_track.Track._to_list(tracks, 'Tracks')
    if not SmpteDivision:__isinstance(self.ticks) then
      validation.assert_ticks(self.ticks)
    end
  end,

  --- Check if using SMPTE time division.
  -- SMPTE timing uses absolute time (frames) rather than musical time (beats).
  -- @return boolean True if SMPTE timing is used
  is_smpte = function(self)
    return SmpteDivision:__isinstance(self.ticks)
  end,

  --- Get SMPTE frame rate and ticks per frame.
  -- @return number|nil Frame rate (24, 25, 29.97, or 30), or nil if not SMPTE
  -- @return number|nil Ticks per frame, or nil if not SMPTE
  get_smpte_timing = function(self)
    if SmpteDivision:__isinstance(self.ticks) then
      return self.ticks.frame_rate, self.ticks.ticks_per_frame
    end
    return nil
  end,

  --- Set SMPTE timing mode.
  -- Configures the MIDI file to use SMPTE time division
  -- instead of musical beats.
  -- @function MidiFile:set_smpte_timing
  -- @param frame_rate number Frame rate (24, 25, 29.97, or 30)
  -- @param ticks_per_frame number Ticks per frame (sub-frame resolution)
  -- @raise error if frame_rate is invalid
  set_smpte_timing = function(self, frame_rate, ticks_per_frame)
    arguments.check(
      validation.validate_smpte_division(frame_rate, ticks_per_frame))
    self.ticks = SmpteDivision(frame_rate, ticks_per_frame)
  end,

  --- Check if this is format 0 (single track).
  -- Format 0 files contain all MIDI data in a single track.
  -- @return boolean True if format 0
  is_format_0 = function(self)
    return self.format == 0
  end,

  --- Check if this is format 1 (multi-track synchronous).
  -- Format 1 files have multiple tracks that play simultaneously.
  -- This is the most common MIDI file format.
  -- @return boolean True if format 1
  is_format_1 = function(self)
    return self.format == 1
  end,

  --- Check if this is format 2 (multi-track asynchronous/pattern).
  -- Format 2 files contain independent patterns or sequences.
  -- @return boolean True if format 2
  is_format_2 = function(self)
    return self.format == 2
  end,

  --- Get human-readable format name.
  -- @return string Description of the format
  --   (e.g., "Format 1 (Multi-Track Synchronous)")
  get_format_name = function(self)
    if self.format == 0 then
      return 'Format 0 (Single Track)'
    elseif self.format == 1 then
      return 'Format 1 (Multi-Track Synchronous)'
    elseif self.format == 2 then
      return 'Format 2 (Multi-Track Asynchronous)'
    else
      return compat.format('Unknown Format (%d)', self.format)
    end
  end,

  --- Validate that the MIDI file conforms to its format specification.
  -- Checks format number validity and track count constraints.
  -- @return boolean True if valid, false otherwise
  -- @return string|nil Error message if invalid
  validate_format = function(self)
    -- Validate format number
    if self.format ~= 0 and self.format ~= 1 and self.format ~= 2 then
      return false, compat.format(
        'Invalid format number: %s (must be 0, 1, or 2)',
        tostring(self.format))
    end

    local track_count = #self.tracks

    -- Format 0: Must have exactly 1 track
    if self.format == 0 then
      if track_count ~= 1 then
        return false, compat.format(
          'Format 0 requires exactly 1 track, but has %d track(s)',
          track_count
        )
      end
    end

    -- Format 1 and 2: Must have at least 1 track (0 is allowed for empty files)
    -- No additional constraints for format 1 and 2

    return true
  end,

  --- Assert that the MIDI file is valid, throws error if not.
  -- @raise error if validation fails
  assert_valid_format = function(self)
    local valid, err = self:validate_format()
    if not valid then
      error(err, 2)
    end
  end,

  --- Get a specific pattern/sequence (for format 2).
  -- @function MidiFile:get_pattern
  -- @param index number Pattern index (1-based)
  -- @return Track|nil Track object or nil if index out of bounds
  -- @raise error if not a format 2 file
  get_pattern = function(self, index)
    if not self:is_format_2() then
      error('get_pattern() is only valid for Format 2 files', 2)
    end
    -- Lists have methods, so other keys can give something too.
    return type(index) == 'number' and self.tracks[index] or nil
  end,

  --- Get the number of patterns/sequences (for format 2).
  -- @return number Number of patterns
  -- @raise error if not a format 2 file
  get_pattern_count = function(self)
    if not self:is_format_2() then
      error('get_pattern_count() is only valid for Format 2 files', 2)
    end
    return #self.tracks
  end,

  --- Get the tracks that play together.
  -- @local
  _simultaneous_tracks = function(self, pattern)
    if not self:is_format_2() then return self.tracks end
    -- Lists have methods, so other keys can give something too.
    local track = type(pattern) == 'number' and self.tracks[pattern]
    if not track then
      error('Format 2 files need the index of one of their patterns', 3)
    end
    return {track}
  end,

  --- Get the tempo over the course of the file.
  -- The result does not follow later changes to the file.
  -- @function MidiFile:get_tempo_map
  -- @param pattern number Pattern index (1-based), for format 2 only,
  --   where each pattern has its own tempo
  -- @return TempoMap Tempo map, which converts between ticks and seconds
  get_tempo_map = function(self, pattern)
    local changes = {}
    for _, track in ipairs(self:_simultaneous_tracks(pattern)) do
      for tick, event in track:absolute_events() do
        if event.class == midi_event.SetTempoEvent then
          table.insert(changes, {tick = tick, tempo = event.tempo})
        end
      end
    end
    return tempo_map.TempoMap(self.ticks, changes)
  end,

  --- Get the time signatures over the course of the file.
  -- The time signature is 4/4 until the first event that sets one.
  -- @function MidiFile:get_time_signature_map
  -- @param pattern number Pattern index (1-based), for format 2 only
  -- @return EventMap Map whose `get(tick)` returns the `TimeSignatureEvent`
  --   in effect
  get_time_signature_map = function(self, pattern)
    return event_map.EventMap(
      midi_event.TimeSignatureEvent(0), self:_simultaneous_tracks(pattern))
  end,

  --- Get the key signatures over the course of the file.
  -- The key is C major until the first event that sets one.
  -- @function MidiFile:get_key_signature_map
  -- @param pattern number Pattern index (1-based), for format 2 only
  -- @return EventMap Map whose `get(tick)` returns the `KeySignatureEvent`
  --   in effect
  get_key_signature_map = function(self, pattern)
    return event_map.EventMap(
      midi_event.KeySignatureEvent(0), self:_simultaneous_tracks(pattern))
  end,

  --- Get the measures over the course of the file.
  -- The result does not follow later changes to the file.
  -- @function MidiFile:get_measure_map
  -- @param pattern number Pattern index (1-based), for format 2 only
  -- @return MeasureMap Map that converts between ticks and positions in
  --   measures and beats
  -- @raise error if the file uses SMPTE time division, which does not
  --   count ticks per quarter note
  get_measure_map = function(self, pattern)
    if self:is_smpte() then
      error('Files with SMPTE time division have no ticks per quarter note',
        2)
    end
    -- Raises an error for a missing pattern at the caller
    self:_simultaneous_tracks(pattern)
    return measure_map.MeasureMap(
      self.ticks, self:get_time_signature_map(pattern))
  end,

  --- Get the length of the file in ticks.
  -- @function MidiFile:get_length
  -- @param pattern number Pattern index (1-based), for format 2 only
  -- @return number Length of the longest track
  get_length = function(self, pattern)
    local length = 0
    for _, track in ipairs(self:_simultaneous_tracks(pattern)) do
      length = math.max(length, track:get_length())
    end
    return length
  end,

  --- Get the playing time of the file.
  -- @function MidiFile:get_duration
  -- @param pattern number Pattern index (1-based), for format 2 only
  -- @return number Duration in seconds
  get_duration = function(self, pattern)
    -- Raises an error for a missing pattern at the caller
    self:_simultaneous_tracks(pattern)
    return self:get_tempo_map(pattern)
      :tick_to_seconds(self:get_length(pattern))
  end,

  --- Iterate over the events of all tracks in the order they are played.
  -- Events at the same tick are played in the order of the tracks. The
  -- iterator does not follow later changes to the tracks, but the events are
  -- those of the file, not copies.
  -- @function MidiFile:playback_events
  -- @param pattern number Pattern index (1-based), for format 2 only
  -- @return function Iterator giving for each event the time in seconds, the
  --   event, its absolute tick, the index of its track, and the MIDI port
  --   it is sent to, 0 unless the track has MIDI Port events
  -- @usage
  -- for seconds, event, tick, track, port in song:playback_events() do
  --   if not midi.event.MetaEvent:__isinstance(event) then
  --     wait_until(seconds)
  --     ports[port]:send(midi.encode_message(event))
  --   end
  -- end
  playback_events = function(self, pattern)
    local entries = _in_playing_order(self:_simultaneous_tracks(pattern))
    local tempos = self:get_tempo_map(pattern)
    local index
    if self:is_format_2() then
      -- Lists count negative indexes from their end.
      index = pattern < 0 and #self.tracks + 1 + pattern or pattern
    end
    local i = 0
    return function()
      i = i + 1
      local entry = entries[i]
      if not entry then return nil end
      return tempos:tick_to_seconds(entry.tick), entry.event, entry.tick,
        index or entry.track, entry.port
    end
  end,

  --- Get the settings of all channels in effect at a tick.
  -- These are their programs, controllers, pitch bend, pressure and
  -- parameters. Events at the tick itself count too. To follow the channels
  -- through the file, use a `ChannelStates` with `playback_events` instead.
  -- @function MidiFile:get_channel_states
  -- @param tick number Absolute tick
  -- @param pattern number Pattern index (1-based), for format 2 only
  -- @return ChannelStates The settings
  -- @usage
  -- for channel, port, state in song:get_channel_states(960):channels() do
  --   print(port, channel, state.program,
  --     state.controllers[midi.controller.volume.value])
  -- end
  get_channel_states = function(self, tick, pattern)
    arguments.check(type(tick) == 'number', 'Tick must be a number')
    local states = channel_states.ChannelStates()
    local entries = _in_playing_order(self:_simultaneous_tracks(pattern))
    for _, entry in ipairs(entries) do
      if entry.tick > tick then break end
      states:advance(entry.event, entry.port)
    end
    return states
  end,

  --- List the text events of the file with their times.
  -- They are in the order they are played. All kinds of text are listed,
  -- names, lyrics, markers and so on, unless a class is given.
  -- @function MidiFile:get_texts
  -- @param class table|nil Class of the events to list, `TextMetaEvent`
  --   (default) or one derived from it, such as `LyricEvent`
  -- @param pattern number Pattern index (1-based), for format 2 only
  -- @return List A table for each event with its `text`, its time in
  --   `seconds`, its absolute `tick`, the index of its `track`, and the
  --   `event` itself
  -- @usage
  -- for _, lyric in ipairs(song:get_texts(midi.event.LyricEvent)) do
  --   print(lyric.seconds, lyric.text)
  -- end
  get_texts = function(self, class, pattern)
    class = class or midi_event.TextMetaEvent
    if type(class) ~= 'table' or not class.get_text then
      error('Class must be one of text events', 2)
    end
    -- Raises an error for a missing pattern at the caller
    self:_simultaneous_tracks(pattern)
    local texts, is_listed = llx.List{}, {}
    for seconds, event, tick, track in self:playback_events(pattern) do
      if is_listed[event.class] == nil then
        is_listed[event.class] = class:__isinstance(event)
      end
      if is_listed[event.class] then
        texts:insert{
          text = event:get_text(), seconds = seconds, tick = tick,
          track = track, event = event}
      end
    end
    return texts
  end,

  --- Create a copy of the file with other tracks.
  -- @local
  _with_tracks = function(self, format, tracks)
    local copy = MidiFile{format = format, tracks = tracks}
    copy.ticks = SmpteDivision:__isinstance(self.ticks)
      and self.ticks:clone() or self.ticks
    return copy
  end,

  --- Create a copy with a function applied to every track.
  -- @local
  _map_tracks = function(self, transform)
    local tracks = llx.List{}
    for _, track in ipairs(self.tracks) do
      table.insert(tracks, transform(track))
    end
    return self:_with_tracks(self.format, tracks)
  end,

  --- Convert the file to format 0, merging its tracks into one.
  -- @return MidiFile A new MIDI file
  -- @raise error if this is a format 2 file, whose patterns are independent
  to_format_0 = function(self)
    if self:is_format_2() then
      error('Format 2 files cannot be converted', 2)
    end
    return self:_with_tracks(
      0, llx.List{midi_track.Track.merge(self.tracks)})
  end,

  --- Convert the file to format 1.
  -- The track of a format 0 file is split into one with the events that
  -- have no channel and one for each channel in use; see
  -- `Track:split_channels`.
  -- @return MidiFile A new MIDI file
  -- @raise error if this is a format 2 file, whose patterns are independent
  to_format_1 = function(self)
    if self:is_format_2() then
      error('Format 2 files cannot be converted', 2)
    end
    if self:is_format_1() then return self:clone() end
    self:assert_valid_format()
    return self:_with_tracks(1, self.tracks[1]:split_channels())
  end,

  --- Convert a file with SMPTE time division to ticks per quarter note.
  -- All events keep their ticks and order, and play at the same time: a
  -- quarter note takes as many frames as there nominally are in a second,
  -- and the file gets the tempo for that. Tempo events, which have no effect
  -- with SMPTE time division, are left out. Other files are only copied.
  --
  -- The quarter notes have nothing to do with those of the music, so
  -- measures and beats do not either.
  -- @return MidiFile A new MIDI file
  -- @usage
  -- local file = song:to_ticks_per_quarter():change_resolution(480)
  to_ticks_per_quarter = function(self)
    if not self:is_smpte() then return self:clone() end
    local frame_rate, ticks_per_frame = self:get_smpte_timing()
    arguments.check(
      validation.validate_smpte_division(frame_rate, ticks_per_frame))
    local tempo = 1000000
    if frame_rate == 29.97 then
      -- The nominal name of 30000/1001 frames per second
      frame_rate, tempo = 30, 1001000
    end
    local has_tempo = false
    local copy = self:_map_tracks(function(track)
      local entries = {}
      if not has_tempo then
        table.insert(entries,
          {tick = 0, event = midi_event.SetTempoEvent(0, tempo)})
        -- Each pattern of a format 2 file has its own tempo.
        has_tempo = not self:is_format_2()
      end
      for tick, event in track:absolute_events() do
        if _class_of(event) ~= midi_event.SetTempoEvent then
          table.insert(entries, {tick = tick, event = event})
        end
      end
      table.insert(entries, {
        tick = track:get_length(), event = midi_event.EndOfTrackEvent(0)})
      return midi_track.Track.from_absolute(entries)
    end)
    copy.ticks = frame_rate * ticks_per_frame
    return copy
  end,

  --- Transpose the notes of every track; see `Track:transpose`.
  -- @function MidiFile:transpose
  -- @param semitones number Semitones to move up, or down if negative
  -- @param options table Optional settings
  -- @return MidiFile A new MIDI file
  transpose = function(self, semitones, options)
    arguments.check_transpose(semitones, options)
    local tracks = llx.List{}
    for _, track in ipairs(self.tracks) do
      tracks:insert(track:transpose(semitones, options, 2))
    end
    return self:_with_tracks(self.format, tracks)
  end,

  --- Change the notes of every track and leave everything else as it is; see
  -- `Track:map_notes`. The notes of a track are written before the function
  -- gets those of the next one; see `quantize` for tracks that play the same
  -- notes.
  -- @function MidiFile:map_notes
  -- @param transform function Called with a `Note` and the index of its
  --   track; returns a `Note`, or nil to leave the note out
  -- @return MidiFile A new MIDI file
  map_notes = function(self, transform)
    arguments.check_function(transform, 'Transform')
    local tracks = llx.List{}
    for i, track in ipairs(self.tracks) do
      tracks:insert(track:_map_notes(function(note)
        return transform(note, i)
      end))
    end
    return self:_with_tracks(self.format, tracks)
  end,

  --- Move the notes of every track towards a grid; see `Track:quantize`.
  -- Each track is changed on its own. Where several play the same pitch of a
  -- channel, a note of one can come to end a note of another too early. To
  -- take care of these notes together, convert the file to format 0 first;
  -- see `to_format_0`.
  -- @function MidiFile:quantize
  -- @param grid number Grid spacing in ticks
  -- @param options table Optional settings
  -- @return MidiFile A new MIDI file
  quantize = function(self, grid, options)
    arguments.check_quantize(grid, options)
    return self:_map_tracks(function(track)
      return track:quantize(grid, options)
    end)
  end,

  --- Change the number of ticks per quarter note, keeping the timing.
  -- See `Track:scale_ticks` for how ticks are rounded, and `quantize` for
  -- tracks that play the same notes.
  -- @function MidiFile:change_resolution
  -- @param ticks number New number of ticks per quarter note
  -- @return MidiFile A new MIDI file
  -- @raise error if the file uses SMPTE time division, which does not
  --   count ticks per quarter note; see `to_ticks_per_quarter`
  change_resolution = function(self, ticks)
    if self:is_smpte() then
      error('Files with SMPTE time division have no ticks per quarter note',
        2)
    end
    arguments.check(validation.validate_ticks(self.ticks))
    arguments.check(validation.validate_ticks(ticks))
    local copy = self:_map_tracks(function(track)
      return track:scale_ticks(ticks / self.ticks)
    end)
    copy.ticks = ticks
    return copy
  end,

  --- Multiply the ticks of every event by a factor; see
  -- `Track:scale_ticks`. The tempo stays the same, so a factor of 2 makes the
  -- file last twice as long. See `quantize` for tracks that play the same
  -- notes.
  -- @function MidiFile:scale_ticks
  -- @param factor number Positive factor
  -- @return MidiFile A new MIDI file
  scale_ticks = function(self, factor)
    arguments.check_scale(factor)
    return self:_map_tracks(function(track)
      return track:scale_ticks(factor)
    end)
  end,

  --- Move the events of every track to later ticks; see `Track:shift`.
  -- @function MidiFile:shift
  -- @param ticks number Number of ticks to add, a whole number from 0
  -- @return MidiFile A new MIDI file
  -- @usage
  -- local later = song:shift(4 * 480)  -- by 4 quarter notes of 480 ticks
  shift = function(self, ticks)
    arguments.check_ticks(ticks, 'Ticks')
    return self:_map_tracks(function(track) return track:shift(ticks) end)
  end,

  --- Cut out the part of the file between two ticks.
  -- See `Track:slice` for the options. Settings in effect at the start are
  -- those of all tracks together, except in a format 2 file, whose patterns
  -- are sliced independently.
  -- @function MidiFile:slice
  -- @param start number First tick to include
  -- @param finish number|nil Tick to stop before (default: the end)
  -- @param options table Optional settings
  -- @return MidiFile A new MIDI file
  -- @usage
  -- -- From 10 to 20 seconds
  -- local map = song:get_tempo_map()
  -- local part = song:slice(math.floor(map:seconds_to_tick(10)),
  --                         math.floor(map:seconds_to_tick(20)))
  slice = function(self, start, finish, options)
    arguments.check_slice(start, finish, options)
    if self:is_format_2() then
      return self:_map_tracks(function(track)
        return track:slice(start, finish, options)
      end)
    end
    return self:_with_tracks(self.format,
      midi_track.Track._slice_together(self.tracks, start, finish, options))
  end,

  --- Keep only some of the events of every track; see `Track:filter`.
  -- @function MidiFile:filter
  -- @param predicate function Called with each event, its absolute tick and
  --   the index of its track; returns whether to keep the event
  -- @return MidiFile A new MIDI file
  filter = function(self, predicate)
    arguments.check_function(predicate, 'Predicate')
    local index = 0
    return self:_map_tracks(function(track)
      index = index + 1
      return track:filter(function(event, tick)
        return predicate(event, tick, index)
      end)
    end)
  end,

  --- Join files so that each starts where the one before ends.
  -- The first tracks of all files make up the first track of the result, and
  -- so on; see `Track.concatenate`. Every file keeps its tempo, time and key
  -- signature, and its title, which is the name of its first track. A file
  -- with no title at its start is given an empty one, unless its length is 0,
  -- if that of a file before would still apply.
  --
  -- A file has to be finished before the next one starts, and simultaneous
  -- events are played in the order of the tracks. So if, for example, a file
  -- starts with a note that just ended in a later track, the track of that
  -- note is moved down with all that follow, which can add a track for each
  -- file. If the first track of a file is moved, what describes the file
  -- stays in the first track of the result: its tempo and signatures, its
  -- names, which are repeated for its notes, and if it has no channel events,
  -- all other meta events without a MIDI Channel Prefix. Tempo and signatures
  -- at the end of a file go there too.
  --
  -- The result has the time division of the first file, to which the ticks of
  -- the others are rounded, and format 0 if all of the files do, otherwise
  -- format 1.
  -- @param files table Array of MIDI files, at least one
  -- @return MidiFile A new MIDI file
  -- @raise error if a file has format 2, or if files with SMPTE time
  --   division are joined with files with another time division
  concatenate = function(files)
    arguments.check_files(files)
    local converted = _with_same_division(files)
    local format = 0
    for _, file in ipairs(converted) do
      if not file:is_format_0() then format = 1 end
    end
    for i, file in ipairs(converted) do
      if format == 1 and file:is_format_0() then
        converted[i] = file:to_format_1()
      end
    end

    local parts = {}
    local is_titled = false  -- whether the title of a file before still applies
    for i, file in ipairs(converted) do
      local length = file:get_length()
      local settings = i > 1 and _settings_after(file, converted[i - 1]) or {}
      local first = file.tracks[1] or midi_track.Track()
      local title, _, tick = first:_find_name()
      -- An empty title in a file of length 0 would come before that of the
      -- next file, and the first one at a tick counts.
      if is_titled and length > 0 and not (title and tick == 0) then
        table.insert(settings, midi_event.SequenceNameEvent(0, ''))
        is_titled = false
      end
      is_titled = is_titled or title ~= nil
      parts[i] = {tracks = file.tracks, length = length, settings = settings}
    end
    local tracks = midi_track.Track._join(parts)
    return files[1]:_with_tracks(format, tracks)
  end,

  --- Combine files so that they are played together.
  -- The result has the tracks of all files, in format 1. All files start at
  -- the same time and are aligned by their quarter notes: the time division,
  -- tempo, time and key signatures of the first file apply to all of them.
  -- Those of the others are left out, as are their sequence number and SMPTE
  -- offset. The ticks of the others are rounded to the first time division.
  -- If one of them has a finer one, give it to the first file with
  -- `change_resolution` before merging them.
  --
  -- Files that use the same channels of a MIDI port share the programs,
  -- controllers and notes of these channels.
  --
  -- Messages that reset a device (see `sysex.is_reset`) would undo the
  -- settings of the other files. So a port only gets the resets that one file
  -- starts with, the first file that has any. They are sent at the start,
  -- after all that this file sends to the port before them, and a GS or XG
  -- mode that they turn on applies to all files. To give a device time to
  -- reset, `shift` all files before merging them.
  --
  -- A file starts with the resets before its first note on the port. If it
  -- has no note there, its settings may be for other files, so only the
  -- resets up to the tick of its first other message there count. The other
  -- files lose the resets they start with, and what they send to the port
  -- before them if one that resets most devices undoes it. Later resets,
  -- such as those in the repetitions of a looped file, are only kept in the
  -- first file and undo the settings of all files, so such a file is better
  -- not the first one.
  -- @param files table Array of MIDI files, at least one
  -- @return MidiFile A new MIDI file
  -- @raise error if a file has format 2, or if files with SMPTE time
  --   division are combined with files with another time division
  -- @usage
  -- local song = MidiFile.merge{melody, accompaniment}
  merge = function(files)
    arguments.check_files(files)
    local parts = {}
    local moved = {}  -- what to send first
    local reset_by = {}  -- by port, the index of the file whose resets it gets
    for i, file in ipairs(files) do
      -- In a copy, every event is an object of its own.
      local part = file:clone()
      local opening = _find_opening(part)
      -- That of the first file can stay if it is at tick 0, as what the other
      -- files send there follows.
      local last = opening[#opening]
      local is_changed = i > 1 or last and last.tick > 0
      local is_left_out = {}
      for _, entry in ipairs(opening) do
        reset_by[entry.port] = reset_by[entry.port] or i
        local is_moved = is_changed and reset_by[entry.port] == i
        if is_moved then table.insert(moved, entry) end
        is_left_out[entry.event] = is_moved or entry.is_undone
      end
      parts[i] = not is_changed and part or part:filter(function(event)
        return not is_left_out[event] and (i == 1
          or not IS_FILE_SETTING[_class_of(event)]
            and not sysex.is_reset(event))
      end)
    end

    local tracks = llx.List{}
    for _, part in ipairs(_with_same_division(parts)) do
      tracks:extend(part.tracks)
    end
    if #moved > 0 then _send_first(tracks[1], moved) end
    return files[1]:_with_tracks(1, tracks)
  end,

  --- Repeat the file; see `MidiFile.concatenate`.
  -- @function MidiFile:loop
  -- @param count number How many times to play the file, at least 1
  -- @return MidiFile A new MIDI file
  -- @raise error if this is a format 2 file
  loop = function(self, count)
    arguments.check_loop(count)
    arguments.check(
      not self:is_format_2(), 'Format 2 files cannot be joined')
    local files = {}
    for i = 1, count do files[i] = self end
    return MidiFile.concatenate(files)
  end,

  --- Internal function to read a MidiFile from an open file handle.
  -- @param file file File handle opened in binary read mode
  -- @param options table Optional; see `read`
  -- @return MidiFile Parsed MIDI file
  -- @return table|nil Warnings of a lenient read
  -- @local
  _read_file = function(file, options)
    local file_type = file:read(4)
    local is_riff_cut = false
    if file_type == 'RIFF' then
      local data
      data, is_riff_cut = _read_riff(file, options)
      file = midi_io.string_reader(data)
      file_type = file:read(4)
    end
    assert(file_type == 'MThd', 'Invalid MIDI file header')
    local midi_file = MidiFile()
    local header_length = midi_io.readUInt32be(file)
    assert(header_length >= 6, 'Invalid MIDI header length')
    midi_file.format = midi_io.readUInt16be(file)
    local tracks_count = midi_io.readUInt16be(file)
    local ticks_raw = midi_io.readUInt16be(file)

    -- Check if SMPTE format (MSB set)
    if band(ticks_raw, 0x8000) ~= 0 then
      midi_file.ticks = _decode_smpte(ticks_raw)
    else
      midi_file.ticks = ticks_raw
    end
    -- Later revisions of the format may extend the header.
    midi_io.readBytes(file, header_length - 6)

    if options and options.lenient then
      local data = midi_io.readAvailable(file, math.huge)
      local warnings = {}
      local tracks, finish =
        _read_declared_tracks(data, tracks_count, options, warnings)
      if not tracks then
        warnings = {}
        tracks, finish =
          _recover_tracks(data, tracks_count, options, warnings)
      end
      if #tracks == tracks_count then
        local ignored = _count_tracks(data, finish)
        if ignored > 0 then
          table.insert(warnings, {message = compat.format(
            'Expected %d tracks, ignored %d more', tracks_count, ignored)})
        end
      end
      if is_riff_cut then
        table.insert(warnings,
          {message = 'RIFF file ends before its data chunk does'})
      end
      midi_file.tracks = tracks
      local is_valid, problem = midi_file:validate_format()
      if not is_valid then
        table.insert(warnings, {message = 'Read as format 1: ' .. problem})
        midi_file.format = 1
      end
      return midi_file, warnings
    end

    while #midi_file.tracks < tracks_count do
      local chunk_type = file:read(4)
      if not chunk_type or #chunk_type ~= 4 then
        error(compat.format(
          'Unexpected end of MIDI data (expected %d tracks, found %d)',
          tracks_count, #midi_file.tracks))
      end
      if chunk_type == 'MTrk' then
        table.insert(
          midi_file.tracks, midi_track.Track._read_body(file, options))
      else
        -- Chunks of an unknown type are to be ignored.
        midi_io.readBytes(file, midi_io.readUInt32be(file))
      end
    end
    return midi_file
  end,

  --- Read a MidiFile from a filename or file handle.
  -- RIFF MIDI (.rmi) files are read as well; only their MIDI data is kept. As
  -- the format demands, what later revisions of it may have added is left out:
  -- chunks of other types, further data in the file header, and further data
  -- in tempo, SMPTE offset, time signature and key signature events. So are
  -- data after the End of Track event of a track, and tracks beyond the number
  -- that the file header declares.
  -- @param file_or_filename string|file Either a filename
  --   string or an open file handle
  -- @param options table Optional settings. With `lenient = true`, damage
  --   does not make the file unreadable: data bytes above 127 are read as
  --   127, except in system exclusive messages, meta events with invalid
  --   data are read as empty `TextEvent`s, undefined status bytes are kept
  --   as `EscapeEvent`s, a track ends at the first event that cannot be
  --   read, a track with a wrong length is read up to its end, tracks
  --   missing from the end of the file are left out, a RIFF file may end
  --   before its data chunk does, and a format that does not exist or does
  --   not allow the number of tracks is read as 1. The result can be written
  --   to a file that is not damaged. The file header still has to be valid.
  --   A file handle is read to its end, or in a RIFF file, to that of the
  --   MIDI data.
  -- @return MidiFile Parsed MIDI file
  -- @return table|nil With `lenient`, an array with a table for everything
  --   that was repaired or left out, empty for a sound file: `message`, a
  --   string, and `track`, the index of the track, if it is about one.
  --   There is none for what is not part of the music: chunks of other
  --   types, further data in the file header, zeros that pad a track, and
  --   other data after the end of the last track. A RIFF file that ends
  --   before its data chunk does always gives one, even if only such data
  --   is missing.
  -- @raise error if file is invalid or cannot be read
  -- @usage
  -- local song = MidiFile.read('song.mid')
  -- local damaged, warnings = MidiFile.read('damaged.mid', {lenient = true})
  -- -- or with file handle
  -- local f = io.open('song.mid', 'rb')
  -- local song = MidiFile.read(f)
  -- f:close()
  read = function(file_or_filename, options)
    if type(file_or_filename) == 'string' then
      return with(assert(io.open(file_or_filename, 'rb')), function(file)
        return MidiFile._read_file(file, options)
      end)
    else
      return MidiFile._read_file(file_or_filename, options)
    end
  end,

  --- Read a MidiFile from a string holding the contents of a MIDI file.
  -- The counterpart of `__tobytes`.
  -- @param bytes string Binary MIDI file data
  -- @param options table Optional; see `read`
  -- @return MidiFile Parsed MIDI file
  -- @return table|nil Warnings of a lenient read; see `read`
  -- @raise error if the data is invalid
  from_bytes = function(bytes, options)
    return MidiFile._read_file(midi_io.string_reader(bytes), options)
  end,

  --- Internal function to write a MidiFile to an open file handle.
  -- @function MidiFile:_write_file
  -- @param file file File handle opened in binary write mode
  -- @local
  _write_file = function(self, file)
    -- Validate format before writing
    self:assert_valid_format()

    file:write('MThd')
    midi_io.writeUInt32be(file, 0x00000006)
    midi_io.writeUInt16be(file, self.format)
    midi_io.writeUInt16be(file, #self.tracks)

    -- Write ticks (handle SMPTE format)
    if SmpteDivision:__isinstance(self.ticks) then
      -- Convert signed encoding to unsigned 16-bit for writing
      midi_io.writeUInt16be(file, self.ticks.encoded + 65536)
    else
      -- The field may have been assigned since the constructor checked it.
      -- Files with a division of 0 exist, and are written as they were read.
      if self.ticks ~= 0 then validation.assert_ticks(self.ticks) end
      midi_io.writeUInt16be(file, self.ticks)
    end
    for _, track in ipairs(self.tracks) do
      track:write(file)
    end
  end,

  --- Write a MidiFile to a filename or file handle.
  -- The contents are produced before the file is opened, so a file that
  -- cannot be serialized leaves an existing one untouched.
  -- @function MidiFile:write
  -- @param file_or_filename string|file Either a filename
  --   string or an open file handle
  -- @param options table Optional settings. With `riff = true` the file is
  --   written in a RIFF container, which .rmi files have.
  -- @raise error if format validation fails or the file cannot be written
  -- @usage
  -- song:write('output.mid')
  -- song:write('output.rmi', {riff = true})
  -- -- or with file handle
  -- local f = io.open('output.mid', 'wb')
  -- song:write(f)
  -- f:close()
  write = function(self, file_or_filename, options)
    local bytes = self:__tobytes(options)
    if type(file_or_filename) == 'string' then
      with(assert(io.open(file_or_filename, 'wb')), function(file)
        midi_io.writeBytes(file, bytes)
        -- Closing flushes too, but its failure would go unnoticed.
        assert(file:flush())
      end)
    else
      midi_io.writeBytes(file_or_filename, bytes)
    end
  end,

  --- Returns a human-readable representation of the MIDI file.
  -- @return string String representation of the MIDI file
  __tostring = function(self)
    local tracks_strings = {}
    for i, track in ipairs(self.tracks) do
      tracks_strings[i] = tostring(track)
    end
    local ticks_str = tostring(self.ticks)
    return compat.format(
      'MidiFile{format=%d, ticks=%s, tracks={%s}}',
      self.format, ticks_str, table.concat(tracks_strings, ', '))
  end,

  --- Equality comparison for MIDI files.
  -- Two MIDI files are equal if they have the same format, ticks, and tracks.
  -- @param other MidiFile The MIDI file to compare with
  -- @return boolean True if equal
  __eq = function(self, other)
    if self.class ~= other.class then return false end
    if self.format ~= other.format then return false end
    if self.ticks ~= other.ticks then return false end
    -- Compare tracks
    if #self.tracks ~= #other.tracks then return false end
    for i = 1, #self.tracks do
      if self.tracks[i] ~= other.tracks[i] then return false end
    end
    return true
  end,

  --- Create an independent copy of this MIDI file.
  -- Clones all tracks and events so the copy shares no mutable state.
  -- @return MidiFile A new MIDI file equal to this one
  clone = function(self)
    return self:_map_tracks(function(track) return track:clone() end)
  end,

  --- Returns the binary contents of the MIDI file as a Lua string.
  -- Useful for in-memory manipulation or network transmission.
  -- @function MidiFile:__tobytes
  -- @param options table Optional; see `write`
  -- @return string Binary MIDI file data
  __tobytes = function(self, options)
    local buffer = {}
    local file = {
      write = function(_, s) table.insert(buffer, s) end
    }
    self:_write_file(file)
    local bytes = table.concat(buffer)
    -- Mapping a list with this function passes an index.
    local is_riff = type(options) == 'table' and options.riff
    return is_riff and _to_riff(bytes) or bytes
  end,
}

--- Type coercion function.
-- Attempts to convert a value to a MidiFile using the __tomidifile metamethod.
-- @param value any Value to convert
-- @return MidiFile|nil MidiFile if conversion succeeds, nil otherwise
-- @function tomidifile
function tomidifile(value)
  local __tomidifile = llx.getmetafield(value, '__tomidifile')
  return __tomidifile and __tomidifile(value) or nil
end

return _M
