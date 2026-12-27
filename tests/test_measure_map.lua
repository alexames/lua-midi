-- test_measure_map.lua
-- Unit tests for converting between ticks and measures and beats

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local event = midi.event
local MidiFile, Track = midi.MidiFile, midi.Track

_ENV = unit.create_test_env(_ENV)

-- A map for {delta time, numerator, denominator[, 32nds per quarter]}
local function map(ticks, ...)
  local track = Track{}
  for _, s in ipairs{...} do
    table.insert(track.events, event.TimeSignatureEvent(s[1], {
      numerator = s[2], denominator = s[3], thirty_seconds_per_quarter = s[4],
    }))
  end
  return MidiFile{format = 1, ticks = ticks, tracks = {track}}
    :get_measure_map()
end

local function position(measures, tick)
  return table.concat({measures:tick_to_position(tick)}, ' ')
end

local function expect_positions(measures, positions)
  for tick, expected in pairs(positions) do
    expect(position(measures, tick)).to.be_equal_to(expected)
    expect(measures:position_to_tick(measures:tick_to_position(tick)))
      .to.be_equal_to(tick)
  end
end

describe('Measure map', function()
  it('should use 4/4 by default', function()
    expect_positions(map(100), {
      [0] = '1 1 0', [99] = '1 1 99', [100] = '1 2 0', [399] = '1 4 99',
      [400] = '2 1 0', [1250] = '4 1 50',
    })
  end)

  it('should follow time signatures', function()
    expect_positions(map(100, {0, 3, 4}, {600, 6, 8}, {300, 4, 4}), {
      [299] = '1 3 99', [300] = '2 1 0', [600] = '3 1 0', [650] = '3 2 0',
      [899] = '3 6 49', [900] = '4 1 0', [1300] = '5 1 0',
    })
  end)

  it('should start a measure at a time signature', function()
    local measures = map(100, {0, 4, 4}, {450, 4, 4})
    expect_positions(measures,
      {[449] = '2 1 49', [450] = '3 1 0', [850] = '4 1 0'})
    expect(measures:position_to_tick(2, 3)).to.be_equal_to(600)
  end)

  it('should handle beats between ticks', function()
    local measures = map(3, {0, 5, 8})
    for tick = 0, 100 do
      expect(measures:position_to_tick(measures:tick_to_position(tick)))
        .to.be_equal_to(tick)
    end
    expect(position(measures, 2)).to.be_equal_to('1 2 0.5')
    expect(measures:position_to_tick(1, 2)).to.be_equal_to(1.5)
  end)

  it('should keep fractions of ticks', function()
    local measures = map(480, {0, 3, 4}, {1000, 7, 8})
    for _, tick in ipairs{0.1, 100.3, 479.99, 1000.7, 98765.4321} do
      local result =
        measures:position_to_tick(measures:tick_to_position(tick))
      expect(math.abs(result - tick) < 1e-5).to.be_true()
    end
    expect(measures:position_to_tick(1, 1, 0.1)).to.be_equal_to(0.1)
  end)

  it('should follow the 32nd notes per quarter note', function()
    expect_positions(map(100, {0, 4, 4, 16}), {[50] = '1 2 0', [200] = '2 1 0'})
  end)

  it('should tolerate values of 0', function()
    expect_positions(map(100, {0, 0, 4, 0}), {[150] = '2 1 50'})
  end)

  it('should reject invalid positions', function()
    local measures = map(100, {0, 3, 4})
    for _, invalid in ipairs{{0}, {1.5}, {1, 0}, {1, 4}, {1, 1.5},
        {1, 1, -1}, {1, 1, math.huge}, {1, 1, 0 / 0}} do
      expect(pcall(measures.position_to_tick, measures,
        invalid[1], invalid[2], invalid[3])).to.be_false()
    end
    expect(pcall(measures.tick_to_position, measures, -1)).to.be_false()
  end)

  it('should need ticks per quarter note', function()
    local file = MidiFile{}
    file:set_smpte_timing(25, 40)
    expect(pcall(file.get_measure_map, file)).to.be_false()
  end)

  it('should be separate for each pattern', function()
    local file = MidiFile{format = 2, ticks = 100, tracks = {
      Track{}, Track{event.TimeSignatureEvent(0, {numerator = 2})},
    }}
    expect(position(file:get_measure_map(1), 200)).to.be_equal_to('1 3 0')
    expect(position(file:get_measure_map(2), 200)).to.be_equal_to('2 1 0')
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
