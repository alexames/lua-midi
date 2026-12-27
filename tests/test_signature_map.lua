local unit = require 'llx.unit'
local midi = require 'lua-midi'
local MidiFile, Track = midi.MidiFile, midi.Track
local event = midi.event
local TimeSignatureEvent = event.TimeSignatureEvent
local KeySignatureEvent = event.KeySignatureEvent

_ENV = unit.create_test_env(_ENV)

describe('Signature map', function()
  it('should use defaults for missing signatures', function()
    local map = MidiFile():get_signature_map()
    local time = map:get_time_signature(0)
    expect(time.numerator).to.be_equal_to(4)
    expect(time.denominator).to.be_equal_to(4)
    expect(time.clocks_per_metronome_click).to.be_equal_to(24)
    expect(time.thirty_seconds_per_quarter).to.be_equal_to(8)
    local key = map:get_key_signature(300)
    expect(key.sharps_flats).to.be_equal_to(0)
    expect(key.is_minor).to.be_false()
  end)

  it('should follow time and key changes independently at absolute ticks',
    function()
      local file = MidiFile{format = 0, tracks = {Track{
        KeySignatureEvent(0, {sharps_flats = 2}),
        event.TextEvent(4, 'marker'),
        TimeSignatureEvent(6, {
          numerator = 6, denominator = 8,
          clocks_per_metronome_click = 36, thirty_seconds_per_quarter = 12,
        }),
        KeySignatureEvent(5, {sharps_flats = -3, is_minor = true}),
      }}}
      local map = file:get_signature_map()
      expect(map:get_key_signature(0).sharps_flats).to.be_equal_to(2)
      expect(map:get_time_signature(9).numerator).to.be_equal_to(4)
      local time = map:get_time_signature(10)
      expect(time.numerator).to.be_equal_to(6)
      expect(time.denominator).to.be_equal_to(8)
      expect(time.clocks_per_metronome_click).to.be_equal_to(36)
      expect(time.thirty_seconds_per_quarter).to.be_equal_to(12)
      expect(map:get_key_signature(14).sharps_flats).to.be_equal_to(2)
      local key = map:get_key_signature(15)
      expect(key.sharps_flats).to.be_equal_to(-3)
      expect(key.is_minor).to.be_true()
      expect(map:get_time_signature(20).denominator).to.be_equal_to(8)
    end)

  it('should merge simultaneous tracks in tick order with last change winning',
    function()
      local file = MidiFile{format = 1, tracks = {
        Track{
          TimeSignatureEvent(10, {numerator = 3}),
          TimeSignatureEvent(10, {numerator = 9}),
          KeySignatureEvent(0, {sharps_flats = 1}),
        },
        Track{
          TimeSignatureEvent(5, {numerator = 5}),
          TimeSignatureEvent(15, {numerator = 6}),
          TimeSignatureEvent(0, {numerator = 7}),
          KeySignatureEvent(0, {sharps_flats = -1}),
        },
      }}
      local map = file:get_signature_map()
      expect(map:get_time_signature(5).numerator).to.be_equal_to(5)
      expect(map:get_time_signature(19).numerator).to.be_equal_to(3)
      expect(map:get_time_signature(20).numerator).to.be_equal_to(7)
      expect(map:get_key_signature(20).sharps_flats).to.be_equal_to(-1)
    end)

  it('should look up each format 2 pattern separately', function()
    local file = MidiFile{format = 2, tracks = {
      Track{TimeSignatureEvent(0, {numerator = 3})},
      Track{KeySignatureEvent(0, {sharps_flats = 5})},
    }}
    expect(pcall(file.get_signature_map, file)).to.be_false()
    expect(pcall(file.get_signature_map, file, 3)).to.be_false()
    local first = file:get_signature_map(1)
    local second = file:get_signature_map(2)
    expect(first:get_time_signature(0).numerator).to.be_equal_to(3)
    expect(first:get_key_signature(0).sharps_flats).to.be_equal_to(0)
    expect(second:get_time_signature(0).numerator).to.be_equal_to(4)
    expect(second:get_key_signature(0).sharps_flats).to.be_equal_to(5)
  end)

  it('should snapshot SMPTE metadata and return independent tables',
    function()
      local time = TimeSignatureEvent(0, {numerator = 3})
      local key = KeySignatureEvent(1, {sharps_flats = -1})
      local file = MidiFile{format = 0, ticks = midi.SmpteDivision(25, 40),
        tracks = {Track{time, key}}}
      local map = file:get_signature_map()
      time:set_time_signature(5, 4)
      key:set_key_signature(1, true)
      map:get_time_signature(0).numerator = 6
      map:get_key_signature(1).sharps_flats = 3
      expect(map:get_time_signature(0).numerator).to.be_equal_to(3)
      expect(map:get_key_signature(0).sharps_flats).to.be_equal_to(0)
      expect(map:get_key_signature(1).sharps_flats).to.be_equal_to(-1)
    end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
