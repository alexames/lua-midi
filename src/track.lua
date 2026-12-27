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
local arguments = require 'lua-midi.arguments'
local midi_io = require 'lua-midi.io'
local midi_event = require 'lua-midi.event'
local playback_state = require 'lua-midi.playback_state'
local validation = require 'lua-midi.validation'

-- Names looked up in the module environment go through a function, which is
-- slow for those used on every event.
local assert, error, ipairs, math = assert, error, ipairs, math
local pcall, table = pcall, table
local rawequal = rawequal
local tostring, type = tostring, type

local _ENV, _M = llx.environment.create_module_environment()
local class = llx.class
local EndOfTrackEvent = midi_event.EndOfTrackEvent

--- Create a fresh running-status context for reading or writing events.
-- @local
local function _new_context()
  return { previous_command_byte = 0 }
end

-- Types of the meta events that apply to what follows them
local IS_ROUTING_TYPE = {
  [midi_event.PortChannelPrefixEvent.meta_command] = true,
  [midi_event.PrefixAssignmentEvent.meta_command] = true,
}

--- List the events of a track with their absolute ticks.
-- MIDI Port and Channel Prefix events that are plain meta events are replaced
-- by events of the class for their type.
-- @return table Array of {tick=, event=}
-- @local
local function _entries(track)
  local MetaEvent = midi_event.MetaEvent
  local entries = {}
  local tick = 0
  for i, event in ipairs(track.events) do
    tick = tick + event.time_delta
    local entry = {tick = tick, event = event}
    if event.class == MetaEvent and IS_ROUTING_TYPE[event.meta_command] then
      entry.event =
        MetaEvent.types[event.meta_command](event.time_delta, event.data)
    end
    entries[i] = entry
  end
  return entries
end

--- Whether an event ends a track.
-- @local
local function _is_end(event)
  return rawequal(event.class, EndOfTrackEvent)
end

-- The longest delta time a variable-length quantity can hold
local MAX_TIME_DELTA = 0x0FFFFFFF

--- Put entries in order of their ticks, keeping the order of equal ones.
-- @return table A new array of the same entries
-- @local
local function _sorted(entries)
  local ordered = {}
  for i, entry in ipairs(entries) do ordered[i] = {entry = entry, order = i} end
  table.sort(ordered, function(a, b)
    if a.entry.tick ~= b.entry.tick then return a.entry.tick < b.entry.tick end
    return a.order < b.order
  end)
  for i, item in ipairs(ordered) do ordered[i] = item.entry end
  return ordered
end

--- Whether a MIDI Channel Prefix event can give an event its channel.
-- @local
local function _takes_prefix(event)
  return midi_event.TextMetaEvent:__isinstance(event)
    or event.class == midi_event.MetaEvent  -- of an unknown type
    or event.class == midi_event.SequencerSpecificEvent
    or event.class == midi_event.SystemExclusiveEvent
    or event.class == midi_event.EscapeEvent
end

--- Whether an event is sent to the port of its track.
-- @local
local function _takes_port(event)
  return event.channel ~= nil or not midi_event.MetaEvent:__isinstance(event)
end

--- Follow MIDI Port and Channel Prefix events, which apply to the events
-- after them. A prefix lasts until the next channel event.
-- @return table State with the port and prefix in effect, and a method to
--   advance it past an event
-- @local
local function _new_routing()
  return {
    advance = function(self, event)
      if event.class == midi_event.PortChannelPrefixEvent then
        self.port = event:get_port() or self.port
      elseif event.class == midi_event.PrefixAssignmentEvent then
        self.prefix = event:get_channel() or self.prefix
      elseif event.channel then
        self.prefix = nil
      end
    end,
  }
end

--- Record the port and channel prefix that apply to the entries of a track.
-- The port is 0 where the track does not give one. MIDI Port and Channel
-- Prefix events that are to be dropped do not count.
-- @local
local function _record_routing(entries)
  local routing = _new_routing()
  for _, entry in ipairs(entries) do
    local class = entry.event.class
    if not (entry.is_dropped
        and (class == midi_event.PortChannelPrefixEvent
          or class == midi_event.PrefixAssignmentEvent)) then
      routing:advance(entry.event)
    end
    if _takes_port(entry.event) then entry.port = routing.port or 0 end
    if _takes_prefix(entry.event) then entry.prefix = routing.prefix end
  end
  return entries
end

--- Whether an event is information in a file, not sent to a device.
-- @local
local function _is_information(event)
  return midi_event.MetaEvent:__isinstance(event)
    and event.class ~= midi_event.PortChannelPrefixEvent
end

--- Whether an entry has a channel prefix, or its event starts one.
-- @local
local function _has_prefix(entry)
  return entry.prefix ~= nil
    or entry.event.class == midi_event.PrefixAssignmentEvent
      and entry.event:get_channel() ~= nil
end

--- Whether any of some entries has a channel prefix or starts one.
-- @local
local function _is_any_prefixed(entries)
  for _, entry in ipairs(entries) do
    if _has_prefix(entry) then return true end
  end
  return false
end

--- Tell for which entries one that could get a channel prefix but has none
-- is still to come, or is the entry itself, at the same tick and before the
-- next channel event.
-- @return table Array of booleans
-- @local
local function _find_unprefixed(entries)
  local is_ahead = {}
  local tick
  local is_any = false
  for i = #entries, 1, -1 do
    local entry = entries[i]
    if entry.tick ~= tick or entry.event.channel then is_any = false end
    tick = entry.tick
    is_any = is_any or _takes_prefix(entry.event) and not entry.prefix
    is_ahead[i] = is_any
  end
  return is_ahead
end

--- Put entries that have no channel prefix ahead of those that do.
-- Only a channel event ends a prefix, so an entry that could get one but has
-- none must not follow an entry with one until then. This reorders the
-- entries of a tick between two channel events up to the last of the former,
-- but keeps the order of either kind and of everything that is sent to a
-- device.
-- @param entries table Array of entries in order
-- @return table Array of the same entries
-- @local
local function _unprefixed_first(entries)
  if not _is_any_prefixed(entries) then return entries end
  local is_ahead = _find_unprefixed(entries)
  local ordered, held = {}, {}
  local is_sending_held = false
  local tick
  for i, entry in ipairs(entries) do
    if #held > 0 and (entry.tick ~= tick or not is_ahead[i]) then
      for _, other in ipairs(held) do table.insert(ordered, other) end
      held, is_sending_held = {}, false
    end
    tick = entry.tick
    local is_sent = not _is_information(entry.event)
    if _has_prefix(entry) or is_sent and is_sending_held then
      table.insert(held, entry)
      is_sending_held = is_sending_held or is_sent
    else
      table.insert(ordered, entry)
    end
  end
  for _, other in ipairs(held) do table.insert(ordered, other) end
  return ordered
end

--- Add the MIDI Port and Channel Prefix events that entries need to keep
-- their recorded routing in a new order.
-- @param entries table Array of entries in order
-- @param is_ordered boolean Whether `_unprefixed_first` is done already
-- @return table A new array of entries
-- @local
local function _restore_routing(entries, is_ordered)
  if not is_ordered then entries = _unprefixed_first(entries) end
  local routing = _new_routing()
  local restored = {}
  local function add(tick, event)
    table.insert(restored, {tick = tick, event = event})
    routing:advance(event)
  end
  for _, entry in ipairs(entries) do
    if entry.port and entry.port ~= (routing.port or 0) then
      add(entry.tick, midi_event.PortChannelPrefixEvent(0, {entry.port}))
    end
    if entry.prefix and entry.prefix ~= routing.prefix then
      add(entry.tick, midi_event.PrefixAssignmentEvent(0, {entry.prefix}))
    end
    add(entry.tick, entry.event)
  end
  return restored
end

--- Leave out MIDI Port events that make no difference to what is sent.
-- @param entries table Array of entries in order, given by
--   `_restore_routing`
-- @return table A new array of the entries that are left
-- @local
local function _without_idle_ports(entries)
  local kept = {}
  local port = 0
  local last  -- index of a Port event that nothing was sent after so far
  for _, entry in ipairs(entries) do
    local event = entry.event
    if event.class == midi_event.PortChannelPrefixEvent then
      if event:get_port() then
        if last then table.remove(kept, last) end
        table.insert(kept, entry)
        last = #kept
      end
    else
      if last and _takes_port(event) then
        local new_port = kept[last].event:get_port()
        if new_port == port then table.remove(kept, last) end
        port, last = new_port, nil
      end
      table.insert(kept, entry)
    end
  end
  if last then table.remove(kept, last) end
  return kept
