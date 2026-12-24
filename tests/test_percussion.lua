local unit = require 'llx.unit'
local llx = require 'llx'
local percussion = require('lua-midi.percussion').percussion
local instrument = require('lua-midi.instrument').instrument

_ENV = unit.create_test_env(_ENV)

describe('General MIDI numbers', function()
  it('maps drum names to the channel 10 notes', function()
    local notes = {
      high_q = 27, acoustic_bass_drum = 35, bass_drum_1 = 36,
      acoustic_snare = 38, low_tom = 45, crash_cymbal_1 = 49,
      tambourine = 54, open_surdo = 87,
    }
    for name, note in pairs(notes) do
      expect(llx.tointeger(percussion[name])).to.be_equal_to(note)
      expect(percussion[note].name).to.be_equal_to(name)
    end
  end)

  it('round trips every drum and instrument by name', function()
    for note = 27, 87 do
      local name = percussion[note].name
      expect(llx.tointeger(percussion[name])).to.be_equal_to(note)
    end
    for program = 0, 127 do
      local name = instrument[program].name
      expect(llx.tointeger(instrument[name])).to.be_equal_to(program)
    end
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
