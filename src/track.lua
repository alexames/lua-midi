--- MIDI Track Module.
-- This module defines the `Track` class, which represents
-- a single track in a MIDI file.
-- A MIDI track is a sequence of events (notes, control
-- changes, meta info, etc.),
-- each with its own delta time. Tracks are serialized with
-- a byte length and written
-- with the 'MTrk' header prefix.
--
-- @module lua-midi.track
-- @copyright 2024 Alexander Ames
-- @license MIT
-- @usage
-- local track = require 'lua-midi.track'
-- local event = require 'lua-midi.event'
--
-- -- Create a new track with events
-- local t = track.Track()
-- table.insert(t.events, event.NoteBeginEvent(0, 0, 60, 100))
-- table.insert(t.events, event.NoteEndEvent(480, 0, 60, 0))

local llx = require 'llx'
local compat = require 'llx.compat'
local midi_io = require 'lua-midi.io'
local midi_event = require 'lua-midi.event'
local validation = require 'lua-midi.validation'

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class

--- Create a fresh running-status context for reading or writing events.
-- @local
local function _new_context()
  return { previous_command_byte = 0 }
end

--- List the events of a track with their absolute ticks.
-- @return table Array of {tick=, event=}
-- @local
local function _entries(track)
  local entries = {}
  local tick = 0
  for i, event in ipairs(track.events) do
    tick = tick + event.time_delta
    entries[i] = {tick = tick, event = event}
  end
  return entries
end

--- Whether an event ends a track.
-- @local
local function _is_end(event)
  return event.class == midi_event.EndOfTrackEvent
end

--- Pair the note on and note off events among a track's entries.
-- A note off ends the oldest sounding note of its channel and number.
-- @return table Array of {on=, off=} entries by start; off is nil for a
--   note that is never ended
-- @local
local function _pair_notes(entries)
  local pairs_list = {}
  local sounding = {}
  for _, entry in ipairs(entries) do
    local event = entry.event
    local is_on = event.class == midi_event.NoteBeginEvent
    if is_on or event.class == midi_event.NoteEndEvent then
      local key = event.channel * 128 + event.note_number
      local queue = sounding[key] or {first = 1}
      sounding[key] = queue
      if is_on and event.velocity > 0 then
        local pair = {on = entry, key = key}
        table.insert(pairs_list, pair)
        table.insert(queue, pair)
      elseif queue[queue.first] then
        queue[queue.first].off = entry
        queue.first = queue.first + 1
      end
    end
  end
  return pairs_list
end

--- A note: a note on event together with the note off that ends it.
-- @type Note
-- @field start number Absolute tick at which the note starts
-- @field duration number Length in ticks
-- @field channel number MIDI channel (0-15)
-- @field note_number number MIDI note number (0-127)
-- @field velocity number Attack velocity (1-127)
-- @field release_velocity number Release velocity (0-127)
-- @field is_terminated boolean False if no note off was found, in which
--   case the note lasts until the end of the track
Note = class 'Note' {
  __init = function(self, start, duration, channel, note_number, velocity,
                    release_velocity, is_terminated)
    self.start = start
    self.duration = duration
    self.channel = channel
    self.note_number = note_number
    self.velocity = velocity
    self.release_velocity = release_velocity or 0
    self.is_terminated = is_terminated ~= false
  end,

  __tostring = function(self)
    return compat.format(
      'Note(start=%d, duration=%d, channel=%d, note=%d, velocity=%d)',
      self.start, self.duration, self.channel, self.note_number,
      self.velocity)
  end,
}