end

--- Get the number of the note of an event.
-- @local
local function _note_number(event)
  local number = event.note_number
  -- It may be a member of an enum.
  return type(number) == 'table' and llx.tointeger(number) or number
end

-- Settings that apply to all tracks
local IS_SHARED_SETTING = {
  [midi_event.SetTempoEvent] = true,
  [midi_event.TimeSignatureEvent] = true,
  [midi_event.KeySignatureEvent] = true,
}

-- Meta events that belong to a place in the music, also at the start
local IS_PLACED = {
  [midi_event.LyricEvent] = true,
  [midi_event.MarkerEvent] = true,
  [midi_event.CueEvent] = true,
}

-- Controllers that hold the notes sounding when they are pressed
local IS_PEDAL = {[64] = true, [66] = true, [69] = true}

--- Follow what is sent at the tick where one group of tracks ends and the
-- next one starts.
-- The order of two events on one port matters if they are
-- - notes of the same channel and number
-- - a note off and a pedal of its channel
-- - other events of the same channel, one of which may be a note on
-- - a system message and anything but a note off before it
-- @return table State with methods to add an entry that ends a group, with
--   the index of its track, and to get the last track with an entry that
--   has to come before another one, or 0
-- @local
local function _new_seam()
  -- Track indexes: of notes by address and number, of channel events other
  -- than note offs by address and by port, and of system messages by port
  local notes, others, sent, system = {}, {}, {}, {}

  local function raise(indexes, key, index)
    indexes[key] = math.max(indexes[key] or 0, index)
  end

  local function get_address(entry)
    return entry.port * 16 + entry.event.channel
  end

  local function is_note(event)
    return event.class == midi_event.NoteBeginEvent
      or event.class == midi_event.NoteEndEvent
  end

  return {
    add = function(_, entry, index)
      local event, port = entry.event, entry.port or 0
      if not event.channel then
        raise(system, port, index)
        return
      end
      local address = get_address(entry)
      if is_note(event) then
        notes[address] = notes[address] or {}
        raise(notes[address], _note_number(event), index)
      end
      if event.class ~= midi_event.NoteEndEvent then
        raise(others, address, index)
        raise(sent, port, index)
      end
    end,

    last_before = function(_, entry)
      local event, port = entry.event, entry.port or 0
      if midi_event.MetaEvent:__isinstance(event) then return 0 end
      local last = system[port] or 0
      if not event.channel then return math.max(last, sent[port] or 0) end
      local address = get_address(entry)
      last = math.max(last, others[address] or 0)
      local ended = notes[address] or {}
      if is_note(event) then
        last = math.max(last, ended[_note_number(event)] or 0)
      elseif IS_PEDAL[playback_state.controller_number(event) or -1] then
        for _, index in pairs(ended) do last = math.max(last, index) end
      end
      return last
    end,
  }
end

--- Divide the first track of a group that has to be moved.
-- What it tells about the whole group stays in the first track. This is its
-- tempo and signatures, and all other information without a channel prefix,
-- or if the track also has channel events, only its names. These are its own
-- too then, so they are repeated for the channel events that follow them.
-- @param entries table Array of entries in order, with their routing
-- @return table Array of the entries that stay
-- @return table Array of the entries to move
-- @local
local function _divide_first(entries)
  local has_channel = false
  for _, entry in ipairs(entries) do
    has_channel = has_channel or entry.event.channel ~= nil
  end

  local staying, moved = {}, {}
  local name  -- one that no channel event has followed yet
  for _, entry in ipairs(entries) do
    local event = entry.event
    local class = event.class
    if IS_SHARED_SETTING[class] or not entry.prefix and _is_information(event)
        and (not has_channel or class == midi_event.SequenceNameEvent) then
      table.insert(staying, entry)
      -- The first name at a tick counts.
      if class == midi_event.SequenceNameEvent
          and not (name and name.tick == entry.tick) then
        name = {tick = entry.tick, event = event}
      end
    else
      if name and event.channel then
        table.insert(moved, name)
        name = nil
      end
      table.insert(moved, entry)
    end
  end
  return staying, moved
end

