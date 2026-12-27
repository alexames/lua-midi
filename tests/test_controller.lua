-- test_controller.lua
-- Unit tests for lua-midi.controller

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local controller = midi.controller

_ENV = unit.create_test_env(_ENV)

local function describe_events(events)
  local parts = {}
  for i, e in ipairs(events) do
    parts[i] = table.concat(
      {e.time_delta, e.channel, e.controller_number, e.value}, ' ')
  end
  return table.concat(parts, ', ')
end

describe('ControllerTests', function()
  it('should name controllers', function()
    for name, number in pairs{
      bank_select = 0, modulation = 1, volume = 7, pan = 10,
      bank_select_lsb = 32, data_entry_lsb = 38, sustain_pedal = 64,
      brightness = 74, reverb_depth = 91, rpn_msb = 101,
      all_notes_off = 123, poly_mode_on = 127,
    } do
      local e = midi.event.ControllerChangeEvent(0, 0, controller[name], 1)
      expect(e.controller_number).to.be_equal_to(number)
    end
  end)

  it('should set registered parameters', function()
    expect(describe_events(midi.rpn_events(
        5, 2, midi.registered_parameter.pitch_bend_range, 12 * 128 + 3)))
      .to.be_equal_to(
        '5 2 101 0, 0 2 100 0, 0 2 6 12, 0 2 38 3, 0 2 101 127, 0 2 100 127')
  end)

  it('should set non-registered parameters', function()
    expect(describe_events(midi.nrpn_events(0, 0, 130, 129)))
      .to.be_equal_to(
        '0 0 99 1, 0 0 98 2, 0 0 6 1, 0 0 38 1, 0 0 101 127, 0 0 100 127')
  end)

  it('should set 14-bit controllers', function()
    expect(describe_events(midi.controller_14bit_events(
        9, 1, controller.volume, 16383)))
      .to.be_equal_to('9 1 7 127, 0 1 39 127')
  end)

  it('should reject values out of range', function()
    expect(pcall(midi.rpn_events, 0, 0, 0, 16384)).to.be_false()
    expect(pcall(midi.nrpn_events, 0, 0, 16384, 0)).to.be_false()
    expect(pcall(midi.controller_14bit_events, 0, 0, 32, 0)).to.be_false()
  end)
end)

