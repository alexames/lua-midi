-- test_channel_states.lua
-- Unit tests for following the settings of channels

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local ChannelStates, MidiFile, Track =
  midi.ChannelStates, midi.MidiFile, midi.Track
local program, bend = event.ProgramChangeEvent, event.PitchWheelChangeEvent
local pressure = event.ChannelPressureChangeEvent

_ENV = unit.create_test_env(_ENV)

local function control(channel, number, value)
  return event.ControllerChangeEvent(0, channel, number, value)
end

local function states_after(...)
  local states = ChannelStates()
  for _, e in ipairs{...} do states:advance(e) end
  return states
end

-- All fields of a state in a fixed order
local function describe_state(state)
  local parts = {}
  local function add_table(name, values)
    local numbers = {}
    for number in pairs(values) do table.insert(numbers, number) end
    table.sort(numbers)
    for _, number in ipairs(numbers) do
      table.insert(parts, name .. number .. '=' .. values[number])
    end
  end
  for _, field in ipairs{
    'bank_msb', 'bank_lsb', 'program', 'pitch_bend', 'pressure'} do
    if state[field] then
      table.insert(parts, field .. '=' .. state[field])
    end
  end
  add_table('cc', state.controllers)
  add_table('rpn', state.registered_parameters)
  add_table('nrpn', state.non_registered_parameters)
  return table.concat(parts, ' ')
end

local function expect_state(states, expected, channel, port)
  expect(describe_state(states:get(channel or 0, port)))
    .to.be_equal_to(expected)
end

