-- test_channel_prefix.lua
-- Unit tests for keeping MIDI Channel Prefix events with their text

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local MidiFile, Track = midi.MidiFile, midi.Track
local on, off = event.NoteBeginEvent, event.NoteEndEvent
local prefix, END = event.PrefixAssignmentEvent, event.EndOfTrackEvent
local text, name = event.TextEvent, event.TrackInstrumentNameEvent

_ENV = unit.create_test_env(_ENV)

local function expect_track(track, expected)
  expect(tostring(track)).to.be_equal_to(tostring(expected))
end

describe('Slicing', function()
  it('should repeat the instrument name of every channel', function()
    local track = Track{
      name(0, 'All'), prefix(0, 0), name(0, 'Old'), name(0, 'Piano'),
      prefix(0, 1), name(0, 'Bass'), on(10, 0, 60, 1), on(0, 1, 40, 1),
      off(10, 0, 60, 0), off(0, 1, 40, 0), END(0),
    }
    expect_track(track:slice(10), Track{
      name(0, 'All'), prefix(0, 0), name(0, 'Piano'), prefix(0, 1),
      name(0, 'Bass'), on(0, 0, 60, 1), on(0, 1, 40, 1),
      off(10, 0, 60, 0), off(0, 1, 40, 0), END(0),
    })
  end)

  it('should not give a prefix to a name without one', function()
    local track = Track{
      prefix(0, 1), name(0, 'Bass'), on(1, 1, 40, 1), off(1, 1, 40, 0),
      name(0, 'All'), text(10, 'end'), END(0),
    }
    expect_track(track:slice(5), Track{
      name(0, 'All'), prefix(0, 1), name(0, 'Bass'), text(7, 'end'), END(0),
    })
  end)
end)

describe('Slicing channels with settings', function()
  it('should end the prefix of a name', function()
    local program = event.ProgramChangeEvent
    expect_track(Track{
      program(0, 1, 5), prefix(0, 1), name(0, 'Bass'), on(1, 1, 40, 1),
      off(1, 1, 40, 0), text(10, 'end'), END(0),
    }:slice(5), Track{
      prefix(0, 1), name(0, 'Bass'), program(0, 1, 5), text(7, 'end'), END(0),
    })
  end)
end)