--- Find the packets of system exclusive messages that are split over several
-- events.
-- @param entries table Array of entries in order, with their routing
-- @return table Set of the indexes of the packets
-- @local
local function _find_packets(entries)
  local is_packet = {}
  local starts = {}  -- by port, the first packet of an unfinished message
  for i, entry in ipairs(entries) do
    local event, port = entry.event, entry.port
    if event.class == midi_event.SystemExclusiveEvent then
      starts[port] = not event.is_terminated and i or nil
    elseif event.class == midi_event.EscapeEvent and starts[port] then
      is_packet[starts[port]], is_packet[i] = true, true
      if event.data[#event.data] == 0xF7 then starts[port] = nil end
    end
  end
  return is_packet
end

--- Choose the track of every entry when splitting by channel.
-- This is the track of its channel or channel prefix, or else the first one.
-- The tracks play one after the other at each tick, so a system message is
-- moved to another one if that is needed to keep it
-- - in order with the other system messages of its port
-- - before what follows it, except for note offs
-- - after what comes before it, except for notes, as far as the others allow
-- A system exclusive message in several packets always goes to the first
-- track. It may come before settings there, but the first two rules hold for
-- it and for all other messages.
-- @param entries table Array of entries in order, with their routing
-- @return table Array of the channel for each entry, -1 for the first track
-- @local
local function _split_by_channel(entries)
  local is_packet = _find_packets(entries)
  local channels = {}
  for i, entry in ipairs(entries) do
    -- Nothing in the first track would end the prefix.
    if is_packet[i] then entry.prefix = nil end
    local channel = entry.event.channel or entry.prefix or -1
    channels[i] = channel <= 15 and channel or -1
  end

  -- By port, the first track with something that follows at the same tick
  local limits, first, tick = {}, nil, nil
  for i = #entries, 1, -1 do
    local entry = entries[i]
    local event, port = entry.event, entry.port
    if entry.tick ~= tick then tick, first = entry.tick, {} end
    limits[i] = first[port or 0] or 15
    local is_note_off = event.class == midi_event.NoteEndEvent
      or event.class == midi_event.NoteBeginEvent and event.velocity == 0
    if event.channel and not is_note_off or is_packet[i] then
      first[port] = math.min(limits[i], channels[i])
    end
  end

  -- By port, the channels of what comes before at the same tick, and the
  -- track of the last system message
  local before, last = nil, nil
  tick = nil
  for i, entry in ipairs(entries) do
    local event, port = entry.event, entry.port
    if entry.tick ~= tick then tick, before, last = entry.tick, {}, {} end
    if event.channel then
      if event.class ~= midi_event.NoteBeginEvent
          and event.class ~= midi_event.NoteEndEvent then
        before[port] = before[port] or {}
        before[port][event.channel] = true
      end
    elseif port and not is_packet[i] then  -- a whole system message
      local channel = math.max(channels[i], last[port] or -1)
      for other = limits[i], channel + 1, -1 do
        if before[port] and before[port][other] then
          channel = other
          break
        end
      end
      channel = math.min(channel, limits[i])
      if channel == -1 and channels[i] ~= -1 then entry.prefix = nil end
      channels[i], last[port] = channel, channel
    end
  end
  return channels
end

--- Get the number that stands for the port, channel and number of a note.
-- @local
local function _note_key(port, event)
  return (port * 16 + event.channel) * 128 + _note_number(event)
end

--- Pair the note on and note off events among a track's entries.
-- A note off ends the oldest sounding note of its port, channel and number.
-- @return table Array of notes by start. Each has its entries `on` and `off`
--   with their ticks `start` and `finish`, its `port`, a `key` for its port,
--   channel and number, the array `notes` of all with that key, and in it
--   the index `next` of the first that starts at `finish` or after it. A
--   note that is never ended has no `off`, `finish`, `notes` and `next`.
-- @return table Array of the note offs that end no note, with `off`,
--   `notes` and `next`, the index of the first note after the note off
-- @local
local function _pair_notes(entries)
  local pairs_list, strays = {}, {}
  local by_key = {}
  local port = 0
  for _, entry in ipairs(entries) do
    local event = entry.event
    if event.class == midi_event.PortChannelPrefixEvent then
      port = event:get_port() or port
    end
    local is_on = event.class == midi_event.NoteBeginEvent
    if is_on or event.class == midi_event.NoteEndEvent then
      local key = _note_key(port, event)
      local notes = by_key[key] or {first = 1}  -- the first one sounding
      by_key[key] = notes
      if is_on and event.velocity > 0 then
        local pair = {on = entry, key = key, port = port, start = entry.tick}
        table.insert(pairs_list, pair)
        table.insert(notes, pair)
        if notes.tick ~= entry.tick then
          notes.tick, notes.first_at_tick = entry.tick, #notes
        end
      elseif notes[notes.first] then
        local pair = notes[notes.first]
        notes.first = notes.first + 1
        pair.off, pair.finish = entry, entry.tick
        pair.notes = notes
        pair.next =
          notes.tick == entry.tick and notes.first_at_tick or #notes + 1
      else
        table.insert(strays, {off = entry, notes = notes, next = #notes + 1})
      end
    end
  end
  return pairs_list, strays
end

--- Put note offs ahead of later notes that they have come to meet.
-- Where a note overlapped a later one with its key, and ticks have changed
-- so that it ends when that one starts, its note off has to come first.
-- After the note on, a device could take it to end both. The note offs with
-- that key in between go along, to keep their order.
-- @param entries table Array of entries in order of their new ticks
-- @param note_pairs table The notes among them, with their former ticks; see
--   `_pair_notes`
-- @return table Array of the same entries
-- @local
local function _ends_first(entries, note_pairs)
  -- Number the groups of entries at one tick. A MIDI Channel Prefix event
  -- starts a new one, as it would apply to other text if note offs, which
  -- end its effect, were moved past it. So does an entry with a recorded
  -- prefix, which may need such an event.
  local group, tick = 0, nil
  for i, entry in ipairs(entries) do
    if entry.tick ~= tick or entry.prefix
        or entry.event.class == midi_event.PrefixAssignmentEvent then
      group, tick = group + 1, entry.tick
    end
    entry.index, entry.group = i, group
  end

  local is_moved = {}
  local ends_before = {}  -- the note offs to put before a note on, last first
  -- By key and group: the next note `on`, its former tick `start`, and
  -- `limit`, the note on that note offs have to come before
  local by_key = {}
  for i = #note_pairs, 1, -1 do
    local pair = note_pairs[i]
    local on, off = pair.on, pair.off
    if not on.is_dropped then
      local groups = by_key[pair.key] or {}
      by_key[pair.key] = groups
      local at_end = off and groups[off.group]
      if at_end then
        if at_end.start < pair.finish then at_end.limit = at_end.on end
        local limit = at_end.limit
        if limit and limit.index < off.index then
          is_moved[off] = true
          ends_before[limit] = ends_before[limit] or {}
          table.insert(ends_before[limit], off)
        end
      end
      local at_start = groups[on.group] or {}
      groups[on.group] = at_start
      at_start.on, at_start.start = on, pair.start
    end
  end

  if next(is_moved) == nil then return entries end

  local ordered = {}
  for _, entry in ipairs(entries) do
    local ends = ends_before[entry]
    for i = ends and #ends or 0, 1, -1 do table.insert(ordered, ends[i]) end
    if not is_moved[entry] then table.insert(ordered, entry) end
  end
  return ordered
end

-- What `Track:transpose` does with note numbers that are out of range, by
-- the name of the option. Nil leaves the note out.
local OUT_OF_RANGE = {
  error = function(note_number, level)
    local _, problem = validation.validate_note(note_number)
    error(problem, level + 2)  -- counted from where `transpose` was called
  end,
  octave = function(note_number)
    if note_number < 0 then return note_number % 12 end
    return note_number - 12 * math.ceil((note_number - 127) / 12)
  end,
  clamp = function(note_number)
    return math.max(0, math.min(note_number, 127))
  end,
  drop = function() return nil end,
}

--- Transpose a key signature given as a number of sharps or flats.
-- @local
local function _transpose_key(sharps_flats, semitones)
  if semitones % 12 == 0 then return sharps_flats end
  -- A semitone is 7 steps on the circle of 12 fifths.
  local result = (sharps_flats + 7 * semitones + 5) % 12 - 5
  -- 6 sharps and 6 flats are equivalent; keep to the kind there was.
  if result == 6 and sharps_flats < 0 then return -6 end
  return result
end

--- Leave out note offs that ended no note before but would end one now.
-- @param entries table Array of entries in playing order, with their ports
-- @param strays table The note offs without a note; see `_pair_notes`
-- @return table Array of the entries that are left
-- @local
local function _without_strays_in_notes(entries, strays)
  if #strays == 0 then return entries end
  local is_stray = {}
  for _, stray in ipairs(strays) do is_stray[stray.off] = true end
  local kept = {}
  local sounding = {}  -- the number of notes by key
  for _, entry in ipairs(entries) do
    local event = entry.event
    local is_on = event.class == midi_event.NoteBeginEvent
    if is_on or event.class == midi_event.NoteEndEvent then
      local key = _note_key(entry.port, event)
      local count = sounding[key] or 0
      if not is_stray[entry] then
        sounding[key] = is_on and event.velocity > 0 and count + 1 or count - 1
      end
      entry.is_dropped = is_stray[entry] and count > 0
    end
    if not entry.is_dropped then table.insert(kept, entry) end
  end
  return kept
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
-- @field port number MIDI port, 0 unless the track has MIDI Port events
Note = class 'Note' {
  __init = function(self, start, duration, channel, note_number, velocity,
                    release_velocity, is_terminated, port)
    self.start = start
    self.duration = duration
    self.channel = channel
    self.note_number = note_number
    self.velocity = velocity
    self.release_velocity = release_velocity or 0
    self.is_terminated = is_terminated ~= false
    self.port = port or 0
  end,

  __eq = function(self, other)
    return self.class == other.class
       and self.start == other.start
       and self.duration == other.duration
       and self.channel == other.channel
       and self.note_number == other.note_number
       and self.velocity == other.velocity
       and self.release_velocity == other.release_velocity
       and self.is_terminated == other.is_terminated
       and self.port == other.port
  end,

  --- Create an independent copy of this note.
  -- @return Note A new note equal to this one
  clone = function(self)
    return Note(self.start, self.duration, self.channel, self.note_number,
      self.velocity, self.release_velocity, self.is_terminated, self.port)
  end,

  __tostring = function(self)
    return compat.format(
      'Note(start=%d, duration=%d, channel=%d, note=%d, velocity=%d)',
      self.start, self.duration, self.channel, self.note_number,
      self.velocity)
  end,
}

--- Get the note that a pair of entries makes up; see `_pair_notes`.
-- @param pair table The pair
-- @param length number Length of the track, the end of a note without end
-- @local
local function _new_note(pair, length)
  local event, off = pair.on.event, pair.off
  return Note(pair.start, (pair.finish or length) - pair.start,
    event.channel, pair.key % 128, event.velocity,
    off and off.event.velocity or 0, off ~= nil, pair.port)
end

--- Create the entries for the events of a note.
-- Both have what `_arrange_notes` needs: the `key`, `start` and `finish` of
-- the note, its `index` and whether they are its start.
-- @param note Note The note
-- @param index number Its index among all notes that are written
-- @param is_ended boolean Whether the note has a note off
-- @return table Entry of the note on
-- @return table Entry of the note off, or nil
-- @local
local function _new_note_entries(note, index, is_ended)
  local on = midi_event.NoteBeginEvent(
    0, note.channel, note.note_number, note.velocity)
  local port = note.port or 0
  local key = _note_key(port, on)
  local finish = is_ended and note.start + note.duration or math.huge
  local function new_entry(tick, event, is_start)
    return {tick = tick, event = event, port = port, key = key,
      start = note.start, finish = finish, index = index, is_start = is_start}
  end
  return new_entry(note.start, on, true),
    is_ended and new_entry(finish, midi_event.NoteEndEvent(
      0, note.channel, note.note_number, note.release_velocity or 0),
      false) or nil
end

--- Put other entries in the place of some.
-- @param entries table Array of entries
-- @param places table By entry, the array of those to put in its place
-- @return table A new array of entries
-- @local
local function _with_places(entries, places)
  local replaced = {}
  for _, entry in ipairs(entries) do
    for _, other in ipairs(places[entry] or {entry}) do
      table.insert(replaced, other)
    end
  end
  return replaced
end

--- Write changed notes back to the entries of a track.
-- Events that stay on their tick, port and channel keep their place. Others
-- are moved: note offs before all else at their tick, and note ons after it.
-- A note without length then ends right after its start.
-- @param entries table Array of entries with their ports
-- @param note_pairs table The notes among them, see `_pair_notes`, each with
--   the `note` to write, or nil to leave it out
-- @param length number Length of the new track
-- @return table Array of entries in the order of their ticks, as they are
--   needed by `_arrange_notes`
-- @local
local function _replace_notes(entries, note_pairs, length)
  local places = {}
  local starts, ends = {}, {}  -- what is moved
  for i, pair in ipairs(note_pairs) do
    local note, on, off = pair.note, pair.on, pair.off
    places[on] = {}
    if off then places[off] = {} end
    if note then
      local start, ending = _new_note_entries(note, i,
        note.is_terminated ~= false or note.start + note.duration < length)
      local is_same_channel = start.port == pair.port
        and note.channel == on.event.channel
      local place = starts
      if is_same_channel and start.tick == pair.start then
        place, start.former_key = places[on], pair.key
      end
      table.insert(place, start)
      if ending then
        local has_length = ending.tick > start.tick
        if is_same_channel and ending.tick == pair.finish
            and (has_length or start.former_key) then
          place, ending.former_key = places[off], pair.key
        elseif has_length then
          place = ends
        end
        table.insert(place, ending)
        -- A note on with velocity 0 can stay one.
        if off and off.event.class == midi_event.NoteBeginEvent
            and ending.event.velocity == 0 then
          ending.event = midi_event.NoteBeginEvent(
            0, note.channel, note.note_number, 0)
        end
      end
    end
  end

  local ordered = ends
  for _, entry in ipairs(_with_places(entries, places)) do
    table.insert(ordered, entry)
  end
  for _, entry in ipairs(starts) do table.insert(ordered, entry) end
  table.insert(ordered, {tick = length, event = EndOfTrackEvent(0)})
  return _sorted(ordered)
end

--- Whether the note of an entry comes before that of another one with its
-- key. As a note off ends the oldest note, each ends its own one if both the
-- note ons and the note offs of a tick are in this order.
-- @local
local function _is_note_before(entry, other)
  if entry.start ~= other.start then return entry.start < other.start end
  if entry.finish ~= other.finish then return entry.finish < other.finish end
  return entry.index < other.index
end

--- Whether entries with one key at one tick are in the right order already;
-- see `_arrange_notes`.
-- @local
local function _is_arranged(group)
  local start, ending  -- the last note on and the last note off
  local count = 0  -- how many notes have started here and not ended yet
  local former_key  -- that of these notes, or false if they differ
  for _, entry in ipairs(group) do
    if entry.is_start then
      if start and _is_note_before(entry, start) then return false end
      local is_same = count == 0 or entry.former_key == former_key
      former_key = is_same and entry.former_key
      start, count = entry, count + 1
    else
      if ending and _is_note_before(entry, ending) then return false end
      if entry.start == entry.tick then count = count - 1 end
      if count > 0 and entry.former_key ~= former_key then return false end
      ending = entry
    end
  end
  return true
end

--- Put entries with one key at one tick in order; see `_arrange_notes`.
-- @param group table Array of the entries in order
-- @param places table By entry, the array of those to put in its place; it is
--   added to
-- @local
local function _arrange_group(group, places)
  local starts, ends = {}, {}
  local short_ends = {}  -- by index, the note offs of notes without length
  local start_places, end_places = {}, {}  -- of what was not moved, in order
  for _, entry in ipairs(group) do
    places[entry] = {}
    if entry.is_start then
      table.insert(starts, entry)
      if entry.former_key then table.insert(start_places, entry) end
    elseif entry.start == entry.tick then
      short_ends[entry.index] = entry
    else
      table.insert(ends, entry)
      -- Notes end before others start.
      if entry.former_key then
        table.insert(end_places, starts[1] or entry)
      end
    end
  end
  table.sort(starts, _is_note_before)
  table.sort(ends, _is_note_before)

  -- Moved note offs come first, or right after one that was not moved.
  local kept_count, place = 0, group[1]
  for _, ending in ipairs(ends) do
    if ending.former_key then
      kept_count = kept_count + 1
      place = end_places[kept_count]
    end
    table.insert(places[place], ending)
  end

  -- Moved note ons come last, or right before one that was not moved.
  kept_count = 0
  for _, start in ipairs(starts) do
    place = start_places[kept_count + 1] or group[#group]
    table.insert(places[place], start)
    table.insert(places[place], short_ends[start.index])  -- if there is one
    if start.former_key then kept_count = kept_count + 1 end
  end
end

--- Arrange the events of notes that share a tick, port, channel and number.
-- Each note off then ends its own note, unless a note lies within another.
-- Notes also end before others start, as a device could take a note off to
-- end both, unless they had the same key before and ended after that.
--
-- Where all of this is so already, nothing is moved. Elsewhere, events that
-- were not moved before share the places they had, others are put around
-- them, and notes without length end right after they start.
-- @param entries table Array of entries in order. Those of notes come from
--   `_new_note_entries`. If they were not moved, they also have the key they
--   had before as `former_key`. No note ends before its start.
-- @return table A new array of the same entries
-- @local
local function _arrange_notes(entries)
  local groups = {}
  local latest = {}  -- by key, the last group
  for _, entry in ipairs(entries) do
    if entry.key then
      local group = latest[entry.key]
      if not group or group[1].tick ~= entry.tick then
        group = {}
        latest[entry.key] = group
        table.insert(groups, group)
      end
      table.insert(group, entry)
    end
  end
  local places = {}
  for _, group in ipairs(groups) do
    if not _is_arranged(group) then _arrange_group(group, places) end
  end
  return _with_places(entries, places)
end

--- Leave out MIDI Channel Prefix events that now apply to an entry that had
-- no prefix, as the channel events that ended their effect are gone or come
-- after it.
-- @param entries table Array of entries in order, with their routing. Those
--   with `is_wanted` stay.
-- @return table Array of the entries that are left, in the order of
--   `_unprefixed_first`
-- @local
local function _without_wrong_prefixes(entries)
  if not _is_any_prefixed(entries) then return entries end
  local ordered = _unprefixed_first(entries)
  local is_wrong = false  -- whether a prefix event would be here
  for i = #ordered, 1, -1 do
    local entry = ordered[i]
    local event = entry.event
    if event.class == midi_event.PrefixAssignmentEvent then
      entry.is_dropped = is_wrong and event:get_channel() ~= nil
        and not entry.is_wanted
    elseif event.channel then
      is_wrong = false
    elseif _takes_prefix(event) then
      is_wrong = not entry.prefix
    end
  end
  local kept = {}
  for _, entry in ipairs(ordered) do
    if not entry.is_dropped then table.insert(kept, entry) end
  end
  return kept
end

--- Track class representing a single MIDI track.
-- A track contains a list of MIDI events with delta times.
-- @type Track
-- @field events List List of MIDI events
Track = class 'Track' {
  --- Create a new Track.
  -- @function Track:__init
  -- @param events List|table Optional array of MIDI events (default none). A
  --   List is used as it is, and any other array is copied into one.
  -- @return Track A new Track instance
  __init = function(self, events)
    self.events = Track._to_list(events, 'Events')
  end,

  --- Get a List with the elements of an array, or the array if it is a List.
  -- `llx.List(array)` would call an array that can be called, such as an
  -- `llx.Table`, and never return for a string.
  -- @param array List|table|nil Array to copy
  -- @param name string Name of the array for error messages
  -- @return List The array or a new List
  -- @raise error if it is not an array
  -- @local
  _to_list = function(array, name)
    if llx.List:__isinstance(array) then return array end
    local list = llx.List{}
    if not array then return list end
    arguments.check_at(2, arguments.validate_array(array, name))
    for i, value in ipairs(array) do list[i] = value end
    return list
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
  -- single one at the end. A gap too long for one delta time is bridged with
  -- empty text events.
  -- @param entries table Array of {tick=, event=}
  -- @return Track A new track
  -- @raise error if a tick is negative or not a whole number, or if events
  --   are more than 2^40 ticks apart
  from_absolute = function(entries)
    arguments.check_entries(entries)
    local track = Track()
    local tick, last_tick = 0, 0
    local function append(event, at)
      if at - tick > arguments.MAX_GAP then
        error('Events must not be more than 2^40 ticks apart', 3)
      end
      while at - tick > MAX_TIME_DELTA do
        table.insert(track.events, midi_event.TextEvent(MAX_TIME_DELTA, ''))
        tick = tick + MAX_TIME_DELTA
      end
      event.time_delta = at - tick
      tick = at
      table.insert(track.events, event)
    end

    for _, entry in ipairs(_sorted(entries)) do
      last_tick = math.max(last_tick, entry.tick)
      if not _is_end(entry.event) then
        append(entry.event:clone(), entry.tick)
      end
    end
    append(midi_event.EndOfTrackEvent(0), last_tick)
    return track
  end,

  --- Create a track from notes, the counterpart of `get_notes`.
  -- A note that is not terminated gets no note off, but the track lasts at
  -- least until its end. A note off is taken to end the oldest sounding note
  -- of its pitch. So where a note starts after another of the same port,
  -- channel and number, and that one ends later or is not terminated, reading
  -- the track back swaps their ends. MIDI Port events are added where notes
  -- are on another port than those before.
  -- @param notes table Array of `Note` objects in any order
  -- @return Track A new track
  -- @raise error if a start or duration is not a whole number from 0 to
  --   2^40, if a velocity is 0, which would make a note off, or if another
  --   field is out of range
  -- @usage
  -- local track = Track.from_notes{
  --   Note(0, 480, 0, 60, 100), Note(480, 480, 0, 64, 100)}
  from_notes = function(notes)
    arguments.check_notes(notes)
    local entries, starts = {}, {}
    for i, note in ipairs(notes) do
      local start, ending = _new_note_entries(note, i, note.is_terminated)
      ending = ending
        or {tick = note.start + note.duration, event = EndOfTrackEvent(0)}
      start.former_key, ending.former_key = start.key, ending.key
      table.insert(starts, start)
      -- At the same tick notes end before others start, but not before they
      -- have started themselves.
      table.insert(note.duration > 0 and entries or starts, ending)
    end
    for _, entry in ipairs(starts) do table.insert(entries, entry) end
    return Track.from_absolute(
      _restore_routing(_arrange_notes(_sorted(entries))))
  end,

  --- Get the length of the track.
  -- @return number Absolute tick of the last event
  get_length = function(self)
    local tick = 0
    for _, event in ipairs(self.events) do tick = tick + event.time_delta end
    return tick
  end,

  --- Find the first track name event.
  -- @return SequenceNameEvent|nil The first one without a MIDI Channel
  --   Prefix, which would make it the name of a channel
  -- @return SequenceNameEvent|nil The first one of all
  -- @return number|nil The tick of the first one without a prefix
  -- @local
  _find_name = function(self)
    local routing = _new_routing()
    local first
    local tick = 0
    for _, event in ipairs(self.events) do
      routing:advance(event)
      tick = tick + event.time_delta
      if event.class == midi_event.SequenceNameEvent then
        first = first or event
        if not routing.prefix then return event, first, tick end
      end
    end
    return nil, first
  end,

  --- Get the name of the track.
  -- This is the first one if there are several. In the first track of a file
  -- whose tracks play together, it is the name of the whole song. A name with
  -- a MIDI Channel Prefix is that of a channel, and is only used if there is
  -- no other.
  -- @return string|nil The name, or nil if the track has none
  get_name = function(self)
    local own, first = self:_find_name()
    local event = own or first
    return event and event:get_text()
  end,

  --- Set the name of the track.
  -- This changes the track itself: its first name, or if it has none, one is
  -- added at the start. Names with a MIDI Channel Prefix, which are those of
  -- channels, are left alone.
  -- @function Track:set_name
  -- @param name string The name
  set_name = function(self, name)
    arguments.check(type(name) == 'string', 'Name must be a string')
    local event = self:_find_name()
    if event then
      event:set_text(name)
      return
    end
    -- A sequence number comes before everything else.
    local first = self.events[1]
    local has_number =
      first and first.class == midi_event.SetSequenceNumberEvent
    table.insert(self.events, has_number and 2 or 1,
      midi_event.SequenceNameEvent(0, name))
  end,

  --- Get the notes of the track.
  -- Pairs each note on with the note off that ends it. A note on with
  -- velocity 0 counts as a note off.
  -- @return List List of `Note` objects by start
  get_notes = function(self)
    local length = self:get_length()
    local notes = llx.List{}
    for _, pair in ipairs(_pair_notes(_entries(self))) do
      table.insert(notes, _new_note(pair, length))
    end
    return notes
  end,

  --- Change the notes of the track and leave everything else as it is.
  -- The function gets each note by start. It returns the note to put in its
  -- place, which can be the same one after changing it, or nil to leave it
  -- out. Notes are only written after the last call, so the function can
  -- still change those it returned before, for example to make each one last
  -- until the next.
  --
  -- What moves to another tick, channel or port goes after all else at its
  -- tick if it is the start of a note, and before all else if it is the end,
  -- but the end of a note without length comes right after its start. Where
  -- notes come to share a tick, port, channel and number, those that end
  -- there do so before others start, and in an order that lets each keep its
  -- own note off, unless one lies within another; see `Track.from_notes`.
  -- For that, events of notes that were there before can change places.
  --
  -- Notes with `is_terminated` false have no note off if they last until the
  -- end of the track, which gets longer if a note needs it. Note offs without
  -- a note are left out where they would end one now. Key pressure events are
  -- not changed with their note. A MIDI Channel Prefix lasts until the next
  -- channel event, so it can reach later text if the note event that ended it
  -- is moved or left out.
  -- @function Track:map_notes
  -- @param transform function Called with a `Note`; returns a `Note` or nil
  -- @return Track A new track
  -- @raise error if the function returns something else, if a start or
  --   duration is not a whole number from 0 to 2^40, if a velocity is 0,
  --   which would make a note off, or if another field is out of range
  -- @usage
  -- local staccato = track:map_notes(function(note)
  --   note.duration = math.ceil(note.duration / 2)
  --   return note
  -- end)
  map_notes = function(self, transform)
    arguments.check_function(transform, 'Transform')
    local mapped = self:_map_notes(transform)
    return mapped
  end,

  --- Change the notes of the track; see `map_notes`.
  -- Errors are raised where the function was called that calls this one.
  -- @local
  _map_notes = function(self, transform)
    local entries = _record_routing(_entries(self))
    local note_pairs, strays = _pair_notes(entries)
    local length = self:get_length()
    for _, pair in ipairs(note_pairs) do
      local note = transform(_new_note(pair, length))
      if note and not Note:__isinstance(note) then
        error('Expected a Note or nil, got ' .. tostring(note), 3)
      end
      pair.note = note
    end
    for _, pair in ipairs(note_pairs) do
      if pair.note then
        arguments.check_note(pair.note, 4)
        length = math.max(length, pair.note.start + pair.note.duration)
      end
    end
    local arranged = _arrange_notes(_replace_notes(entries, note_pairs, length))
    return Track.from_absolute(_restore_routing(_without_wrong_prefixes(
      _without_strays_in_notes(arranged, strays)), true))
  end,

  --- Merge tracks into one, keeping every event at its absolute tick.
  -- MIDI Port and Channel Prefix events are added where events of tracks
  -- that differ in them are interleaved. A prefix lasts until the next
  -- channel event, so text without one is put before text of the same tick
  -- that has one. It still gets the prefix of text at an earlier tick if no
  -- channel event lies between them. So does a system exclusive event, which
  -- also gets that of a message at the same tick if it has to stay behind it.
  -- MIDI Port and Channel Prefix events that make no difference are left out.
  -- @param tracks table Array of tracks
  -- @return Track A new track
  merge = function(tracks)
    arguments.check_tracks(tracks)
    local merged = {}
    for _, track in ipairs(tracks) do
      for _, entry in ipairs(_record_routing(_entries(track))) do
        -- Prefix events are added again below where they are needed.
        if entry.event.class ~= midi_event.PrefixAssignmentEvent then
          table.insert(merged, entry)
        end
      end
    end
    local length = 0
    for _, track in ipairs(tracks) do
      length = math.max(length, track:get_length())
    end
    table.insert(merged,
      {tick = length, event = midi_event.EndOfTrackEvent(0)})
    return Track.from_absolute(
      _without_idle_ports(_restore_routing(_sorted(merged))))
  end,

  --- Add events at a tick.
  -- They are put after those the track has at that tick, except that text
  -- goes before text with a MIDI Channel Prefix. Text still gets the prefix
  -- of text at an earlier tick if no channel event lies between them. The
  -- events are sent to the MIDI port in effect there unless they include a
  -- MIDI Port event. The track gets longer if needed.
  --
  -- Add a Channel Prefix event together with its text. The track loses one
  -- that nothing in it uses if it would apply to the added text. One that no
  -- added event uses or ends applies to later text of the track without one.
  -- @function Track:insert
  -- @param tick number Absolute tick that the delta times of the events
  --   count from
  -- @param events TimedEvent|table|Track An event, an array of them, such as
  --   `rpn_events` returns, or a track
  -- @return Track A new track
  -- @usage
  -- local marked = track:insert(960, event.MarkerEvent(0, 'Chorus'))
  insert = function(self, tick, events)
    arguments.check_insert(tick, events)
    if events.time_delta then events = {events} end
    local added = _entries({events = events.events or events})
    local entries = _record_routing(_entries(self))

    local routing, i = _new_routing(), 1
    local has_port = false
    for _, entry in ipairs(_record_routing(added)) do
      entry.tick = entry.tick + tick
      has_port = has_port
        or entry.event.class == midi_event.PortChannelPrefixEvent
      while entries[i] and entries[i].tick <= entry.tick do
        routing:advance(entries[i].event)
        i = i + 1
      end
      if entry.port and not has_port then entry.port = routing.port or 0 end
    end
    for k = #added, 1, -1 do
      local event = added[k].event
      if event.channel or _takes_prefix(event) then break end
      added[k].is_wanted = true
    end
    for _, entry in ipairs(added) do table.insert(entries, entry) end
    return Track.from_absolute(
      _restore_routing(_without_wrong_prefixes(_sorted(entries)), true))
  end,

  --- Keep only some of the events.
  -- The others stay at their ticks, and the track keeps its length. End of
  -- Track events are not passed to the function. Without the channel events
  -- that are removed, the MIDI Channel Prefix of a text can last until later
  -- text. One that would only apply to later text then is left out.
  -- @function Track:filter
  -- @param predicate function Called with each event and its absolute tick;
  --   returns whether to keep the event
  -- @return Track A new track
  -- @usage
  -- local without_bends = track:filter(function(e)
  --   return e.class ~= event.PitchWheelChangeEvent
  -- end)
  filter = function(self, predicate)
    arguments.check_function(predicate, 'Predicate')
    local entries = _entries(self)
    for i, entry in ipairs(entries) do
      entry.is_dropped = not _is_end(entry.event)
        and not predicate(self.events[i], entry.tick)
    end
    local kept = {}
    for _, entry in ipairs(_record_routing(entries)) do
      if not entry.is_dropped then table.insert(kept, entry) end
    end
    table.insert(kept, {tick = self:get_length(), event = EndOfTrackEvent(0)})
    return Track.from_absolute(
      _restore_routing(_without_wrong_prefixes(kept), true))
  end,

  --- Join tracks so that each starts where the one before ends.
  -- Notes that are never ended are ended with their track, but settings of
  -- channels, such as programs and controllers, stay in effect, and so does
  -- a MIDI Channel Prefix until the next channel event. Sequence numbers and
  -- SMPTE offsets are only kept at the start.
  -- @param tracks table Array of tracks
  -- @return Track A new track
  concatenate = function(tracks)
    arguments.check_tracks(tracks)
    local parts = {}
    for i, track in ipairs(tracks) do
      parts[i] = {tracks = {track}, length = track:get_length()}
    end
    return Track._join(parts)[1] or Track.from_absolute{}
  end,

  --- Join groups of tracks that play together.
  -- Simultaneous events are played in the order of the tracks, so what ends
  -- one group must not be in a later track than what starts the next where
  -- their order matters; see `_new_seam`. Events have to stay with their
  -- notes, so a track of the next group is moved down if needed, and with it
  -- all that follow; see also `_divide_first`. Tempo and signatures at the
  -- end of a group go to the first track.
  -- @param parts table Array of {tracks=, length=, settings=}. `length` is
  --   that of the group, and `settings` an optional array of events to add
  --   at its start.
  -- @return List The new tracks
  -- @local
  _join = function(parts)
    local joined = {}
    local offset = 0
    local seam = _new_seam()

    local function add(index, entry)
      for i = #joined + 1, index do joined[i] = {} end
      if entry then table.insert(joined[index], entry) end
    end

    for i, part in ipairs(parts) do
      local is_last = i == #parts
      for _, event in ipairs(part.settings or {}) do
        add(1, {tick = offset, event = event})
      end

      local moves = {}  -- the entries to add, and the index of their track
      local index = 0
      for j, track in ipairs(part.tracks) do
        local entries = _record_routing(_entries(track))
        if not is_last then
          local track_length = track:get_length()
          for _, pair in ipairs(_pair_notes(entries)) do
            if not pair.off then
              table.insert(entries, {
                tick = track_length,
                port = pair.port,
                event = midi_event.NoteEndEvent(
                  0, pair.on.event.channel, pair.on.event.note_number, 0),
              })
            end
          end
        end
        index = index + 1
        for _, entry in ipairs(entries) do
          if entry.tick > 0 then break end
          index = math.max(index, seam:last_before(entry))
        end
        if j == 1 and index > 1 then
          local staying
          staying, entries = _divide_first(entries)
          table.insert(moves, {entries = staying, index = 1})
        end
        table.insert(moves, {entries = entries, index = index})
      end

      if part.length > 0 then seam = _new_seam() end
      local at_end = {}
      for _, move in ipairs(moves) do
        add(move.index)
        for _, entry in ipairs(move.entries) do
          local event = entry.event
          local class = event.class
          local is_at_end = entry.tick == part.length and not is_last
          entry.tick = entry.tick + offset
          if class == midi_event.PortChannelPrefixEvent
              or class == midi_event.PrefixAssignmentEvent
              or i > 1 and (class == midi_event.SetSequenceNumberEvent
                or class == midi_event.SMPTEOffsetEvent) then
            -- The former are added again below where they are needed, and
            -- the latter are only allowed at the start.
          elseif IS_SHARED_SETTING[class] and is_at_end and move.index > 1
          then
            -- Those of the next group follow in the first track.
            table.insert(at_end, entry)
          else
            if is_at_end and not midi_event.MetaEvent:__isinstance(event)
            then
              seam:add(entry, move.index)
            end
            add(move.index, entry)
          end
        end
      end
      for _, entry in ipairs(at_end) do add(1, entry) end
      offset = offset + part.length
    end

    local tracks = llx.List{}
    for _, entries in ipairs(joined) do
      table.insert(entries, {tick = offset, event = EndOfTrackEvent(0)})
      table.insert(tracks,
        Track.from_absolute(_restore_routing(_sorted(entries))))
    end
    return tracks
  end,

  --- Repeat the track; see `Track.concatenate`.
  -- @function Track:loop
  -- @param count number How many times to play the track, at least 1
  -- @return Track A new track
  loop = function(self, count)
    arguments.check_loop(count)
    local tracks = {}
    for i = 1, count do tracks[i] = self end
    return Track.concatenate(tracks)
  end,

  --- Split the track by channel.
  -- All of the new tracks have the length of this one. Text and system
  -- exclusive events with a MIDI Channel Prefix go to the track of that
  -- channel, and each track is only given the MIDI Port events it needs.
  --
  -- The tracks are played one after the other at each tick. A system message
  -- goes to another track where it has to, so that its port still gets it in
  -- order with other system messages, before what follows it other than note
  -- offs, and if both allow it, after the settings before it, such as program
  -- changes. This can change its channel prefix. A system exclusive message
  -- that is split over several events goes to the first track without its
  -- channel prefix, ahead of the settings before it at the same tick.
  -- @return List A track with the events that have no channel, such as
  --   tempo and text, followed by one for each channel in use
  split_channels = function(self)
    local groups = {}
    for channel = -1, 15 do groups[channel] = {} end
    local length = self:get_length()
    local entries = _record_routing(_entries(self))
    local channels = _split_by_channel(entries)
    for i, entry in ipairs(entries) do
      -- Prefix events are added again below where they are needed.
      if entry.event.class ~= midi_event.PrefixAssignmentEvent then
        table.insert(groups[channels[i]], entry)
      end
    end
    local tracks = llx.List{}
    for channel = -1, 15 do
      local group = groups[channel]
      if channel == -1 or #group > 0 then
        table.insert(group,
          {tick = length, event = midi_event.EndOfTrackEvent(0)})
        table.insert(tracks, Track.from_absolute(
          _without_idle_ports(_restore_routing(group))))
      end
    end
    return tracks
  end,

  --- Transpose the notes of the track.
  -- @function Track:transpose
  -- @param semitones number Semitones to move up, or down if negative
  -- @param options table Optional settings:
  --
  --   * `percussion`: true to transpose channel 9 too, which holds percussion
  --     in General MIDI.
  --   * `out_of_range`: what to do with notes that would leave the range
  --     0-127: `'error'` (default) raises an error, `'octave'` moves them
  --     back by as many octaves as needed, `'clamp'` gives them the lowest or
  --     highest number, and `'drop'` leaves them out. Moved notes can overlap
  --     others of the same pitch; see `Track.from_notes`. Without the notes
  --     that are left out, a MIDI Channel Prefix may last until later text.
  --   * `key_signatures`: true to transpose key signature events as well. Of
  --     two equivalent keys, the one with fewer sharps or flats is used. Keys
  --     with 6 stay sharp or flat, and whole octaves change nothing.
  -- @param level number Where to raise the error for a note that would leave
  --   the range: 1 (default) for where this method was called, 2 for where
  --   that function was called, and so on
  -- @return Track A new track
  -- @raise error if a note would leave the range 0-127, by default
  transpose = function(self, semitones, options, level)
    arguments.check_transpose(semitones, options)
    options = options or {}
    local out_of_range = options.out_of_range or 'error'
    local track = self:clone()
    local entries, is_any_dropped = _record_routing(_entries(track)), false
    for _, entry in ipairs(entries) do
      local event = entry.event
      if event.note_number and (event.channel ~= 9 or options.percussion) then
        local note_number = event.note_number + semitones
        if note_number < 0 or note_number > 127 then
          note_number = OUT_OF_RANGE[out_of_range](note_number, level or 1)
        end
        if note_number then
          event.note_number = note_number
        else
          entry.is_dropped, is_any_dropped = true, true
        end
      elseif options.key_signatures
          and event.class == midi_event.KeySignatureEvent then
        event.sharps_flats = _transpose_key(event.sharps_flats, semitones)
      end
    end
    if not is_any_dropped then return track end

    local kept = {}
    for _, entry in ipairs(entries) do
      -- Prefix events are added again below where they are needed.
      if not entry.is_dropped
          and entry.event.class ~= midi_event.PrefixAssignmentEvent then
        table.insert(kept, entry)
      end
    end
    table.insert(kept,
      {tick = self:get_length(), event = EndOfTrackEvent(0)})
    return Track.from_absolute(_restore_routing(kept))
  end,

  --- Move the notes of the track towards a grid.
  -- Notes keep their length, but are cut short where they would run into
  -- the next note of the same pitch, and left out where that note starts at
  -- the same tick. A note that overlaps the next one of the same pitch ends
  -- no later than that one does, as a note off cannot tell which of them it
  -- ends. If that one now starts when it ends, it ends first, unless a MIDI
  -- Channel Prefix event is between them.
  --
  -- Other events stay in place, but a note off that ends no note of the track
  -- stays between the same notes of its pitch. MIDI Port and Channel Prefix
  -- events are added where moved notes need them. Without the notes that are
  -- moved away, the prefix of a text can last until later text; see `filter`.
  -- @function Track:quantize
  -- @param grid number Grid spacing in ticks
  -- @param options table Optional settings: `strength`, how far to move
  --   notes, from 0 to 1 (default 1), and `ends`, true to move the end of
  --   each note to the grid too, giving it at least one grid step
  -- @return Track A new track
  quantize = function(self, grid, options)
    arguments.check_quantize(grid, options)
    local strength = options and options.strength or 1

    local function snap(tick)
      local target = math.floor(tick / grid + 0.5) * grid
      return math.floor(tick + (target - tick) * strength + 0.5)
    end

    local entries = _record_routing(_entries(self))
    local note_pairs, strays = _pair_notes(entries)
    for _, pair in ipairs(note_pairs) do
      local on, off = pair.on, pair.off
      on.tick = snap(pair.start)
      if off then
        if options and options.ends then
          off.tick = snap(pair.finish)
          if off.tick <= on.tick and pair.finish > pair.start then
            off.tick = on.tick + grid
          end
        else
          off.tick = on.tick + pair.finish - pair.start
        end
      end
    end

    -- Backwards, as shortening a note can require shortening those before
    local earliest_end = {}
    for i = #note_pairs, 1, -1 do
      local pair = note_pairs[i]
      local on, off, key = pair.on, pair.off, pair.key
      if off then
        local after = pair.notes[pair.next]
        if after then off.tick = math.min(off.tick, after.on.tick) end
        off.tick = math.min(off.tick, earliest_end[key] or off.tick)
        earliest_end[key] = off.tick
        if off.tick == on.tick and pair.finish > pair.start then
          on.is_dropped, off.is_dropped = true, true
        end
      end
    end

    -- The other note offs may end a note of another track, but must not end
    -- one that was moved, so they stay between the notes that are left.
    local last_end = {}
    for _, pair in ipairs(note_pairs) do
      if pair.on.is_dropped then
        pair.off.tick = last_end[pair.key] or 0
      elseif pair.off then
        last_end[pair.key] = pair.off.tick
      end
    end
    for _, stray in ipairs(strays) do
      local off, notes = stray.off, stray.notes
      local before, after = notes[stray.next - 1], notes[stray.next]
      if before then off.tick = math.max(off.tick, before.off.tick) end
      if after then off.tick = math.min(off.tick, after.on.tick) end
    end

    local kept = {}
    for _, entry in ipairs(entries) do
      if not entry.is_dropped then table.insert(kept, entry) end
    end
    return Track.from_absolute(_restore_routing(_without_wrong_prefixes(
      _ends_first(_sorted(kept), note_pairs)), true))
  end,

  --- Multiply the ticks of every event by a factor.
  -- Absolute ticks are rounded, so errors do not add up, but a note shorter
  -- than a new tick can get a length of 0. Events keep their order, except
  -- that a note that overlapped a later one of its pitch ends first if that
  -- one now starts when it ends, and so do those that end before it, unless a
  -- MIDI Channel Prefix event is between them.
  -- @function Track:scale_ticks
  -- @param factor number Positive factor
  -- @return Track A new track
  scale_ticks = function(self, factor)
    arguments.check_scale(factor)
    local entries = _entries(self)
    local note_pairs = _pair_notes(entries)
    for _, entry in ipairs(entries) do
      entry.tick = math.floor(entry.tick * factor + 0.5)
    end
    return Track.from_absolute(_ends_first(entries, note_pairs))
  end,

  --- Move the events to later ticks, leaving the start of the track empty.
  -- What describes the track at tick 0 stays there, such as its name, tempo
  -- and signatures. These are all meta events except lyrics, markers and cue
  -- points, MIDI Channel Prefix events with the events they apply to, and
  -- MIDI Port events that come after something that is sent. To move events
  -- to earlier ticks, cut off the start with `slice`.
  -- @function Track:shift
  -- @param ticks number Number of ticks to add, a whole number from 0
  -- @return Track A new track
  shift = function(self, ticks)
    arguments.check_ticks(ticks, 'Ticks')
    local entries = _record_routing(_entries(self))
    local is_any_sent = false
    for _, entry in ipairs(entries) do
      local class = entry.event.class
      local is_sent = not midi_event.MetaEvent:__isinstance(entry.event)
      is_any_sent = is_any_sent or is_sent
      if entry.tick > 0 or is_sent or IS_PLACED[class] or entry.prefix
          or class == midi_event.PrefixAssignmentEvent
          -- A port does not apply to what comes before it.
          or class == midi_event.PortChannelPrefixEvent and is_any_sent then
        entry.tick = entry.tick + ticks
      end
    end
    table.insert(entries,
      {tick = self:get_length() + ticks, event = EndOfTrackEvent(0)})
    return Track.from_absolute(entries)
  end,

  --- Cut out the part of a track between two ticks.
  -- The part starts at tick 0 of the new track.
  -- @function Track:slice
  -- @param start number First tick to include
  -- @param finish number|nil Tick to stop before (default: the end)
  -- @param options table Optional settings:
  --
  --   * `notes`: `'cut'` (default) shortens notes that cross an edge to the
  --     part inside, so a note sounding at the start is struck there;
  --     `'drop'` leaves them out.
  --   * `state`: unless false, the settings in effect at the start are
  --     repeated there: tempo, time and key signature, track and instrument
  --     name, and for each channel the program with its bank, controllers,
  --     parameters (RPN and NRPN), pitch bend and channel pressure. System
  --     messages are not repeated, but one that resets most devices (see
  --     `sysex.is_reset`), also right at the start, undoes what was set
  --     before it for the channels of its MIDI port. Of several track names
  --     at one tick the first is repeated, see `get_name`. Names are repeated
  --     for each MIDI Channel Prefix. The last prefix also applies to later
  --     text if no channel event lies between them.
  -- @return Track A new track
  slice = function(self, start, finish, options)
    arguments.check_slice(start, finish, options)
    return Track._slice_together({self}, start, finish, options)[1]
  end,

  --- Slice tracks that play together.
  -- A setting made in several of them is repeated only once. Those of a
  -- channel go to the first track that uses it.
  -- @return List The new tracks
  -- @local
  _slice_together = function(tracks, start, finish, options)
    options = options or {}
    local notes = options.notes or 'cut'
    finish = finish or math.huge

    local track_entries, everything = {}, {}
    for i, track in ipairs(tracks) do
      track_entries[i] = _record_routing(_entries(track))
      for _, entry in ipairs(track_entries[i]) do
        entry.track = i
        table.insert(everything, entry)
      end
    end

    local parts = {}
    for i = 1, #tracks do parts[i] = {} end
    if options.state ~= false then
      local in_effect =
        playback_state.events_in_effect(_sorted(everything), start)
      for _, entry in ipairs(in_effect) do
        entry.tick = 0
        table.insert(parts[entry.track], entry)
      end
    end

    local sliced = llx.List{}
    for i, entries in ipairs(track_entries) do
      local length = #entries > 0 and entries[#entries].tick or 0
      local extra = {}
      for _, pair in ipairs(_pair_notes(entries)) do
        local on, off = pair.on, pair.off
        local note_start, note_end = on.tick, off and off.tick or length
        local is_kept = start < finish and note_start < finish
          and (note_end > start or note_start >= start)
        if notes == 'drop'
            and (note_start < start or note_end > finish) then
          is_kept = false
        end
        on.is_kept = is_kept
        on.tick = math.max(note_start, start)
        if off then
          off.is_kept = is_kept
          off.tick = math.min(note_end, finish)
        elseif is_kept and note_end > finish then
          table.insert(extra, {
            tick = finish,
            port = on.port,
            is_kept = true,
            event = midi_event.NoteEndEvent(
              0, on.event.channel, on.event.note_number, 0),
          })
        end
      end
      for _, entry in ipairs(extra) do table.insert(entries, entry) end

      local part = parts[i]
      for _, entry in ipairs(entries) do
        local is_kept = entry.is_kept
        if is_kept == nil then
          is_kept = entry.tick >= start and entry.tick < finish
        end
        if is_kept then
          entry.tick = entry.tick - start
          table.insert(part, entry)
        end
      end
      table.insert(part, {
        tick = math.max(math.min(length, finish) - start, 0),
        event = EndOfTrackEvent(0),
      })
      table.insert(sliced,
        Track.from_absolute(_restore_routing(_without_wrong_prefixes(
          _sorted(part)), true)))
    end
    return sliced
  end,

  --- Serialize track event data to a string buffer.
  -- Appends the End of Track event every track must finish with if the
  -- last event is not one already. One followed by other events, as when
  -- events are added to a track that was read, is left out, but its delta
  -- time still counts.
  -- @return string The serialized track data
  -- @local
  _serialize_events = function(self)
    local parts = {}
    local buffer = {
      write = function(_, s) parts[#parts + 1] = s end
    }
    local context = _new_context()
    local last = self.events[#self.events]
    local skipped = 0
    for i, event in ipairs(self.events) do
      if _is_end(event) and i < #self.events then
        skipped = skipped + event.time_delta
      else
        if skipped > 0 then
          event = event:clone()
          event.time_delta = event.time_delta + skipped
          skipped = 0
        end
        event:write(buffer, context)
      end
    end
    if not last or last.class ~= midi_event.EndOfTrackEvent then
      midi_event.EndOfTrackEvent(0):write(buffer, context)
    end
    return table.concat(parts)
  end,

  --- Read a Track from the given file handle.
  -- Expects the 'MTrk' chunk header at the current file position.
  -- @param file file A binary input file handle
  -- @param options table Optional; see `MidiFile.read`. A lenient read relies
  --   on the length of the track and gives no warnings.
  -- @return Track A Track object populated with parsed events
  -- @raise error if 'MTrk' header is missing or track is malformed
  read = function(file, options)
    assert(file:read(4) == 'MTrk', "Expected 'MTrk' chunk")
    return Track._read_body(file, options)
  end,

  --- Read the events of a track up to its End of Track event.
  -- Bytes after that event, such as padding, are not part of the track.
  -- @param reader table Reader of `midi_io.string_reader`
  -- @param options table Optional; see `MidiFile.read`
  -- @param recovery table Optional, for a lenient read: `warn`, a function
  --   called with a message for each repaired value, and `is_end`, one
  --   called with the offset before each event, which returns whether the
  --   track ends there. It can change the limit of the reader.
  -- @return Track A Track object populated with parsed events
  -- @return number Offset of the first byte after the events read
  -- @return string|nil Why a lenient read ended early, nil if it did not
  -- @local
  _read_events = function(reader, options, recovery)
    local track = Track()
    local context = _new_context()
    context.lenient = options and options.lenient
    context.warn = recovery and recovery.warn
    local is_end = recovery and recovery.is_end
    local offset = reader:seek()
    local function read_events()
      -- An event running past the end of the data raises an EOF error.
      while reader:available() > 0 do
        if is_end and is_end(offset) then return end
        local event = midi_event.Event.read(reader, context)
        table.insert(track.events, event)
        offset = reader:seek()
        if _is_end(event) then return end
      end
    end
    if not context.lenient then
      read_events()
      return track, offset
    end
    -- Keeps the events before one that is unreadable
    local ok, message = pcall(read_events)
    if ok then return track, offset end
    -- Without the place in the source that raised it
    return track, offset, (tostring(message):gsub('^.-:%d+: ', ''))
  end,

  --- Read a track chunk whose 'MTrk' identifier is already consumed.
  -- @param file file A binary input file handle
  -- @param options table Optional; see `MidiFile.read`
  -- @return Track A Track object populated with parsed events
  -- @local
  _read_body = function(file, options)
    local track_byte_length = midi_io.readUInt32be(file)
    local read = options and options.lenient
      and midi_io.readAvailable or midi_io.readBytes
    local data = read(file, track_byte_length)
    local track =
      Track._read_events(midi_io.string_reader(data), options)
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
    midi_io.writeBytes(file, 'MTrk')
    midi_io.writeUInt32be(file, #track_data)
    midi_io.writeBytes(file, track_data)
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