describe('ControllerDecodingTests', function()
  local Track = midi.Track
  local function cc(time_delta, channel, number, value)
    return midi.event.ControllerChangeEvent(
      time_delta, channel, number, value)
  end

  local function track_of(...)
    local track = Track()
    for _, events in ipairs{...} do
      for _, e in ipairs(events) do table.insert(track.events, e) end
    end
    return track
  end

  -- 'tick channel kind parameter=value' for each change
  local function parameters(track)
    local parts = {}
    for i, change in ipairs(midi.parameter_changes(track)) do
      parts[i] = string.format('%d %d %s %d=%d', change.tick, change.channel,
        change.is_registered and 'rpn' or 'nrpn', change.parameter,
        change.value)
    end
    return table.concat(parts, ', ')
  end

  local function controllers(track)
    local parts = {}
    for i, change in ipairs(midi.controller_14bit_changes(track)) do
      parts[i] = string.format('%d %d %d=%d', change.tick, change.channel,
        change.controller, change.value)
    end
    return table.concat(parts, ', ')
  end

  it('should read back what the builders make', function()
    local track = track_of(
      midi.rpn_events(5, 2, 0, 1539), midi.nrpn_events(10, 3, 16382, 16383),
      midi.controller_14bit_events(10, 1, controller.pan, 8193))
    expect(parameters(track))
      .to.be_equal_to('5 2 rpn 0=1539, 15 3 nrpn 16382=16383')
    expect(controllers(track)).to.be_equal_to('25 1 10=8193')
  end)

  it('should follow the selected parameter', function()
    expect(parameters(track_of{
      cc(0, 0, 6, 1),  -- nothing selected
      cc(0, 0, 101, 0), cc(0, 0, 6, 1),  -- half selected
      cc(0, 0, 100, 1), cc(1, 0, 6, 2), cc(1, 0, 38, 3), cc(1, 0, 38, 4),
      cc(1, 0, 96, 0), cc(1, 0, 97, 0), cc(0, 0, 97, 0),
      cc(1, 1, 6, 9),  -- another channel
      cc(0, 0, 99, 1), cc(0, 0, 98, 2), cc(0, 0, 96, 0), cc(0, 0, 6, 5),
      cc(0, 0, 101, 127), cc(0, 0, 100, 127), cc(0, 0, 6, 5),
      cc(0, 0, 100, 1), cc(0, 0, 101, 0), cc(1, 0, 38, 7),
      cc(0, 0, 121, 0), cc(0, 0, 6, 5),
    })).to.be_equal_to('1 0 rpn 1=256, 2 0 rpn 1=259, 3 0 rpn 1=260, '
      .. '4 0 rpn 1=261, 5 0 rpn 1=260, 5 0 rpn 1=259, 6 0 nrpn 130=640, '
      .. '7 0 rpn 1=263')
  end)

  it('should select no parameter after a reset', function()
    local port = midi.event.PortChannelPrefixEvent
    local select_range = {cc(0, 0, 101, 0), cc(0, 0, 100, 0), cc(0, 0, 6, 1)}
    local change = {cc(5, 0, 6, 2)}
    local other = midi.sysex.gs_reset()
    other.data[2] = 0x11
    for _, case in ipairs{
      {'0 0 rpn 0=128', midi.sysex.gm_reset()},
      {'0 0 rpn 0=128, 5 0 rpn 0=256', midi.sysex.master_volume(0, 0)},
      {'0 0 rpn 0=128, 5 0 rpn 0=256', other},
      {'0 0 rpn 0=128, 5 0 rpn 0=256', port(0, 1), midi.sysex.gm_reset(),
        port(0, 0)},
    } do
      expect(parameters(track_of(select_range, {case[2], case[3], case[4]},
        change))).to.be_equal_to(case[1])
    end
  end)

  it('should not know the value from before a reset', function()
    local range = {cc(0, 0, 101, 0), cc(0, 0, 100, 0), cc(0, 0, 6, 1)}
    local function after_reset(number, value)
      return parameters(track_of(range, {midi.sysex.gm_reset(),
        cc(0, 0, 101, 0), cc(0, 0, 100, 0), cc(0, 0, number, value)}))
    end
    expect(after_reset(38, 5)).to.be_equal_to('0 0 rpn 0=128, 0 0 rpn 0=5')
    expect(after_reset(96, 0)).to.be_equal_to('0 0 rpn 0=128')
  end)

  it('should keep the range when stepping', function()
    expect(parameters(track_of(
        {cc(0, 0, 101, 0), cc(0, 0, 100, 0), cc(0, 0, 6, 0),
         cc(1, 0, 97, 0)}))).to.be_equal_to('0 0 rpn 0=0, 1 0 rpn 0=0')
  end)

  it('should combine the halves of controllers', function()
    expect(controllers(track_of{
      cc(0, 0, 7, 100), cc(0, 0, 10, 1), cc(0, 0, 39, 5), cc(5, 0, 39, 6),
      cc(5, 0, 7, 1), cc(0, 0, 64, 127), cc(0, 0, 6, 1), cc(0, 0, 38, 1),
    })).to.be_equal_to('0 0 7=12805, 0 0 10=128, 5 0 7=12806, 10 0 7=128')
  end)

  it('should keep ports apart', function()
    local port = midi.event.PortChannelPrefixEvent
    local track = track_of{
      cc(0, 0, 101, 0), cc(0, 0, 100, 0), cc(0, 0, 7, 1),
      port(0, 1), cc(0, 0, 6, 1), cc(0, 0, 39, 2),
    }
    expect(#midi.parameter_changes(track)).to.be_equal_to(0)
    local changes = midi.controller_14bit_changes(track)
    expect(changes[1].port).to.be_equal_to(0)
    expect(changes[2].port).to.be_equal_to(1)
    expect(changes[2].value).to.be_equal_to(2)
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