--- Track class representing a single MIDI track.
-- A track contains a list of MIDI events with delta times.
-- @type Track
-- @field events List List of MIDI events
Track = class 'Track' {
  --- Create a new Track.
  -- @function Track:__init
  -- @param events List Optional list of MIDI events (default: empty list)
  -- @return Track A new Track instance
  __init = function(self, events)
    self.events = events or llx.List{}
  end,

  --- Iterate over the events with their absolute ticks.
  -- @return function Iterator giving the tick and the event
  -- @usage
  -- for tick, event in track:absolute_events() do print(tick, event) end
  absolute_events = function(self)
    local tick, i = 0, 0
    return function()
      i = i + 1
      local event = self.events[i]
      if not event then return nil end
      tick = tick + event.time_delta
      return tick, event
    end
  end,

  --- Create a track from events at absolute ticks.
  -- The events are cloned and put in order; those at the same tick keep
  -- the order they are given in. End of Track events are replaced by a
  -- single one at the end.
  -- @param entries table Array of {tick=, event=}
  -- @return Track A new track
  from_absolute = function(entries)
    local ordered = {}
    local last_tick = 0
    for i, entry in ipairs(entries) do
      last_tick = math.max(last_tick, entry.tick)
      if not _is_end(entry.event) then
        table.insert(ordered,
          {tick = entry.tick, event = entry.event, order = i})
      end
    end
    table.sort(ordered, function(a, b)
      if a.tick ~= b.tick then return a.tick < b.tick end
      return a.order < b.order
    end)

    local track = Track()
    local tick = 0
    for _, entry in ipairs(ordered) do
      local event = entry.event:clone()
      event.time_delta = entry.tick - tick
      tick = entry.tick
      table.insert(track.events, event)
    end
    table.insert(track.events, midi_event.EndOfTrackEvent(last_tick - tick))
    return track
  end,

  --- Get the length of the track.
  -- @return number Absolute tick of the last event
  get_length = function(self)
    local tick = 0
    for _, event in ipairs(self.events) do tick = tick + event.time_delta end
    return tick
  end,

  --- Get the notes of the track.
  -- Pairs each note on with the note off that ends it. A note on with
  -- velocity 0 counts as a note off.
  -- @return List List of `Note` objects by start
  get_notes = function(self)
    local entries = _entries(self)
    local length = self:get_length()
    local notes = llx.List{}
    for _, pair in ipairs(_pair_notes(entries)) do
      local on, off = pair.on, pair.off
      local event = on.event
      table.insert(notes, Note(
        on.tick, (off and off.tick or length) - on.tick,
        event.channel, event.note_number, event.velocity,
        off and off.event.velocity or 0, off ~= nil))
    end
    return notes
  end,

  --- Merge tracks into one, keeping every event at its absolute tick.
  -- @param tracks table Array of tracks
  -- @return Track A new track
  merge = function(tracks)
    local merged = {}
    for _, track in ipairs(tracks) do
      for _, entry in ipairs(_entries(track)) do
        table.insert(merged, entry)
      end
    end
    return Track.from_absolute(merged)
  end,

  --- Split the track by channel.
  -- All of the new tracks have the length of this one.
  -- @return List A track with the events that have no channel, such as
  --   tempo and text, followed by one for each channel in use
  split_channels = function(self)
    local groups = {}
    for channel = -1, 15 do groups[channel] = {} end
    local length = self:get_length()
    for _, entry in ipairs(_entries(self)) do
      table.insert(groups[entry.event.channel or -1], entry)
    end
    local tracks = llx.List{}
    for channel = -1, 15 do
      local group = groups[channel]
      if channel == -1 or #group > 0 then
        table.insert(group,
          {tick = length, event = midi_event.EndOfTrackEvent(0)})
        table.insert(tracks, Track.from_absolute(group))
      end
    end
    return tracks
  end,

  --- Transpose the notes of the track.
  -- Key signature events are not changed.
  -- @function Track:transpose
  -- @param semitones number Semitones to move up, or down if negative
  -- @param options table Optional settings. Channel 9 holds percussion in
  --   General MIDI and is left alone unless `percussion = true`.
  -- @return Track A new track
  -- @raise error if a note would leave the range 0-127
  transpose = function(self, semitones, options)
    local track = self:clone()
    for _, event in ipairs(track.events) do
      if event.note_number
          and (event.channel ~= 9 or options and options.percussion) then
        local note_number = event.note_number + semitones
        validation.assert_note(note_number)
        event.note_number = note_number
      end
    end
    return track
  end,

  --- Move the notes of the track towards a grid.
  -- Notes keep their length, but are cut short where they would run into
  -- the next note of the same pitch. Other events stay in place.
  -- @function Track:quantize
  -- @param grid number Grid spacing in ticks
  -- @param options table Optional settings: `strength`, how far to move
  --   notes, from 0 to 1 (default 1), and `ends`, true to move the end of
  --   each note to the grid too, giving it at least one grid step
  -- @return Track A new track
  quantize = function(self, grid, options)
    assert(type(grid) == 'number' and grid >= 1 and grid % 1 == 0,
      'Grid must be a positive whole number of ticks')
    local strength = options and options.strength or 1
    assert(strength >= 0 and strength <= 1, 'Strength must be 0-1')

    local function snap(tick)
      local target = math.floor(tick / grid + 0.5) * grid
      return math.floor(tick + (target - tick) * strength + 0.5)
    end

    local entries = _entries(self)
    local previous = {}
    for _, pair in ipairs(_pair_notes(entries)) do
      local on, off = pair.on, pair.off
      local original_start = on.tick
      on.tick = snap(original_start)
      if off then
        local original_end = off.tick
        if options and options.ends then
          off.tick = snap(original_end)
          if off.tick <= on.tick and original_end > original_start then
            off.tick = on.tick + grid
          end
        else
          off.tick = on.tick + original_end - original_start
        end
        pair.original_end = original_end
      end
      local before = previous[pair.key]
      if before and before.off and before.original_end <= original_start then
        before.off.tick = math.min(before.off.tick, on.tick)
      end
      previous[pair.key] = pair
    end
    return Track.from_absolute(entries)
  end,

  --- Serialize track event data to a string buffer.
  -- Appends the End of Track event every track must finish with if the
  -- last event is not one already.
  -- @return string The serialized track data
  -- @local
  _serialize_events = function(self)
    local parts = {}
    local buffer = {
      write = function(_, s) parts[#parts + 1] = s end
    }
    local context = _new_context()
    for _, event in ipairs(self.events) do
      event:write(buffer, context)
    end
    local last = self.events[#self.events]
    if not last or last.class ~= midi_event.EndOfTrackEvent then
      midi_event.EndOfTrackEvent(0):write(buffer, context)
    end
    return table.concat(parts)
  end,

  --- Read a Track from the given file handle.
  -- Expects the 'MTrk' chunk header at the current file position.
  -- @param file file A binary input file handle
  -- @param options table Optional; see `MidiFile.read`
  -- @return Track A Track object populated with parsed events
  -- @raise error if 'MTrk' header is missing or track is malformed
  read = function(file, options)
    assert(file:read(4) == 'MTrk', "Expected 'MTrk' chunk")
    return Track._read_body(file, options)
  end,

  --- Read a track chunk whose 'MTrk' identifier is already consumed.
  -- @param file file A binary input file handle
  -- @param options table Optional; see `MidiFile.read`
  -- @return Track A Track object populated with parsed events
  -- @local
  _read_body = function(file, options)
    local track = Track()
    local track_byte_length = midi_io.readUInt32be(file)
    local reader = midi_io.string_reader(
      midi_io.readBytes(file, track_byte_length))
    local context = _new_context()
    context.lenient = options and options.lenient
    -- An event running past the declared length raises an EOF error.
    while reader:seek() < track_byte_length do
      table.insert(track.events, midi_event.Event.read(reader, context))
    end
    return track
  end,

  --- Write a Track to the given file handle.
  -- An End of Track event is added if the track does not end with one.
  -- Serializes events to a buffer in a single pass, then
  -- writes the header with the correct byte length.
  -- @function Track:write
  -- @param file file A binary output file handle
  write = function(self, file)
    local track_data = self:_serialize_events()
    file:write('MTrk')
    midi_io.writeUInt32be(file, #track_data)
    file:write(track_data)
  end,

  --- Equality comparison for tracks.
  -- Two tracks are equal if they have the same number of
  -- events and all events are equal.
  -- @param other Track The track to compare with
  -- @return boolean True if equal
  __eq = function(self, other)
    if self.class ~= other.class then return false end
    if #self.events ~= #other.events then return false end
    for i = 1, #self.events do
      if self.events[i] ~= other.events[i] then return false end
    end
    return true
  end,

  --- Create an independent copy of this track.
  -- Clones all events so the copy shares no mutable state.
  -- @return Track A new track equal to this one
  clone = function(self)
    local cloned_events = llx.List{}
    for _, event in ipairs(self.events) do
      table.insert(cloned_events, event:clone())
    end
    return Track(cloned_events)
  end,

  --- Returns a human-readable string representation of the track.
  -- Includes all events in order.
  -- @return string String representation of the track
  __tostring = function(self)
    local event_strings = {}
    for i, event in ipairs(self.events) do
      event_strings[i] = tostring(event)
    end
    return compat.format('Track{events={%s}}',
                         table.concat(event_strings, ', '))
  end,
}

return _M
