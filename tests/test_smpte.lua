-- test_smpte.lua
-- Unit tests for SMPTE time division support

local unit = require 'llx.unit'

local midi = require 'lua-midi'
local midi_file = require 'lua-midi.midi_file'
local MidiFile = midi_file.MidiFile
local SmpteDivision = midi_file.SmpteDivision

_ENV = unit.create_test_env(_ENV)

describe('SMPTETimingTests', function()
  it('should return false for is_smpte by default', function()
    local mf = MidiFile()
    expect(mf:is_smpte()).to.be_falsy()
  end)

  it('should return true for is_smpte'
    .. ' when SMPTE timing is set to 24fps',
  function()
    local mf = MidiFile()
    mf:set_smpte_timing(24, 40)
    expect(mf:is_smpte()).to.be_truthy()
  end)

  it('should return correct fps when SMPTE timing is set to 24fps', function()
    local mf = MidiFile()
    mf:set_smpte_timing(24, 40)
    local fps, tpf = mf:get_smpte_timing()
    expect(fps).to.be_equal_to(24)
  end)

  it('should return correct ticks per frame'
    .. ' when SMPTE timing is set to 24fps',
  function()
    local mf = MidiFile()
    mf:set_smpte_timing(24, 40)
    local fps, tpf = mf:get_smpte_timing()
    expect(tpf).to.be_equal_to(40)
  end)

  it('should return correct fps when SMPTE timing is set to 25fps', function()
    local mf = MidiFile()
    mf:set_smpte_timing(25, 40)
    local fps, tpf = mf:get_smpte_timing()
    expect(fps).to.be_equal_to(25)
  end)

  it('should return correct ticks per frame'
    .. ' when SMPTE timing is set to 25fps',
  function()
    local mf = MidiFile()
    mf:set_smpte_timing(25, 40)
    local fps, tpf = mf:get_smpte_timing()
    expect(tpf).to.be_equal_to(40)
  end)

  it('should return correct fps when SMPTE timing'
    .. ' is set to 29.97fps drop-frame',
  function()
    local mf = MidiFile()
    mf:set_smpte_timing(29.97, 40)
    local fps, tpf = mf:get_smpte_timing()
    expect(math.abs(fps - 29.97) < 0.01).to.be_truthy()
  end)

  it('should return correct ticks per frame'
    .. ' when SMPTE timing is set to 29.97fps',
  function()
    local mf = MidiFile()
    mf:set_smpte_timing(29.97, 40)
    local fps, tpf = mf:get_smpte_timing()
    expect(tpf).to.be_equal_to(40)
  end)

  it('should return correct fps when SMPTE timing is set to 30fps', function()
    local mf = MidiFile()
    mf:set_smpte_timing(30, 40)
    local fps, tpf = mf:get_smpte_timing()
    expect(fps).to.be_equal_to(30)
  end)

  it('should return correct ticks per frame'
    .. ' when SMPTE timing is set to 30fps',
  function()
    local mf = MidiFile()
    mf:set_smpte_timing(30, 40)
    local fps, tpf = mf:get_smpte_timing()
    expect(tpf).to.be_equal_to(40)
  end)

  it('should throw error when invalid frame rate is set', function()
    local mf = MidiFile()
    local success = pcall(function()
      mf:set_smpte_timing(60, 40)  -- Invalid frame rate
    end)
    expect(success).to.be_falsy()
  end)

  it('should store SMPTE ticks as SmpteDivision'
    .. ' when SMPTE timing is set',
  function()
    local mf = MidiFile()
    mf:set_smpte_timing(25, 40)
    expect(mf:is_smpte()).to.be_truthy()
  end)

  it('should store frame rate when SMPTE timing is set', function()
    local mf = MidiFile()
    mf:set_smpte_timing(25, 40)
    expect(mf.ticks.frame_rate).to.be_equal_to(25)
  end)

  it('should store ticks per frame when SMPTE timing is set', function()
    local mf = MidiFile()
    mf:set_smpte_timing(25, 40)
    expect(mf.ticks.ticks_per_frame).to.be_equal_to(40)
  end)

  it('should encode SMPTE value as negative', function()
    local mf = MidiFile()
    mf:set_smpte_timing(25, 40)
    expect(mf.ticks.encoded < 0).to.be_truthy()
  end)

  it('should return false for is_smpte when regular ticks are used', function()
    local mf = MidiFile{ticks = 96}
    expect(mf:is_smpte()).to.be_falsy()
  end)

  it('should store regular ticks as number', function()
    local mf = MidiFile{ticks = 96}
    expect(type(mf.ticks) == 'number').to.be_truthy()
  end)

  it('should store correct value for regular ticks', function()
    local mf = MidiFile{ticks = 96}
    expect(mf.ticks).to.be_equal_to(96)
  end)

  it('should return nil fps when get_smpte_timing'
    .. ' is called on non-SMPTE file',
  function()
    local mf = MidiFile{ticks = 96}
    local fps, tpf = mf:get_smpte_timing()
    expect(fps).to.be_nil()
  end)

  it('should return nil ticks per frame when get_smpte_timing '
    .. 'is called on non-SMPTE file', function()
    local mf = MidiFile{ticks = 96}
    local fps, tpf = mf:get_smpte_timing()
    expect(tpf).to.be_nil()
  end)
end)

