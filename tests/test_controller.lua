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

os.exit(run_unit_tests() == 0 and 0 or 1)