describe('Splitting', function()
  local sysex, port = event.SystemExclusiveEvent, event.PortChannelPrefixEvent
  local function volume(delta, channel, value)
    return event.ControllerChangeEvent(delta, channel, 7, value)
  end

  local function check(track, ...)
    local split = track:split_channels()
    local expected = {...}
    expect(#split).to.be_equal_to(#expected)
    for i, part in ipairs(split) do expect_track(part, expected[i]) end
  end

  it('should keep system messages in order', function()
    check(Track{
      prefix(0, 3), sysex(0, {1}), on(0, 0, 60, 1), sysex(0, {2, 2}),
      on(9, 3, 60, 1), END(0),
    }, Track{END(9)}, Track{
      prefix(0, 3), sysex(0, {1}), on(0, 0, 60, 1), sysex(0, {2, 2}), END(9),
    }, Track{on(9, 3, 60, 1), END(0)})
    -- There is no order to keep between ticks or ports.
    check(Track{
      prefix(0, 3), sysex(0, {1}), port(0, 1), on(0, 0, 60, 1),
      sysex(0, {2, 2}), sysex(9, {3}), on(0, 3, 60, 1), END(0),
    }, Track{
      port(0, 1), sysex(0, {2, 2}), sysex(9, {3}), END(0),
    }, Track{port(0, 1), on(0, 0, 60, 1), END(9)}, Track{
      prefix(0, 3), sysex(0, {1}), port(9, 1), on(0, 3, 60, 1), END(0),
    })
  end)

  it('should keep system messages after settings of their tick', function()
    check(Track{
      volume(0, 0, 1), volume(0, 9, 2), sysex(0, {1}), volume(0, 9, 3),
      on(0, 12, 60, 1), sysex(9, {2}), END(0),
    }, Track{sysex(9, {2}), END(0)}, Track{volume(0, 0, 1), END(9)}, Track{
      volume(0, 9, 2), sysex(0, {1}), volume(0, 9, 3), END(9),
    }, Track{on(0, 12, 60, 1), END(9)})
    -- What follows takes precedence.
    check(Track{
      volume(0, 2, 1), sysex(0, {1}), on(0, 1, 60, 1), on(0, 0, 60, 0),
      off(0, 0, 61, 0), END(0),
    }, Track{sysex(0, {1}), END(0)}, Track{
      on(0, 0, 60, 0), off(0, 0, 61, 0), END(0),
    }, Track{on(0, 1, 60, 1), END(0)}, Track{volume(0, 2, 1), END(0)})
  end)

  it('should only move system messages where that keeps an order', function()
    -- The channel of the track of each system message, in the order of tracks
    local function channels_of(track)
      local channels = {}
      for i, part in ipairs(track:split_channels()) do
        local channel = i == 1 and 'none' or nil
        for _, e in ipairs(part.events) do channel = channel or e.channel end
        for _, e in ipairs(part.events) do
          if not e.channel and not event.MetaEvent:__isinstance(e) then
            table.insert(channels, channel)
          end
        end
      end
      return table.concat(channels, ' ')
    end

    local message, clock = sysex(0, {1}), event.TimingClockEvent(0)
    local function set(channel, delta) return volume(delta or 0, channel, 1) end
    local function first(delta) return sysex(delta or 0, {1}, false) end
    local function rest(delta) return event.EscapeEvent(delta or 0, {0xF7}) end
    for _, case in ipairs{
      {'none', message},
      {'none', message, set(0)},
      {'none', set(9), sysex(9, {1})},
      {'none', set(1), message, set(0)},
      {'none', set(3), message, set(5), set(0)},
      {'none', set(3), message, set(0), set(5)},
      {'9', set(9), message},
      {'9', set(9), set(0), message},
      {'9', set(0), set(9), message},
      {'9', set(9), message, set(9)},
      {'9', set(9), message, set(12)},
      {'9', set(9), message, set(0, 9)},
      {'3', set(3), set(9), message, set(5)},
      {'9 9', set(9), message, message},
      {'none 9', set(9), message, set(5), message},
      {'9', event.ProgramChangeEvent(0, 9, 1), message},
      {'9', event.PitchWheelChangeEvent(0, 9, 1), message},
      {'9', event.ChannelPressureChangeEvent(0, 9, 1), message},
      {'9', event.PolyphonicKeyPressureEvent(0, 9, 60, 1), message},
      -- Note offs may come first, and notes before a message later.
      {'9', set(9), message, off(0, 0, 60, 0)},
      {'9', set(9), message, on(0, 0, 60, 0)},
      {'none', on(0, 9, 60, 1), message},
      -- Messages in several packets are always in the first track.
      {'none none none', prefix(0, 3), first(), rest(), clock},
      {'none none none', set(3), clock, first(), rest(9)},
      {'none none none', first(), set(3, 9), clock, rest()},
      {'none none 3', set(3), first(), rest(), clock},
      -- These have only one.
      {'none none 3', set(3), first(), first(9), rest()},
      {'none 3', first(), port(0, 1), set(3), rest()},
    } do
      local expected = table.remove(case, 1)
      expect(channels_of(Track(case))).to.be_equal_to(expected)
    end
  end)

  it('should leave text with its channel', function()
    check(Track{
      volume(0, 9, 1), prefix(0, 9), text(0, 'a'), volume(0, 0, 1), END(0),
    }, Track{END(0)}, Track{volume(0, 0, 1), END(0)}, Track{
      volume(0, 9, 1), prefix(0, 9), text(0, 'a'), END(0),
    })
  end)

  it('should treat all system messages alike', function()
    for _, message in ipairs{
      sysex(0, {1}), event.EscapeEvent(0, {0xFA}),
      event.MIDITimeCodeQuarterFrameEvent(0, 1, 2),
      event.SongPositionPointerEvent(0, 5), event.SongSelectEvent(0, 5),
      event.TuneRequestEvent(0), event.TimingClockEvent(0),
      event.StartEvent(0), event.ContinueEvent(0), event.StopEvent(0),
      event.ActiveSensingEvent(0), event.SystemResetEvent(0),
    } do
      check(Track{
        volume(0, 0, 1), port(0, 1), message, volume(0, 3, 1), sysex(0, {2}),
        message, volume(0, 3, 2), END(0),
      }, Track{port(0, 1), message, END(0)}, Track{
        volume(0, 0, 1), END(0),
      }, Track{
        port(0, 1), volume(0, 3, 1), sysex(0, {2}), message, volume(0, 3, 2),
        END(0),
      })
      expect_track(Track.merge{
        Track{port(0, 1), volume(0, 0, 1)}, Track{message},
      }, Track{port(0, 1), volume(0, 0, 1), port(0, 0), message, END(0)})
    end
  end)

  it('should keep the packets of a system message together', function()
    local function escape(delta, ...)
      return event.EscapeEvent(delta, {...})
    end
    local start = sysex(0, {1}, false)
    check(Track{
      volume(0, 5, 1), start, escape(9, 2), volume(0, 5, 2),
      escape(0, 3, 0xF7), escape(0, 0xFA), END(0),
    }, Track{start, escape(9, 2), escape(0, 3, 0xF7), END(0)}, Track{
      volume(0, 5, 1), volume(9, 5, 2), escape(0, 0xFA), END(0),
    })
    -- Another message and what follows it can stay in order.
    check(Track{
      prefix(0, 1), start, escape(0, 2, 0xF7), sysex(0, {3}), volume(0, 0, 1),
      END(0),
    }, Track{start, escape(0, 2, 0xF7), END(0)}, Track{
      prefix(0, 1), sysex(0, {3}), volume(0, 0, 1), END(0),
    })
    check(Track{
      prefix(0, 1), start, escape(9, 2, 0xF7), off(0, 1, 60, 0), start,
      escape(0, 0xF7), END(0),
    }, Track{start, escape(9, 2, 0xF7), start, escape(0, 0xF7), END(0)},
      Track{off(9, 1, 60, 0), END(0)})
    -- There is no channel event that would end the prefix in the first track.
    check(Track{
      start, prefix(9, 3), escape(0, 2, 0xF7), prefix(0, 4), sysex(0, {2}),
      off(0, 4, 60, 0), start, escape(0, 0xF7), text(9, 'a'), END(0),
    }, Track{
      start, escape(9, 2, 0xF7), sysex(0, {2}), start, escape(0, 0xF7),
      text(9, 'a'), END(0),
    }, Track{off(9, 4, 60, 0), END(9)})
    -- This one has no other packets.
    check(Track{
      volume(0, 5, 1), start, sysex(0, {2}), escape(0, 3, 0xF7), END(0),
    }, Track{END(0)}, Track{
      volume(0, 5, 1), start, sysex(0, {2}), escape(0, 3, 0xF7), END(0),
    })
  end)

  it('should give the same tracks again after merging them', function()
    local file = midi.MidiFile{format = 0, tracks = {Track{
      volume(0, 1, 1), sysex(0, {1}), volume(0, 0, 1), sysex(0, {2}),
      volume(9, 3, 1), volume(0, 9, 1), sysex(0, {3}), volume(0, 5, 1),
    }}}:to_format_1()
    expect(file:to_format_0():to_format_1() == file).to.be_true()
  end)

  it('should not move system messages because of notes', function()
    check(Track{
      on(0, 3, 60, 1), sysex(0, {1}), off(9, 3, 60, 0), sysex(0, {2}), END(0),
    }, Track{sysex(0, {1}), sysex(9, {2}), END(0)}, Track{
      on(0, 3, 60, 1), off(9, 3, 60, 0), END(0),
    })
  end)
end)

describe('Merging', function()
  local named = Track{prefix(0, 3), name(0, 'A'), on(9, 3, 60, 1), END(0)}

  it('should not give a prefix to text without one', function()
    local merged = Track.merge{named, Track{text(0, 'B'), text(9, 'C')}}
    expect_track(merged, Track{
      text(0, 'B'), prefix(0, 3), name(0, 'A'), on(9, 3, 60, 1),
      text(0, 'C'), END(0),
    })
    local split = merged:split_channels()
    expect_track(split[1], Track{text(0, 'B'), text(9, 'C'), END(0)})
    expect_track(split[2], named)
  end)

  it('should not reorder what is sent to a device', function()
    local sysex = event.SystemExclusiveEvent
    expect_track(Track.merge{
      Track{prefix(0, 0), sysex(0, {1})},
      Track{text(0, 'a'), sysex(0, {2, 3}), on(0, 0, 60, 1)},
    }, Track{
      text(0, 'a'), prefix(0, 0), sysex(0, {1}), sysex(0, {2, 3}),
      on(0, 0, 60, 1), END(0)})
    local track = Track{
      prefix(0, 0), sysex(0, {1}), event.SongSelectEvent(0, 5),
      event.PortChannelPrefixEvent(0, 1), sysex(0, {1, 2}),
      event.StartEvent(0), END(0)}
    expect_track(Track.merge{track}, track)
    expect_track(track:slice(0), track)
  end)

  it('should keep the prefix of unknown meta events', function()
    local track = Track{
      prefix(0, 3), event.MetaEvent(0, {1}, 0x0A), on(1, 3, 60, 1), END(0)}
    expect_track(Track.merge{track}, track)
    expect_track(track:split_channels()[2], track)
  end)

  it('should keep text in place around channel events', function()
    local track = Track{
      prefix(0, 3), text(0, 'a'), on(0, 3, 60, 1), text(0, 'b'),
      prefix(0, 4), text(0, 'c'), on(0, 4, 60, 1), text(0, 'd'), END(0)}
    expect_track(Track.merge{track}, track)
  end)

  it('should keep the length of a track that ends in a prefix', function()
    expect(Track.merge{Track{prefix(7, 3)}}:get_length()).to.be_equal_to(7)
  end)
end)

describe('Text without a prefix', function()
  local sysex, port = event.SystemExclusiveEvent, event.PortChannelPrefixEvent
  local clock = event.TimingClockEvent

  it('should go before what has one, whatever is between them', function()
    local first = Track{prefix(0, 3), sysex(0, {1})}
    for _, between in ipairs{
      {}, {clock(0)}, {sysex(0, {2, 2})}, {sysex(0, {2, 2}), clock(0)},
    } do
      local second = Track(between)
      local expected = Track{name(0, 'Lead'), prefix(0, 3), sysex(0, {1})}
      for _, e in ipairs(between) do expected.events:insert(e) end
      expected.events:insert(END(0))
      second.events:insert(name(0, 'Lead'))
      expect_track(Track.merge{first, second}, expected)
      -- A port that nothing is sent to does not count.
      second.events:insert(1, port(0, 0))
      expect_track(Track.merge{first, second}, expected)
    end
  end)

  it('should keep what is sent in order', function()
    -- The second message has no prefix, but must not go before the first.
    expect_track(Track.merge{
      Track{prefix(0, 3), text(0, 'a'), sysex(0, {1}), text(0, 'b')},
      Track{port(0, 1), sysex(0, {2, 2}), text(0, 'c')},
      Track{prefix(0, 4), text(0, 'd'), sysex(0, {3, 3, 3})},
    }, Track{
      text(0, 'c'), prefix(0, 3), text(0, 'a'), sysex(0, {1}), text(0, 'b'),
      port(0, 1), sysex(0, {2, 2}), prefix(0, 4), text(0, 'd'), port(0, 0),
      sysex(0, {3, 3, 3}), END(0)})
    -- A Port event stays behind such a message too.
    local track = Track{prefix(0, 3), sysex(0, {1}), on(0, 0, 60, 1),
      port(0, 1), text(0, 'a'), on(0, 1, 60, 1), END(0)}
    expect_track(track:filter(function(e) return e.channel ~= 0 end), Track{
      text(0, 'a'), prefix(0, 3), sysex(0, {1}), port(0, 1), on(0, 1, 60, 1),
      END(0)})
  end)

  it('should not get one that a message can do without', function()
    expect_track(Track.merge{
      Track{prefix(0, 3), text(0, 'a')}, Track{sysex(0, {1}), text(0, 'b')},
    }, Track{sysex(0, {1}), text(0, 'b'), prefix(0, 3), text(0, 'a'), END(0)})
    expect_track(Track.merge{
      Track{prefix(0, 3), text(0, 'a')}, Track{sysex(0, {1})},
    }, Track{sysex(0, {1}), prefix(0, 3), text(0, 'a'), END(0)})
  end)

  it('should not go to the track of a channel through format 0', function()
    local song = MidiFile{format = 1, ticks = 96, tracks = {
      Track{prefix(0, 3), sysex(0, {1}), END(0)},
      Track{port(0, 0), name(0, 'Lead'), on(0, 0, 60, 1), off(9, 0, 60, 0),
        END(0)}}}
    local tracks = song:to_format_0():to_format_1().tracks
    expect(#tracks).to.be_equal_to(2)
    expect_track(tracks[1], Track{name(0, 'Lead'), END(9)})
    expect_track(tracks[2], Track{prefix(0, 3), sysex(0, {1}),
      on(0, 0, 60, 1), off(9, 0, 60, 0), END(0)})
  end)
end)

describe('Port events', function()
  local port, tempo = event.PortChannelPrefixEvent, event.SetTempoEvent
  local sysex = event.SystemExclusiveEvent

  it('should be left out when merging if they make no difference', function()
    -- Port 0 is the default, and only what is sent needs one.
    expect_track(Track.merge{
      Track{port(0, 0), on(0, 0, 60, 1), off(9, 0, 60, 0), END(0)},
      Track{port(0, 1), text(0, 'a'), on(0, 1, 61, 1), off(9, 1, 61, 0),
        END(0)},
      Track{port(0, 1), on(5, 2, 62, 1), port(0, 1), off(4, 2, 62, 0),
        port(2, 2), END(0)},
    }, Track{
      on(0, 0, 60, 1), port(0, 1), text(0, 'a'), on(0, 1, 61, 1),
      on(5, 2, 62, 1), port(4, 0), off(0, 0, 60, 0), port(0, 1),
      off(0, 1, 61, 0), off(0, 2, 62, 0), END(2),
    })
    expect_track(Track.merge{Track{port(3, 1), END(0)}}, Track{END(3)})
    expect_track(Track.merge{Track{port(0, {}), sysex(1, {1}), END(0)}},
      Track{sysex(1, {1}), END(0)})
    -- The last one before something that is sent counts.
    expect_track(Track.merge{Track{
      port(0, 1), port(0, 2), sysex(0, {1}), port(0, 1), port(0, 2),
      sysex(0, {2, 2}), port(0, 1), port(1, 0), sysex(0, {3}), END(0)}},
      Track{port(0, 2), sysex(0, {1}), sysex(0, {2, 2}), port(1, 0),
        sysex(0, {3}), END(0)})
  end)

  it('should also count if they are plain meta events', function()
    local track = Track{event.MetaEvent(0, {1}, 0x21), on(0, 0, 60, 1),
      port(0, 0), on(0, 0, 61, 1), END(0)}
    expect_track(Track.merge{track}, Track{
      port(0, 1), on(0, 0, 60, 1), port(0, 0), on(0, 0, 61, 1), END(0)})
    track = Track{event.MetaEvent(0, {3}, 0x20), text(0, 'a'), END(0)}
    expect_track(track:insert(0, text(0, 'b')), Track{
      text(0, 'b'), prefix(0, 3), text(0, 'a'), END(0)})
  end)

  it('should not pile up when splitting and merging', function()
    local track = Track{
      tempo(0), on(0, 0, 60, 1), port(0, 1), on(0, 1, 61, 1), port(9, 0),
      off(0, 0, 60, 0), port(0, 1), off(0, 1, 61, 0), END(0)}
    local parts = track:split_channels()
    expect(#parts).to.be_equal_to(3)
    expect_track(parts[1], Track{tempo(0), END(9)})
    expect_track(parts[2], Track{on(0, 0, 60, 1), off(9, 0, 60, 0), END(0)})
    expect_track(parts[3], Track{
      port(0, 1), on(0, 1, 61, 1), off(9, 1, 61, 0), END(0)})
    for _ = 1, 3 do
      expect_track(Track.merge(parts), track)
      parts = Track.merge(parts):split_channels()
    end
  end)
end)

describe('Editing', function()
  local program, tempo = event.ProgramChangeEvent, event.SetTempoEvent
  local function no_notes(e) return not e.note_number end

  it('should not give a prefix to text without one', function()
    -- The note that ended the prefix is gone, or moves behind the text.
    local track = Track{prefix(0, 3), on(0, 0, 60, 1), text(1, 'a'),
      off(8, 0, 60, 0), END(0)}
    expect_track(track:filter(no_notes), Track{text(1, 'a'), END(8)})
    expect_track(track:slice(0, 5, {notes = 'drop'}),
      Track{text(1, 'a'), END(4)})
    expect_track(Track{prefix(5, 3), on(0, 0, 60, 1), text(1, 'a'),
      off(8, 0, 60, 0), END(0)}:quantize(10), Track{
        text(6, 'a'), on(4, 0, 60, 1), off(9, 0, 60, 0), END(0)})
  end)

  it('should not let an unused prefix reach later text', function()
    local track = Track{prefix(0, 3), on(9, 3, 60, 1), off(5, 3, 60, 0), END(0)}
    expect_track(track:insert(5, text(0, 'a')), Track{
      text(5, 'a'), on(4, 3, 60, 1), off(5, 3, 60, 0), END(0)})
    -- Both of these events would come to apply to the text.
    track = Track{prefix(0, 4), prefix(0, 3), on(0, 0, 60, 1), text(1, 'a'),
      off(8, 0, 60, 0), END(0)}
    expect_track(track:filter(no_notes), Track{text(1, 'a'), END(8)})
  end)

  it('should keep a prefix that is added for later text', function()
    local track = Track{text(5, 'a'), END(0)}
    expect_track(track:insert(0, prefix(0, 3)), Track{
      prefix(0, 3), text(5, 'a'), END(0)})
    expect_track(track:insert(0, {text(0, 'b'), prefix(0, 4), prefix(1, 3)}),
      Track{text(0, 'b'), prefix(0, 4), prefix(1, 3), text(4, 'a'), END(0)})
    expect_track(track:insert(0, Track{prefix(0, 3), END(0)}), Track{
      prefix(0, 3), text(5, 'a'), END(0)})
    -- The text of the track gets the one of the added text, as nothing ends it.
    expect_track(track:insert(0, {prefix(0, 3), text(0, 'b')}), Track{
      prefix(0, 3), text(0, 'b'), text(5, 'a'), END(0)})
    -- These are only for what is added with them.
    expect_track(track:insert(0, {prefix(0, 3), text(9, 'b')}), Track{
      text(5, 'a'), prefix(4, 3), text(0, 'b'), END(0)})
    expect_track(track:insert(0, {prefix(0, 3), on(9, 3, 60, 1)}), Track{
      text(5, 'a'), on(4, 3, 60, 1), END(0)})
    local message = event.SystemExclusiveEvent(9, {1})
    expect_track(track:insert(0, {prefix(0, 3), message}), Track{
      text(5, 'a'), prefix(4, 3), event.SystemExclusiveEvent(0, {1}), END(0)})
  end)

  it('should call a function with the events themselves', function()
    local plain = event.MetaEvent(7, {1}, 0x21)
    local track = Track{plain, on(0, 0, 60, 1), event.MetaEvent(0, {3}, 0x20),
      END(0)}
    local events = {}
    track:filter(function(e) table.insert(events, e) return true end)
    expect(#events).to.be_equal_to(3)
    for i, e in ipairs(events) do
      expect(rawequal(e, track.events[i])).to.be_true()
    end
    expect_track(track:filter(function(e) return e ~= plain end), Track{
      on(7, 0, 60, 1), prefix(0, 3), END(0)})
  end)

  it('should keep the prefix of other text', function()
    -- Nothing can end it for the text after that.
    local track = Track{prefix(0, 3), text(0, 'a'), tempo(0),
      on(0, 0, 60, 1), text(1, 'b'), off(1, 0, 60, 0), prefix(0, 4), END(0)}
    expect_track(track:filter(no_notes), Track{prefix(0, 3), text(0, 'a'),
      tempo(0), text(1, 'b'), prefix(1, 4), END(0)})
    -- Another channel event still ends it.
    track = Track{prefix(0, 3), text(0, 'a'), on(0, 0, 60, 1),
      program(1, 1, 5), text(0, 'b'), off(1, 0, 60, 0), END(0)}
    expect_track(track:filter(no_notes), Track{
      prefix(0, 3), text(0, 'a'), program(1, 1, 5), text(0, 'b'), END(1)})
  end)

  it('should not move events without a reason', function()
    local sequencer = event.SequencerSpecificEvent
    -- A prefix event without a channel applies to nothing.
    local empty = event.PrefixAssignmentEvent(0, {})
    local track = Track{empty, text(0, 'a'), tempo(0), empty, END(0)}
    expect_track(track:filter(function() return true end), track)
    expect_track(track:insert(0, {}), track)
    local sysex = event.SystemExclusiveEvent
    track = Track{empty, text(0, 'a'), empty, prefix(0, 3), text(0, 'b'),
      sysex(0, {1}), on(1, 0, 60, 1), sysex(0, {2}), text(0, 'c'),
      off(1, 0, 60, 0), END(0)}
    expect_track(track:filter(function() return true end), track)
    expect_track(track:insert(0, {}), track)
    track = Track{
      prefix(0, 3), name(0, 'Bass'), tempo(0), event.TimeSignatureEvent(0),
      prefix(0, 4), sequencer(0, {1}), event.PortChannelPrefixEvent(0, 1),
      event.KeySignatureEvent(0), on(0, 3, 40, 1), text(0, 'a'), tempo(0),
      off(5, 3, 40, 0), END(0)}
    expect_track(track:filter(function() return true end), track)
    expect_track(track:quantize(1), track)
    expect_track(track:slice(0), track)
    expect_track(track:map_notes(function(note) return note end), track)
    expect_track(track:insert(5, {}), track)
  end)

  it('should move text without a prefix no further than needed', function()
    local track = Track{prefix(0, 3), text(0, 'a'), tempo(0)}
      :insert(0, {text(0, 'b'), event.KeySignatureEvent(0)})
    expect_track(track, Track{tempo(0), text(0, 'b'), prefix(0, 3),
      text(0, 'a'), event.KeySignatureEvent(0), END(0)})
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