describe('SmpteDivisionTests', function()
  it('should create SmpteDivision with correct frame rate', function()
    local sd = SmpteDivision(25, 40)
    expect(sd.frame_rate).to.be_equal_to(25)
  end)

  it('should create SmpteDivision with correct ticks per frame', function()
    local sd = SmpteDivision(25, 40)
    expect(sd.ticks_per_frame).to.be_equal_to(40)
  end)

  it('should reject invalid frame rate', function()
    local ok = pcall(function() SmpteDivision(60, 40) end)
    expect(ok).to.be_falsy()
  end)

  it('should consider identical SmpteDivisions equal', function()
    local a = SmpteDivision(24, 40)
    local b = SmpteDivision(24, 40)
    expect(a == b).to.be_truthy()
  end)

  it('should consider SmpteDivisions with different frame '
    .. 'rates unequal', function()
    local a = SmpteDivision(24, 40)
    local b = SmpteDivision(25, 40)
    expect(a == b).to.be_falsy()
  end)

  it('should consider SmpteDivisions with different ticks '
    .. 'per frame unequal', function()
    local a = SmpteDivision(24, 40)
    local b = SmpteDivision(24, 80)
    expect(a == b).to.be_falsy()
  end)

  it('should clone SmpteDivision with equal values', function()
    local sd = SmpteDivision(30, 80)
    local c = sd:clone()
    expect(sd == c).to.be_truthy()
  end)

  it('should produce independent SmpteDivision clone', function()
    local sd = SmpteDivision(30, 80)
    local c = sd:clone()
    expect(rawequal(sd, c)).to.be_falsy()  -- different objects
  end)

  it('should convert SmpteDivision to readable string', function()
    local sd = SmpteDivision(25, 40)
    local str = tostring(sd)
    expect(str:match('SMPTE')).to.be_truthy()
    expect(str:match('25')).to.be_truthy()
    expect(str:match('40')).to.be_truthy()
  end)
end)

-- Helper: write a MidiFile to bytes, read it back, and return
-- the parsed result.
local function write_and_read_back(mf)
  local bytes = mf:__tobytes()
  local tmp = io.tmpfile()
  tmp:write(bytes)
  tmp:seek('set', 0)
  local parsed = MidiFile.read(tmp)
  tmp:close()
  return parsed
end