describe('Channel states', function()
  it('should only change with events that set something', function()
    expect_state(ChannelStates(), '')
    local states = ChannelStates()
    for _, expected in ipairs{'', 'program=5 cc7=9 rpn0=256'} do
      for _, e in ipairs{
        event.NoteBeginEvent(0, 0, 60, 1), event.NoteEndEvent(0, 0, 60, 0),
        event.PolyphonicKeyPressureEvent(0, 0, 60, 1),
        event.TextEvent(0, 'a'), event.SetTempoEvent(0, 1),
        event.SystemExclusiveEvent(0, {1}), midi.sysex.master_volume(0, 1),
        event.TimingClockEvent(0), event.ActiveSensingEvent(0),
      } do
        states:advance(e)
      end
      expect_state(states, expected)
      for _, e in ipairs{program(0, 0, 5), control(0, 7, 9),
          control(0, 101, 0), control(0, 100, 0), control(0, 6, 2)} do
        states:advance(e)
      end
    end
  end)

  it('should hold plain numbers', function()
    local violin, volume = program(0, 0, 0), control(0, 0, 100)
    violin.new_program_number = midi.instrument.violin
    volume.controller_number = midi.controller.volume
    local states = states_after(violin, volume)
    expect_state(states, 'program=40 cc7=100')
    states:advance(midi.sysex.gm_reset())
    expect_state(states, '')
    expect(midi.instrument.violin.value).to.be_equal_to(40)
  end)

  it('should be listed for the channels that are used', function()
    local states = ChannelStates()
    local function list()
      local parts = {}
      for channel, port, state in states:channels() do
        table.insert(parts,
          port .. '/' .. channel .. ' ' .. tostring(state.program))
        expect(rawequal(state, states:get(channel, port))).to.be_true()
      end
      return table.concat(parts, ', ')
    end
    expect(list()).to.be_equal_to('')
    states:get(3)
    expect(list()).to.be_equal_to('')
    states:advance(program(0, 0, 7), 255)
    states:advance(program(0, 15, 6), 1)
    states:advance(program(0, 15, 5))
    states:advance(event.NoteBeginEvent(0, 2, 60, 1), 1)
    states:advance(program(0, 0, 4), 1)
    expect(list()).to.be_equal_to('0/15 5, 1/0 4, 1/2 nil, 1/15 6, 255/0 7')
    states:advance(midi.sysex.gm_reset(), 1)
    expect(list())
      .to.be_equal_to('0/15 5, 1/0 nil, 1/2 nil, 1/15 nil, 255/0 7')
  end)

  it('should hold what was sent last', function()
    local states = states_after(
      program(0, 0, 5), control(0, 7, 100), bend(0, 0, 9000),
      pressure(0, 0, 3), program(0, 9, 1), control(0, 7, 90),
      control(0, 64, 127), bend(0, 0, 8192), control(9, 10, 0))
    expect_state(states,
      'program=5 pitch_bend=8192 pressure=3 cc7=90 cc64=127')
    expect_state(states, 'program=1 cc10=0', 9)
    expect_state(states, '', 1)
  end)

  it('should be separate for each port', function()
    local states = ChannelStates()
    states:advance(program(0, 0, 1))
    states:advance(program(0, 0, 2), 1)
    states:advance(program(0, 15, 3), 0)
    states:advance(program(0, 0, 4), 255)
    expect_state(states, 'program=1', 0, 0)
    expect_state(states, 'program=2', 0, 1)
    expect_state(states, 'program=3', 15)
    expect_state(states, 'program=4', 0, 255)
  end)

  it('should have the bank that the program was chosen from', function()
    local states = states_after(control(0, 0, 1), control(0, 32, 2))
    expect_state(states, 'cc0=1 cc32=2')
    states:advance(program(0, 0, 5))
    states:advance(control(0, 0, 3))
    expect_state(states, 'bank_msb=1 bank_lsb=2 program=5 cc0=3 cc32=2')
    states:advance(program(0, 0, 5))
    expect_state(states, 'bank_msb=3 bank_lsb=2 program=5 cc0=3 cc32=2')
  end)

  it('should follow the bytes of 14-bit controllers', function()
    local states = states_after(control(0, 1, 5), control(0, 33, 6))
    expect_state(states, 'cc1=5 cc33=6')
    states:advance(control(0, 1, 5))
    expect_state(states, 'cc1=5 cc33=0')
    expect_state(states_after(control(0, 63, 6), control(0, 31, 1)),
      'cc31=1 cc63=0')
    expect_state(states_after(control(0, 64, 6), control(0, 32, 1)),
      'cc32=1 cc64=6')
  end)

  it('should leave out what is not a setting', function()
    local states = ChannelStates()
    for number = 0, 127 do states:advance(control(0, number, 1)) end
    local controllers = states:get(0).controllers
    local missing = {}
    for number = 0, 127 do
      if not controllers[number] then table.insert(missing, number) end
    end
    expect(table.concat(missing, ' ')).to.be_equal_to(
      '6 38 84 88 96 97 98 99 100 101 120 121 122 123 124 125 126 127')
  end)

  it('should follow parameters', function()
    local states = ChannelStates()
    for _, e in ipairs(midi.rpn_events(0, 0, 0, 12 * 128 + 5)) do
      states:advance(e)
    end
    for _, e in ipairs(midi.nrpn_events(0, 0, 300, 7)) do
      states:advance(e, 1)
    end
    expect_state(states, 'rpn0=1541')
    expect_state(states, 'nrpn300=7', 0, 1)
    -- None is selected now.
    states:advance(control(0, 6, 1))
    expect_state(states, 'rpn0=1541')
    states:advance(control(0, 101, 0))
    states:advance(control(0, 100, 0))
    states:advance(control(0, 96, 0))
    expect_state(states, 'rpn0=1542')
    states:advance(control(0, 121, 0))
    states:advance(control(0, 96, 0))
    expect(states:get(0).registered_parameters[0]).to.be_equal_to(1542)
  end)

  it('should be reset partly by Reset All Controllers', function()
    local reset = 'pitch_bend=8192 pressure=0 '
      .. 'cc1=0 cc11=127 cc64=0 cc65=0 cc66=0 cc67=0'
    expect_state(states_after(control(0, 121, 0)), reset)
    expect_state(states_after(
      program(0, 0, 5), bend(0, 0, 0), pressure(0, 0, 9), control(0, 1, 9),
      control(0, 33, 9), control(0, 64, 127), control(0, 121, 5)),
      'program=5 ' .. reset:gsub('cc11=127', '%0 cc33=0'))
    -- Volume, pan, sound controllers, effects and all others stay.
    local states = ChannelStates()
    for number = 0, 95 do states:advance(control(0, number, 50)) end
    states:advance(control(0, 121, 0))
    local changed = {}
    for number, value in pairs(states:get(0).controllers) do
      if value ~= 50 and (number < 33 or number > 63) then
        table.insert(changed, number)
      end
    end
    table.sort(changed)
    expect(table.concat(changed, ' ')).to.be_equal_to('1 11 64 65 66 67')
  end)

  it('should be reset for one channel only', function()
    local states = ChannelStates()
    for channel = 0, 1 do
      for _, e in ipairs{
        bend(0, channel, 5), pressure(0, channel, 6), control(channel, 1, 7),
        control(channel, 101, 0), control(channel, 100, 0),
        control(channel, 6, 1),
      } do
        states:advance(e)
      end
    end
    states:advance(control(0, 121, 0))
    -- Channel 1 still has the parameter selected, and channel 0 its value.
    states:advance(control(0, 96, 0))
    states:advance(control(1, 96, 0))
    expect_state(states, 'pitch_bend=5 pressure=6 cc1=7 rpn0=129', 1)
    states:advance(control(0, 101, 0))
    states:advance(control(0, 100, 0))
    states:advance(control(0, 96, 0))
    expect(states:get(0).registered_parameters[0]).to.be_equal_to(129)
  end)

  it('should not change with resets that are not for most devices', function()
    local reset = midi.sysex.gs_reset()
    local states = states_after(control(0, 7, 5), reset)
    expect_state(states, '')
    reset.data[2] = 0x11
    states = states_after(control(0, 7, 5), reset)
    expect_state(states, 'cc7=5')
  end)

  it('should be forgotten when the device is reset', function()
    local all = 'bank_msb=1 bank_lsb=2 program=5 pitch_bend=0 pressure=9 '
      .. 'cc0=1 cc32=2 rpn0=256 nrpn130=384'
    for _, reset in ipairs{
      midi.sysex.gm_reset(), midi.sysex.gs_reset(),
      event.SystemResetEvent(0),
    } do
      local states = ChannelStates()
      local state = states:get(0)
      local fields = {}
      for field, value in pairs(state) do fields[field] = value end
      state.extra = {1}
      for port = 0, 1 do
        for _, e in ipairs{
          control(0, 0, 1), control(0, 32, 2), program(0, 0, 5),
          bend(0, 0, 0), pressure(0, 0, 9), control(0, 99, 1),
          control(0, 98, 2), control(0, 6, 3), control(0, 101, 0),
          control(0, 100, 0), control(0, 6, 2), program(0, 15, 6),
        } do states:advance(e, port) end
      end
      expect_state(states, all)
      states:advance(reset, 0)
      expect_state(states, '')
      expect_state(states, '', 15)
      expect_state(states, all, 0, 1)
      expect_state(states, 'program=6', 15, 1)
      -- The state is still followed, and no parameter is selected.
      for port = 0, 1 do
        states:advance(control(0, 6, 3), port)
        states:advance(control(0, 7, 4), port)
      end
      expect_state(states, 'cc7=4')
      expect(states:get(0, 1).registered_parameters[0]).to.be_equal_to(384)
      expect(rawequal(states:get(0), state)).to.be_true()
      for _, field in ipairs{
        'controllers', 'registered_parameters', 'non_registered_parameters',
      } do
        expect(rawequal(state[field], fields[field])).to.be_true()
      end
      -- What does not belong to it is left alone.
      expect(state.extra[1]).to.be_equal_to(1)
      states:advance(reset, 1)
      expect_state(states, '', 0, 1)
      expect_state(states, 'cc7=4')
    end
  end)

  it('should reject channels and ports that do not exist', function()
    local states = ChannelStates()
    for _, address in ipairs{
      {16}, {-1}, {0.5}, {'0'}, {}, {0, -1}, {0, 0.5}, {0, '1'}, {0, 256},
    } do
      expect(pcall(states.get, states, address[1], address[2]))
        .to.be_false()
    end
  end)
end)

