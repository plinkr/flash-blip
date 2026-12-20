--[[
Self-check for the music engine. The key check renders bytebeat.orc and compares
it sample by sample with the formula that used to be hardcoded in music.lua.

Run from game/:
  luajit -e 'require("lib.partitura.test_partitura")()'
]]

local engine = require("lib.partitura.engine")
local themes = require("lib.partitura.themes")

local ORCHESTRA_PATH, SCORE_PATH = themes.paths("bytebeat")
local MAIN_THEME_SAMPLES = 1572864

local SAMPLE_RATE = 32000
local WEB_RATE = 8000
local WEB_TICK_STEP = SAMPLE_RATE / WEB_RATE

-- The original hardcoded bytebeat, kept as the reference.

local function xor_bits(a, b, bits)
  local result, pow = 0, 1
  for _ = 1, bits do
    if a % 2 ~= b % 2 then
      result = result + pow
    end
    a, b, pow = math.floor(a / 2), math.floor(b / 2), pow * 2
  end
  return result
end

local function or_bits(a, b, bits)
  local result, pow = 0, 1
  for _ = 1, bits do
    if a % 2 == 1 or b % 2 == 1 then
      result = result + pow
    end
    a, b, pow = math.floor(a / 2), math.floor(b / 2), pow * 2
  end
  return result
end

local function bytebeat1(t)
  local y = t % 16384
  local drum = 0
  if y ~= 0 then
    local div = 3000 / y
    drum = (math.floor(div) % 2) * 35
  end
  local idx = math.floor(t / 65536) % 4
  local mults = "6689"
  local mult = tonumber(mults:sub(idx + 1, idx + 1))
  local temp = t * mult / 24
  local x = math.floor(temp) % 128
  local bass = x * y / 40000
  local t8_low = math.floor(t / 256) % 64
  local t10_low = math.floor(t / 1024) % 64
  local t14_low = math.floor(t / 16384) % 64
  local x_low = x % 64
  local xor_low = xor_bits(t8_low, t10_low, 6)
  local bor1 = or_bits(xor_low, t14_low, 6)
  local lead = or_bits(bor1, x_low, 6)
  return drum + bass + lead
end

local function sample_note(pattern, octave, rate_exponent, period, t)
  local idx = (math.floor(t / (2 ^ rate_exponent)) % period) + 1
  local char_code = pattern:byte(idx) or 32
  if char_code == 32 then
    return 0
  end
  return (t % 32) * math.pow(2, char_code / 12 - octave)
end

local function bytebeat2(t)
  local part1 = sample_note("0 0     7 7     037:<<", 6, 10, 32, t)
  local part2 = 0
  if math.floor(t / 4096) % 2 == 1 then
    local env = (4096 - (t % 4096)) / 4096
    part2 = sample_note("037", 4, 8, 3, t) * env
  end
  return part1 + part2
end

local function legacy_sample(t, amplitude)
  return (((bytebeat1(t) + bytebeat2(t)) / 128) - 1) * amplitude
end

local function read_source(path)
  if io and io.open then
    local handle = io.open(path, "rb")
    if handle then
      local source = handle:read("*a")
      handle:close()
      return source
    end
  end
  if love and love.filesystem then
    return love.filesystem.read(path)
  end
  return nil
end

local function load_music(orchestra_path, score_path)
  local orchestra = read_source(orchestra_path or ORCHESTRA_PATH)
  local score = read_source(score_path or SCORE_PATH)
  assert(orchestra, "cannot read " .. (orchestra_path or ORCHESTRA_PATH))
  assert(score, "cannot read " .. (score_path or SCORE_PATH))
  return engine.load(
    orchestra,
    score,
    SAMPLE_RATE,
    { orchestra_name = orchestra_path or ORCHESTRA_PATH, score_name = score_path or SCORE_PATH }
  )
end

local function check_raises(orchestra, score, expected)
  local names = { orchestra_name = "test.orc", score_name = "test.sco" }
  local ok, err = pcall(engine.compile, orchestra, score, names)
  assert(not ok, "expected this source to be rejected:\n" .. tostring(orchestra))
  assert(
    tostring(err):find(expected, 1, true),
    "expected the error to mention '" .. expected .. "', got: " .. tostring(err)
  )