describe('SMPTERoundTripTests', function()
  it('should round-trip SMPTE 24fps timing', function()
    local original = MidiFile()
    original:set_smpte_timing(24, 40)
    local parsed = write_and_read_back(original)
    expect(parsed:is_smpte()).to.be_truthy()
    local fps, tpf = parsed:get_smpte_timing()
    expect(fps).to.be_equal_to(24)
    expect(tpf).to.be_equal_to(40)
  end)

  it('should round-trip SMPTE 25fps timing', function()
    local original = MidiFile()
    original:set_smpte_timing(25, 80)
    local parsed = write_and_read_back(original)
    expect(parsed:is_smpte()).to.be_truthy()
    local fps, tpf = parsed:get_smpte_timing()
    expect(fps).to.be_equal_to(25)
    expect(tpf).to.be_equal_to(80)
  end)

  it('should round-trip SMPTE 29.97fps drop-frame timing', function()
    local original = MidiFile()
    original:set_smpte_timing(29.97, 40)
    local parsed = write_and_read_back(original)
    expect(parsed:is_smpte()).to.be_truthy()
    local fps, tpf = parsed:get_smpte_timing()
    expect(math.abs(fps - 29.97) < 0.01).to.be_truthy()
    expect(tpf).to.be_equal_to(40)
  end)

  it('should round-trip SMPTE 30fps timing', function()
    local original = MidiFile()
    original:set_smpte_timing(30, 40)
    local parsed = write_and_read_back(original)
    expect(parsed:is_smpte()).to.be_truthy()
    local fps, tpf = parsed:get_smpte_timing()
    expect(fps).to.be_equal_to(30)
    expect(tpf).to.be_equal_to(40)
  end)

  it('should write fields that were assigned', function()
    local original = MidiFile()
    original:set_smpte_timing(25, 40)
    expect(original.ticks.encoded).to.be_equal_to(-25 * 256 + 40)
    original.ticks.frame_rate = 29.97
    original.ticks.ticks_per_frame = 80
    expect(original.ticks.encoded).to.be_equal_to(-29 * 256 + 80)
    expect(pcall(function() original.ticks.encoded = 1 end)).to.be_false()
    expect(original:__tobytes():sub(13, 14)).to.be_equal_to('\227\80')
    expect(write_and_read_back(original) == original).to.be_true()
    expect(write_and_read_back(original:clone()) == original).to.be_true()
  end)

  it('should name an invalid frame rate', function()
    for value, name in pairs{['25'] = '25', [30000 / 1001] = '29.97002997'} do
      local ok, message = pcall(SmpteDivision, value, 40)
      expect(ok).to.be_false()
      expect(message:find('frame rate: ' .. name, 1, true) ~= nil).to.be_true()
    end
    expect(select(2, pcall(SmpteDivision)):find('frame rate: nil', 1, true)
      ~= nil).to.be_true()
  end)

  it('should not write assigned fields that are invalid', function()
    for _, fields in ipairs{{60, 40}, {25, 0}, {25, 256}, {25, 1.5}, {},
        {25}, {'25', 40}} do
      local file = MidiFile()
      file:set_smpte_timing(25, 40)
      file.ticks.frame_rate, file.ticks.ticks_per_frame =
        fields[1], fields[2]
      expect(pcall(file.__tobytes, file)).to.be_false()
    end
  end)

  it('should preserve SMPTE equality through round-trip', function()
    local original = MidiFile()
    original:set_smpte_timing(25, 40)
    local parsed = write_and_read_back(original)
    expect(original == parsed).to.be_truthy()
  end)
end)