describe('Channel states of a file', function()
  local port = event.PortChannelPrefixEvent

  local function song()
    return MidiFile{ticks = 100, tracks = {
      Track{program(0, 0, 1), program(50, 0, 2), program(50, 0, 3)},
      Track{program(50, 0, 4), control(0, 7, 9), port(10, 1),
        program(0, 0, 5)},
    }}
  end

  it('should include the events at the tick', function()
    local file = song()
    for tick, expected in pairs{
      [-1] = '', [0] = 'program=1', [49] = 'program=1',
      [49.5] = 'program=1', [50] = 'program=4 cc7=9',
      [99] = 'program=4 cc7=9', [100] = 'program=3 cc7=9',
      [math.huge] = 'program=3 cc7=9',
    } do
      expect_state(file:get_channel_states(tick), expected)
    end
    expect_state(file:get_channel_states(59), '', 0, 1)
    expect_state(file:get_channel_states(60), 'program=5', 0, 1)
    expect(file == song()).to.be_true()
    expect_state(MidiFile():get_channel_states(5), '')
  end)

  it('should be those of one pattern in format 2', function()
    local file = song()
    file.format = 2
    expect_state(file:get_channel_states(50, 1), 'program=2')
    expect_state(file:get_channel_states(50, 2), 'program=4 cc7=9')
    expect_state(file:get_channel_states(50, -1), 'program=4 cc7=9')
    local ok, message = pcall(function()
      file:get_channel_states(50)
      return true
    end)
    expect(ok).to.be_false()
    expect(message:match('test_channel_states%.lua:%d+: Format 2 files need'))
      .to.be_truthy()
  end)

  it('should not need a valid division', function()
    local file = song()
    file.ticks = 0
    expect_state(file:get_channel_states(0), 'program=1')
  end)

  it('should need a tick', function()
    for _, file in ipairs{song(), MidiFile()} do
      expect(pcall(file.get_channel_states, file)).to.be_false()
      local _, message = pcall(file.get_channel_states, file, '5')
      expect(message:match('Tick must be a number$')).to.be_truthy()
    end
  end)

  it('should agree with what a part of the file repeats', function()
    local file = MidiFile{ticks = 100, tracks = {Track{
      control(0, 0, 1), control(0, 32, 2), program(0, 0, 3),
      control(0, 0, 4), control(0, 39, 5), control(0, 7, 6),
      bend(0, 0, 7), pressure(0, 0, 8), control(0, 101, 0),
      control(0, 100, 1), control(0, 6, 9), control(0, 121, 0),
      control(0, 1, 10), control(0, 98, 11), control(0, 99, 12),
      control(0, 38, 13), event.EndOfTrackEvent(10),
    }}}
    local expected = describe_state(file:get_channel_states(0):get(0))
    local part = file:slice(5)
    expect(describe_state(part:get_channel_states(0):get(0)))
      .to.be_equal_to(expected)
    expect(expected).to.be_equal_to('bank_msb=1 bank_lsb=2 program=3 '
      .. 'pitch_bend=8192 pressure=0 cc0=4 cc1=10 cc7=6 cc11=127 cc32=2 '
      .. 'cc39=0 cc64=0 cc65=0 cc66=0 cc67=0 rpn1=1152 nrpn1547=13')
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