end

-- Stubs love.sound so to_sound_data can be checked outside LOVE.
local function with_fake_sound_data(fn)
  if not rawget(_G, "love") then
    _G.love = {}
  end
  local previous = _G.love.sound
  _G.love.sound = {
    newSoundData = function()
      local data = { samples = {} }
      function data:setSample(index, value)
        self.samples[index + 1] = value
      end
      function data:getSample(index)
        return self.samples[index + 1]
      end
      return data
    end,
  }
  local ok, err = pcall(fn)
  _G.love.sound = previous
  assert(ok, err)
end

local function run_checks()
  local started = os.clock()
  local program = load_music()

  local total_samples = engine.total_samples(program)
  assert(total_samples == 1572864, "the score should be one loop of 1572864 samples, got " .. total_samples)

  local buffer = engine.render(program)

  -- any change to bytebeat.orc that alters a single sample fails here
  local amplitude = 0.2
  for i = 1, total_samples do
    local expected = legacy_sample(i - 1, amplitude)
    local got = buffer[i] or 0
    assert(
      got == expected,
      string.format("sample %d differs: orchestra gave %.17g, the bytebeat gave %.17g (t=%d)", i, got, expected, i - 1)
    )
  end

  -- web streams in chunks, so chunked output must match a full render
  local chunked = {}
  local chunk_size = 512
  local start = 0
  while start < total_samples do
    local count = math.min(chunk_size, total_samples - start)
    local slice = {}
    engine.render_range(program, slice, start, count)
    for i = 1, count do
      chunked[start + i] = slice[i]
    end
    start = start + count
  end
  for i = 1, total_samples do
    assert(chunked[i] == (buffer[i] or 0), "chunked render differs at sample " .. i)
  end

  -- every piece in the pool: audible, in range, and no click at the loop point
  assert(#themes.names >= 2, "the pool should hold more than one piece")
  for _, name in ipairs(themes.names) do
    local orchestra_path, score_path = themes.paths(name)
    local piece = load_music(orchestra_path, score_path)
    local piece_buffer, piece_total = engine.render(piece)
    assert(piece_total > SAMPLE_RATE, name .. " is too short to be a piece")

    -- native workers write chunks in whatever order the queue hands them out,
    -- so a piece rendered last chunk first must equal a full render
    local queue_chunk = engine.CHUNK_SIZE
    local reordered = {}
    for first = math.floor((piece_total - 1) / queue_chunk) * queue_chunk, 0, -queue_chunk do
      local count = math.min(queue_chunk, piece_total - first)
      local chunk = {}
      engine.render_range(piece, chunk, first, count)
      for offset = 1, count do
        reordered[first + offset] = chunk[offset] or 0
      end
    end
    for i = 1, piece_total do
      assert(
        reordered[i] == (piece_buffer[i] or 0),
        string.format("%s: chunks rendered last first differ from a full render at sample %d", name, i)
      )
    end

    local peak, energy, loudest_step = 0, 0, 0
    for i = 1, piece_total do
      local sample = piece_buffer[i] or 0
      assert(
        sample == sample and sample > -1 and sample < 1,
        name .. " leaves the audio range at sample " .. i .. ": " .. tostring(sample)
      )
      local magnitude = sample < 0 and -sample or sample
      if magnitude > peak then
        peak = magnitude
      end
      energy = energy + sample * sample
      if i > 1 then
        local step = math.abs(sample - (piece_buffer[i - 1] or 0))
        if step > loudest_step then
          loudest_step = step
        end
      end
    end
    assert(peak > 0.05, name .. " is silent, peak " .. peak)
    assert(math.sqrt(energy / piece_total) > 0.02, name .. " is too quiet overall")
    assert(loudest_step < 1, name .. " has a step the audio range cannot hold")

    local loop_jump = math.abs((piece_buffer[piece_total] or 0) - (piece_buffer[1] or 0))
    assert(
      loop_jump <= loudest_step,
      name .. " would click when it loops: it jumps " .. loop_jump .. " where the piece itself jumps " .. loudest_step
    )

    -- a fade-in from silence passes the click check but still leaves an
    -- audible hole at every repeat
    local window = math.floor(piece_total / 120)
    local function loudness(from, to)
      local squares = 0
      for i = from, to do
        local sample = piece_buffer[i] or 0
        squares = squares + sample * sample
      end
      return math.sqrt(squares / (to - from + 1))
    end
    local opening = loudness(1, window)
    local closing = loudness(piece_total - window + 1, piece_total)
    assert(
      opening * 2 >= closing,
      string.format(
        "%s starts at %.0f%% of the level it loops back from, so every repeat reopens from a hole",
        name,
        opening / closing * 100
      )
    )

    -- a piece that mixes `i` (output samples) with tick() only breaks when
    -- decimated, so the web render is checked for every piece
    local web_piece = load_music(orchestra_path, score_path)
    web_piece.sample_rate = WEB_RATE
    web_piece.tick_step = WEB_TICK_STEP
    web_piece.loop = true
    local web_total = engine.total_samples(web_piece)
    local web = {}
    engine.render_range(web_piece, web, 0, web_total)
    for i = 1, web_total do
      local sample = web[i] or 0
      assert(
        sample == sample and sample > -1 and sample < 1,
        name .. " leaves the audio range on the web build at sample " .. i .. ": " .. tostring(sample)
      )
    end
  end

  local main_theme = load_music(themes.paths(themes.main))
  local _, main_total = engine.render(main_theme)
  assert(
    main_total == MAIN_THEME_SAMPLES,
    "the main theme should be " .. MAIN_THEME_SAMPLES .. " samples, got " .. main_total
  )
  for level = 1, #themes.names + 1 do
    local expected = themes.names[(level - 1) % #themes.names + 1]
    assert(themes.for_level(string.format("%02d", level)) == expected, "level " .. level .. " should play " .. expected)
  end
  assert(themes.for_level(nil) == themes.main, "a level-less game should play the main theme")

  for lead_index, lead in ipairs(themes.names) do
    local rotation = themes.rotation(lead)
    assert(#rotation == #themes.names, lead .. " should rotate through the whole pool once")
    for turn, name in ipairs(rotation) do
      local expected = themes.names[(lead_index + turn - 2) % #themes.names + 1]
      assert(name == expected, string.format("turn %d after %s should be %s, got %s", turn, lead, expected, name))
    end
  end
  local outsider = themes.rotation("not_in_the_pool")
  assert(
    outsider[1] == "not_in_the_pool" and #outsider == #themes.names + 1,
    "a lead from outside the pool should be followed by the whole pool"
  )
  assert(themes.lead_seconds > themes.guest_seconds, "the lead should get a longer turn than its guests")

  -- a range past the end of the score renders nothing
  local short = {}
  engine.render_range(program, short, total_samples - 10, 100)
  for i = 11, 100 do
    assert(short[i] == nil, "nothing should be rendered past the end of the score")
  end

  program.sample_rate = WEB_RATE
  program.tick_step = WEB_TICK_STEP
  program.loop = true
  local web_total = engine.total_samples(program)
  assert(web_total == 393216, "the decimated render should be 393216 samples, got " .. web_total)
  local web = {}
  engine.render_range(program, web, web_total - 4, 8)
  for k = 0, 3 do
    local native_index = (web_total - 4 + k) * WEB_TICK_STEP + 1
    assert(
      web[k + 1] == (buffer[native_index] or 0),
      string.format("the decimated render differs at sample %d (tick %d)", k + 1, (web_total - 4 + k) * WEB_TICK_STEP)
    )
  end

  local wrapped = {}
  engine.render_range(program, wrapped, web_total - 2, 4)
  local first_two, last_two = {}, {}
  engine.render_range(program, first_two, 0, 2)
  engine.render_range(program, last_two, web_total - 2, 2)
  for i = 1, 2 do
    assert(wrapped[i] == last_two[i], "the end of the loop should render the end of the score")
    assert(wrapped[2 + i] == first_two[i], "the loop should wrap back to the start of the score")
  end
  program.sample_rate = SAMPLE_RATE
  program.tick_step = 1
  program.loop = false

  -- `voice = 0` must reset every sample, or a conditional write would carry
  -- over from the previous sample
  local reinitialised = engine.compile(
    [[
    instr 1
      voice = 0
      if (tick() % 2 == 0) then
        voice = 0.5
      endif
      out voice
    endin
    i1 0 0.002
  ]],
    nil,
    { orchestra_name = "reinit.orc" }
  )
  local reinit_buffer = engine.render(reinitialised)
  for i = 1, 64 do
    local expected = (i % 2 == 1) and 0.5 or 0
    assert(
      reinit_buffer[i] == expected,
      "an a-rate variable kept the previous sample at " .. i .. ": " .. tostring(reinit_buffer[i])
    )
  end

  local branched = engine.compile(
    [[
    instr 1
      istep = floor(tick() / 100)
      if (istep % 2 == 0) then
        aout = 1
      else
        aout = -1
      endif
      out aout
    endin
    i1 0 0.01
  ]],
    nil,
    { orchestra_name = "branch.orc" }
  )
  local branch_buffer = engine.render(branched)
  assert(#branch_buffer == 320, "expected 320 samples, got " .. #branch_buffer)
  for i = 1, 320 do
    local expected = (math.floor((i - 1) / 100) % 2 == 0) and 1 or -1
    assert(branch_buffer[i] == expected, "if/else chose the wrong branch at sample " .. i)
  end

  -- opcodes reached only through an a-rate branch are easy to miss when
  -- registering, which shows up as a nil call at render time
  local branch_only = engine.compile(
    [[
    instr 1
      if (tick() > 100) then
        aout = abs(sin(tick() / 100))
      else
        aout = 0
      endif
      out aout
    endin
    i1 0 0.01
  ]],
    nil,
    { orchestra_name = "branch_only.orc" }
  )
  local branch_only_buffer = engine.render(branch_only)
  assert(branch_only_buffer[1] == 0, "the branch should be silent before its condition holds")
  assert(branch_only_buffer[200] > 0, "the branch should be playing after its condition holds")

  -- same for opcodes in a later argument; also && and || must give 1 or 0
  local later_argument = engine.compile(
    [[
    instr 1
      aout = bitor(tick(), floor(tick() / 2))
      out aout + (1 || 0) + (0 && 5) - 2
    endin
    i1 0 0.0001
  ]],
    nil,
    { orchestra_name = "later_argument.orc" }
  )
  local later_buffer = engine.render(later_argument)
  assert(
    later_buffer[1] == -1,
    "the logic operators should answer 1 and 0, not a boolean: " .. tostring(later_buffer[1])
  )
  assert(later_buffer[3] == 2, "bitor() should be adding the two arguments, got " .. tostring(later_buffer[3]))

  local two_notes = engine.compile(
    [[
    instr 1
      out p4
    endin
    instr 2
      out p4
    endin
  ]],
    "i1 0 0.001 0.25\ni2 0 0.001 0.5\ne\n",
    { orchestra_name = "notes.orc", score_name = "notes.sco" }
  )
  local mixed = engine.render(two_notes)
  assert(mixed[1] == 0.75, "overlapping instruments should be summed, got " .. tostring(mixed[1]))

  -- a late note must land at its own offset in a sliced render, not at the
  -- start of the slice
  local delayed_note = engine.compile(
    [[
    instr 1
      out 1
    endin
  ]],
    "i1 0.5 0.25\ne\n",
    { orchestra_name = "delayed.orc", score_name = "delayed.sco" }
  )
  delayed_note.sample_rate = 8
  local delayed_full, delayed_total = engine.render(delayed_note)
  assert(delayed_total == 6, "expected 6 samples for delayed note, got " .. delayed_total)
  for i = 1, 4 do
    assert(delayed_full[i] == nil or delayed_full[i] == 0, "first 4 samples should be silence")
  end
  assert(delayed_full[5] == 1 and delayed_full[6] == 1, "samples 5 and 6 should be 1")

  local delayed_chunk = {}
  engine.render_range(delayed_note, delayed_chunk, 0, 6)
  for i = 1, 6 do
    assert(
      (delayed_chunk[i] or 0) == (delayed_full[i] or 0),
      string.format("chunked render differs from full at sample %d", i)
    )
  end

  local delayed_split = {}
  engine.render_range(delayed_note, delayed_split, 2, 4)
  for i = 1, 4 do
    assert(
      (delayed_split[i] or 0) == (delayed_full[2 + i] or 0),
      string.format("sliced render differs from full at offset %d", i)
    )
  end

  check_raises("instr 1\n  out 1\n", "i1 0 1\n", "test.orc:3: missing 'endin'")
  check_raises("instr 1\n  aout oscili 0.5\nendin\n", "i1 0 1\n", "oscili")
  check_raises("instr 1\n  aout oscili 0.5\nendin\n", "i1 0 1\n", "unknown opcode 'oscili'")
  check_raises("instr 1\n  aout = limit(1, 2)\nendin\n", "i1 0 1\n", "takes 3 argument")
  check_raises("instr 1\n  out typo + 1\nendin\n", "i1 0 1\n", "undefined variable 'typo'")
  check_raises("instr 1\n  out 1\nendin\n", "i1 0 1\ni9 0 1\n", "instrument 9, which is not declared")
  check_raises("instr 1\n  out 1\nendin\n", "i1 0\n", "needs at least a start and a duration")
  check_raises("instr 1\n  out 1\nendin\n", "i1 0 0\n", "zero duration")
  check_raises("instr 1\n  if (1 == 1)\n    out 1\nendin\n", "i1 0 1\n", "expected 'then'")
  check_raises("instr 1\n  out 1 +\nendin\n", "i1 0 1\n", "test.orc:2: unexpected 'nl' in an expression")
  check_raises("instr 1\n  out 1\nendin\n", "f1 0 4 1 0\n", "'f1' is not supported")
  check_raises("instr 1\n  out 1\n  out 1\nendin\ninstr 1\n  out 2\nendin\n", "i1 0 1\n", "declared twice")
  check_raises("sr = 32000\ninstr 1\n  out sr\nendin\nsr = 44100\n", "i1 0 1\n", "before the first 'instr'")
  check_raises("instr 1\n  out 1.2.3\nendin\n", "i1 0 1\n", "malformed number '1.2.3")
  check_raises("instr 1\n  out 1e\nendin\n", "i1 0 1\n", "malformed number '1e")

  local numbers = engine.compile("instr 1\n  out 2.5e-1 + .5 + 1E1 - 10\nendin\n", "i1 0 0.001\n")
  local numbers_buffer = engine.render(numbers)
  assert(numbers_buffer[1] == 0.75, "number literals parsed wrong, got " .. tostring(numbers_buffer[1]))

  local guarded = engine.compile(
    [[
    instr 1
      out 1 / (floor(tick() / 100) - 1)
    endin
    i1 0 0.01
  ]],
    nil,
    { orchestra_name = "guard.orc" }
  )
  local guarded_buffer = engine.render(guarded)
  assert(guarded_buffer[1] == -1, "the score should still be right before the division blows up")
  with_fake_sound_data(function()
    local sound_data = engine.to_sound_data(guarded_buffer, SAMPLE_RATE, #guarded_buffer)
    for i = 1, #guarded_buffer do
      local sample = sound_data:getSample(i - 1)
      assert(sample == sample and sample > -2 and sample < 2, "sample " .. i .. " is not audio safe")
    end
    assert(sound_data:getSample(100) == 0, "a division by zero should come out as silence")
  end)

  -- generated code precedence: `||` inside if/arithmetic/!, and a negated
  -- negative constant, which would emit "--" (a Lua comment)
  local logic = engine.compile(
    [[
    instr 1
      t = tick()
      gate = 0
      if (t == 0 || t == 1) then
        gate = 1
      endif
      negated = -(0 - 5)
      out gate + (t == 0 || t == 1) * 10 + !(t == 0 || t == 1) * 100 + negated * 1000
    endin
    i1 0 0.000125
  ]],
    nil,
    { orchestra_name = "logic.orc" }
  )
  local logic_buffer = engine.render(logic)
  local logic_expected = { 5011, 5011, 5100, 5100 }
  for i = 1, #logic_expected do
    assert(
      logic_buffer[i] == logic_expected[i],
      string.format(
        "logical operators at sample %d: expected %d, got %s",
        i,
        logic_expected[i],
        tostring(logic_buffer[i])
      )
    )
  end

  local elapsed = os.clock() - started
  print(string.format("partitura engine: %d samples verified against the bytebeat in %.2fs", total_samples, elapsed))
end

return run_checks