describe('Conversion to ticks per quarter note', function()
  local event = midi.event

  local function smpte_file(format, frame_rate, ticks_per_frame, tracks)
    return MidiFile{format = format, tracks = tracks,
      ticks = midi.SmpteDivision(frame_rate, ticks_per_frame)}
  end

  local function notes()
    return midi.Track{
      event.PrefixAssignmentEvent(0, 1), event.SequenceNameEvent(0, 'Notes'),
      event.TimeSignatureEvent(0), event.MetaEvent(0, {1}, 0x60),
      event.NoteBeginEvent(3, 0, 60, 100), event.SetTempoEvent(7, 250000),
      event.NoteEndEvent(1000, 0, 60, 0), event.MetaEvent(2, {0}, 0x51),
      event.EndOfTrackEvent(3)}
  end

  it('should keep the ticks and times of all events', function()
    for frame_rate, expected in pairs{
      [24] = {24, 1000000}, [25] = {25, 1000000},
      [29.97] = {30, 1001000}, [30] = {30, 1000000},
    } do
      for _, ticks_per_frame in ipairs{1, 40, 255} do
        local file = smpte_file(1, frame_rate, ticks_per_frame,
          {notes(), notes()})
        local copy = file:clone()
        local result = file:to_ticks_per_quarter()
        expect(file == copy).to.be_true()
        expect(result.format).to.be_equal_to(1)
        expect(result.ticks).to.be_equal_to(expected[1] * ticks_per_frame)
        local track = midi.Track{
          event.PrefixAssignmentEvent(0, 1),
          event.SequenceNameEvent(0, 'Notes'), event.TimeSignatureEvent(0),
          event.MetaEvent(0, {1}, 0x60), event.NoteBeginEvent(3, 0, 60, 100),
          event.NoteEndEvent(1007, 0, 60, 0), event.EndOfTrackEvent(5)}
        expect(result.tracks[2] == track).to.be_true()
        track.events:insert(1, event.SetTempoEvent(0, expected[2]))
        expect(result.tracks[1] == track).to.be_true()

        local before, after = file:get_tempo_map(), result:get_tempo_map()
        for _, tick in ipairs{0, 1, 3, 1010, 1000000} do
          local seconds = before:tick_to_seconds(tick)
          expect(math.abs(after:tick_to_seconds(tick) - seconds)
            <= seconds * 1e-12).to.be_true()
        end
        expect(MidiFile.from_bytes(result:__tobytes()) == result).to.be_true()
      end
    end
  end)

  it('should keep events after an End of Track event', function()
    local track = midi.Track{
      event.EndOfTrackEvent(5), event.MarkerEvent(0, 'after')}
    for _, last in ipairs{event.SetTempoEvent(5), event.EndOfTrackEvent(5)} do
      track.events:insert(last)
      local result = smpte_file(0, 25, 40, {track}):to_ticks_per_quarter()
      expect(result.tracks[1] == midi.Track{
        event.SetTempoEvent(0, 1000000), event.MarkerEvent(5, 'after'),
        event.EndOfTrackEvent(5)}).to.be_true()
      table.remove(track.events)
    end
  end)

  it('should not share events with the original', function()
    for _, file in ipairs{
      smpte_file(1, 25, 40, {notes()}), MidiFile{tracks = {notes()}},
    } do
      local copy = file:clone()
      for _, changed in ipairs(file:to_ticks_per_quarter().tracks[1].events) do
        changed.time_delta = 9
      end
      expect(file == copy).to.be_true()
    end
  end)

  it('should give every pattern of a format 2 file its tempo', function()
    local result = smpte_file(2, 25, 40, {notes(), midi.Track()})
      :to_ticks_per_quarter()
    expect(result.format).to.be_equal_to(2)
    for pattern = 1, 2 do
      expect(result:get_tempo_map(pattern):get_tempo(0))
        .to.be_equal_to(1000000)
    end
    expect(math.abs(result:get_duration(1) - 1.015) < 1e-9).to.be_true()
  end)

  it('should only copy other files and accept those without tracks',
  function()
    local file = MidiFile{ticks = 96, tracks = {notes()}}
    local result = file:to_ticks_per_quarter()
    expect(result == file).to.be_true()  -- with its tempo
    expect(rawequal(result, file)).to.be_false()
    result = smpte_file(1, 24, 10, {}):to_ticks_per_quarter()
    expect(result == MidiFile{ticks = 240}).to.be_true()
  end)

  it('should reject assigned fields that are invalid', function()
    for field, message in pairs{
      frame_rate = 'Invalid SMPTE frame rate: 0',
      ticks_per_frame = 'Ticks per frame must be 1-255, got 0',
    } do
      local file = smpte_file(1, 25, 40, {})
      file.ticks[field] = 0
      local ok, problem = pcall(file.to_ticks_per_quarter, file)
      expect(ok).to.be_false()
      expect(problem:find(message, 1, true) ~= nil).to.be_true()
    end
  end)

  it('should allow for a change of resolution', function()
    local result = smpte_file(0, 25, 40, {notes()})
      :to_ticks_per_quarter():change_resolution(500)
    -- 1015 of 1000 ticks per second become 507.5 of 500, which is rounded.
    expect(result:get_length()).to.be_equal_to(508)
    expect(math.abs(result:get_duration() - 1.016) < 1e-9).to.be_true()
  end)
end)

os.exit(run_unit_tests() == 0 and 0 or 1)
