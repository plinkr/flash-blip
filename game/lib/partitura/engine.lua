--[[
Compiles an orchestra and score into a renderable program.

  local program = engine.compile(orc_source, sco_source, { orchestra_name = "music.orc" })
  program.sample_rate = 32000   -- rate the piece is rendered at
  program.tick_step = 1         -- source ticks advanced per rendered sample
  program.loop = false          -- wrap the requested range back to the start

  local buffer, total = engine.render(program)
  engine.render_range(program, buffer, 0, 512)

Each instrument becomes generated Lua source rather than an interpreted tree,
so LuaJIT can compile the per sample loop down to plain arithmetic.

Opcodes are pure and instruments keep no state between calls, so any slice of
a piece renders the same samples as the whole thing. That is what lets native
split the work across threads and web stream it, with identical output.

Only to_sound_data() needs love, so the rest runs under plain LuaJIT.
]]

local parser = require("lib.partitura.parser")
local opcodes = require("lib.partitura.opcodes")

local engine = {}

-- Render threads take a piece from a shared queue in chunks of this many
-- samples: small enough to notice a cancel quickly, large enough to keep the
-- overhead low. The self-check renders in the same chunks.
engine.CHUNK_SIZE = 32768

-- LuaJIT has loadstring, Lua 5.2+ only load
local compile_source = loadstring or load

local GLOBAL_VARS = { sr = true, nchnls = true, ["0dbfs"] = true, i = true }
local RESERVED_VARS = { sr = true, nchnls = true, ["0dbfs"] = true, i = true, out = true, tick = true }
local DEFAULT_SAMPLE_RATE = 32000

-- Locals of the generated code. Instrument variables get a v_ prefix so they
-- can never shadow these.
local ENV = "e_env"
local OUT = "e_out"
local INDEX = "e_index"
local SAMPLE = "e_sample"
local FIRST = "e_first"
local LAST = "e_last"
local OUT_BASE = "e_out_base"
local OPS = "e_ops"
local TICK = "e_tick"
local STEP = "e_tick_step"

local FOLD_OPERATORS = {
  ["+"] = function(a, b)
    return a + b
  end,
  ["-"] = function(a, b)
    return a - b
  end,
  ["*"] = function(a, b)
    return a * b
  end,
  ["/"] = function(a, b)
    return a / b
  end,
  ["%"] = function(a, b)
    return a % b
  end,
  ["^"] = function(a, b)
    return a ^ b
  end,
  [".."] = function(a, b)
    return a .. b
  end,
  ["=="] = function(a, b)
    return a == b and 1 or 0
  end,
  ["!="] = function(a, b)
    return a ~= b and 1 or 0
  end,
  ["<"] = function(a, b)
    return a < b and 1 or 0
  end,
  ["<="] = function(a, b)
    return a <= b and 1 or 0
  end,
  [">"] = function(a, b)
    return a > b and 1 or 0
  end,
  [">="] = function(a, b)
    return a >= b and 1 or 0
  end,
  ["&&"] = function(a, b)
    return (a ~= 0 and b ~= 0) and 1 or 0
  end,
  ["||"] = function(a, b)
    return (a ~= 0 or b ~= 0) and 1 or 0
  end,
}

-- Lua's and/or return an operand, not a number, but this language needs 1 or 0.
-- The outer parentheses matter: callers append "~= 0" or arithmetic, which
-- would otherwise bind to the trailing "or 0" alone.
local LUA_OPERATOR = { ["!="] = "~=" }
local LUA_COMPARISON = { ["=="] = true, ["!="] = true, ["<"] = true, ["<="] = true, [">"] = true, [">="] = true }

local LUA_EXPRESSION = {
  ["&&"] = function(left, right)
    return "((" .. left .. " ~= 0) and (" .. right .. " ~= 0) and 1 or 0)"
  end,
  ["||"] = function(left, right)
    return "(((" .. left .. " ~= 0) or (" .. right .. " ~= 0)) and 1 or 0)"
  end,
}

local function is_finite(value)
  return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

local function number_literal(value)
  return string.format("%.17g", value)
end

local function string_literal(value)
  local escaped = value:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r")
  return '"' .. escaped .. '"'
end

local function literal(value)
  if type(value) == "string" then
    return string_literal(value)
  end
  if is_finite(value) then
    return number_literal(value)
  end
  return nil
end

-- Folds an expression at compile time, or returns nil if it depends on the sample.
local function constant_value(node)
  local op = node.op

  if op == "num" or op == "str" then
    return node.value
  end

  if op == "un" then
    local value = constant_value(node.operand)
    if value ~= nil and node.oper == "-" and is_finite(value) then
      return -value
    end
    return nil
  end

  if op == "bin" then
    local left, right = constant_value(node.left), constant_value(node.right)
    if left == nil or right == nil then
      return nil
    end
    return FOLD_OPERATORS[node.oper](left, right)
  end

  if op == "call" then
    local entry = opcodes[node.name]
    if not entry or node.name == "tick" then
      return nil
    end
    local args = {}
    for i, arg_node in ipairs(node.args) do
      local value = constant_value(arg_node)
      if value == nil then
        return nil
      end
      args[i] = value
    end
    return entry.f(args[1], args[2], args[3])
  end

  return nil
end

local function check_variable(name, node, scope)
  if GLOBAL_VARS[name] then
    return
  end
  if name:match("^p%d+$") then
    return
  end
  if not scope.names[name] then
    error(string.format("%s:%d: undefined variable '%s', assign it before using it", scope.source, node.line, name), 0)
  end
end

local function check_opcode(node, scope)
  local entry = opcodes[node.name]
  if not entry then
    error(string.format("%s:%d: unknown opcode '%s'", scope.source, node.line, node.name), 0)
  end
  if #node.args ~= entry.n then
    error(
      string.format(
        "%s:%d: opcode '%s' takes %d argument(s), got %d",
        scope.source,
        node.line,
        node.name,
        entry.n,
        #node.args
      ),
      0
    )
  end
  -- math.tanh and math.pow are missing on some Lua builds. Fail here with a
  -- line number instead of a nil call halfway through a render.
  if node.name ~= "tick" and type(entry.f) ~= "function" then
    error(string.format("%s:%d: opcode '%s' has no implementation on this Lua", scope.source, node.line, node.name), 0)
  end
  scope.used_opcodes[node.name] = true
  return entry
end

local function expression_rate(node, scope)
  local op = node.op

  if op == "num" or op == "str" then
    return "i"
  end

  if op == "var" then
    check_variable(node.name, node, scope)
    if GLOBAL_VARS[node.name] or node.name:match("^p%d+$") then
      scope.env_vars[node.name] = true
    end
    return scope.rate[node.name] or "i"
  end

  if op == "un" then
    return expression_rate(node.operand, scope)
  end

  if op == "bin" then
    local left = expression_rate(node.left, scope)
    local right = expression_rate(node.right, scope)
    return (left == "a" or right == "a") and "a" or "i"
  end

  if op == "call" then
    local entry = check_opcode(node, scope)
    -- no early exit: opcodes in later arguments still need registering
    local rate = entry.rate == "a" and "a" or "i"
    for _, arg_node in ipairs(node.args) do
      if expression_rate(arg_node, scope) == "a" then
        rate = "a"
      end
    end
    return rate
  end

  return "i"
end

local force_rate

local function mark_body(body, scope, force_a)
  local is_a = force_a

  for _, statement in ipairs(body) do
    if statement.op == "assign" then
      if RESERVED_VARS[statement.name] or statement.name:match("^p%d+$") then
        error(string.format("%s:%d: cannot assign to '%s'", scope.source, statement.line, statement.name), 0)
      end
      local rate = force_a and "a" or expression_rate(statement.expr, scope)
      -- once a-rate, always a-rate, so writes to it keep their source order
      local previous = scope.rate[statement.name]
      scope.rate[statement.name] = (previous == "a" or rate == "a") and "a" or "i"
      scope.names[statement.name] = true
      statement.rate = scope.rate[statement.name]
      is_a = is_a or statement.rate == "a"
    elseif statement.op == "out" then
      statement.rate = "a"
      if not force_a then
        for _, expr_node in ipairs(statement.exprs) do
          expression_rate(expr_node, scope)
        end
      end
      is_a = true
    elseif statement.op == "if" then
      -- no early exit: every branch must register its variables and opcodes
      local rate = "i"
      for _, branch in ipairs(statement.branches) do
        if expression_rate(branch.cond, scope) == "a" then
          rate = "a"
        end
        if mark_body(branch.body, scope, false) == "a" then
          rate = "a"
        end
      end
      if statement.else_body and mark_body(statement.else_body, scope, false) == "a" then
        rate = "a"
      end
      statement.rate = rate
      if rate == "a" and not force_a then
        -- a branch picked per sample must also run its body per sample
        for _, branch in ipairs(statement.branches) do
          force_rate(branch.body, scope)
        end
        if statement.else_body then
          force_rate(statement.else_body, scope)
        end
      end
      is_a = is_a or rate == "a"
    end
  end

  return is_a
end

force_rate = function(body, scope)
  for _, statement in ipairs(body) do
    if statement.op == "assign" then
      statement.rate = "a"
      scope.rate[statement.name] = "a"
    elseif statement.op == "if" then
      statement.rate = "a"
      for _, branch in ipairs(statement.branches) do
        force_rate(branch.body, scope)
      end
      if statement.else_body then
        force_rate(statement.else_body, scope)
      end
    end
  end
end

-- Top level i-rate initialisers of variables that are also written per sample.
-- They are re-run every sample, as Csound does, so `voice = 0` followed by a
-- conditional `voice = ...` resets instead of carrying the last value over.
-- Initialisers inside branches are left alone: re-running them
-- unconditionally would change their meaning.
local function per_sample_inits(body, scope)
  local inits = {}
  for _, statement in ipairs(body) do
    if statement.op == "assign" and statement.rate == "i" and scope.rate[statement.name] == "a" then
      inits[#inits + 1] = statement
    end
  end
  return inits
end

local function emit_expression(node, scope)
  local op = node.op

  if op == "num" or op == "str" then
    return literal(node.value)
  end

  if op == "var" then
    return "v_" .. node.name
  end

  if op == "un" then
    if node.oper == "-" then
      -- the inner parentheses keep a folded negative operand from forming "--",
      -- which Lua reads as the start of a comment
      return "(-(" .. emit_expression(node.operand, scope) .. "))"
    end
    return "(" .. emit_expression(node.operand, scope) .. " == 0 and 1 or 0)"
  end

  if op == "bin" then
    local folded = constant_value(node)
    if folded ~= nil then
      local text = literal(folded)
      if text then
        return text
      end
    end
    local left = emit_expression(node.left, scope)
    local right = emit_expression(node.right, scope)
    local as_expression = LUA_EXPRESSION[node.oper]
    if as_expression then
      return as_expression(left, right)
    end
    local text = "(" .. left .. " " .. (LUA_OPERATOR[node.oper] or node.oper) .. " " .. right .. ")"
    if LUA_COMPARISON[node.oper] then
      -- comparisons feed arithmetic, so a boolean has to become 1 or 0
      return "(" .. text .. " and 1 or 0)"
    end
    return text
  end

  if op == "call" then
    if node.name == "tick" then
      return TICK
    end
    local folded = constant_value(node)
    if folded ~= nil then
      local text = literal(folded)
      if text then
        return text
      end
    end
    local args = {}
    for i, arg_node in ipairs(node.args) do
      args[i] = emit_expression(arg_node, scope)
    end
    return "op_" .. node.name .. "(" .. table.concat(args, ", ") .. ")"
  end

  return "0"
end

local function emit_body(body, scope, rate, lines, indent)
  for _, statement in ipairs(body) do
    if statement.rate == rate then
      if statement.op == "assign" then
        lines[#lines + 1] = indent
          .. "v_"
          .. statement.name
          .. " = "
          .. emit_expression(statement.expr, scope)
          .. " -- line "
          .. statement.line
      elseif statement.op == "out" then
        local parts = {}
        for _, expr_node in ipairs(statement.exprs) do
          parts[#parts + 1] = emit_expression(expr_node, scope)
        end
        lines[#lines + 1] = indent
          .. OUT
          .. "["
          .. INDEX
          .. "] = ("
          .. OUT
          .. "["
          .. INDEX
          .. "] or 0) + ("
          .. table.concat(parts, " + ")
          .. ")"
      elseif statement.op == "if" then
        local branches = statement.branches
        lines[#lines + 1] = indent .. "if " .. emit_expression(branches[1].cond, scope) .. " ~= 0 then"
        emit_body(branches[1].body, scope, rate, lines, indent .. "  ")
        for i = 2, #branches do
          lines[#lines + 1] = indent .. "elseif " .. emit_expression(branches[i].cond, scope) .. " ~= 0 then"
          emit_body(branches[i].body, scope, rate, lines, indent .. "  ")
        end
        if statement.else_body then
          lines[#lines + 1] = indent .. "else"
          emit_body(statement.else_body, scope, rate, lines, indent .. "  ")
        end
        lines[#lines + 1] = indent .. "end"
      end
    end
  end
end

local function generate_instrument(instrument, source_name)
  if not compile_source then
    error("this Lua build cannot compile a string into a function, so the music engine cannot run", 0)
  end

  local scope = { source = source_name, rate = {}, names = {}, env_vars = {}, used_opcodes = {} }
  mark_body(instrument.body, scope, false)

  local signature = { ENV, FIRST, LAST, OUT_BASE, STEP, OPS }
  local names = {}
  for name in pairs(scope.names) do
    names[#names + 1] = name
  end
  table.sort(names)

  local lines = {
    "return function(" .. table.concat(signature, ", ") .. ")",
    "  local " .. OUT .. " = " .. ENV .. ".out",
  }

  local opcodes_used = {}
  for name in pairs(scope.used_opcodes) do
    if name ~= "tick" then
      opcodes_used[#opcodes_used + 1] = name
    end
  end
  table.sort(opcodes_used)
  if #opcodes_used > 0 then
    local aliases, values = {}, {}
    for i, name in ipairs(opcodes_used) do
      aliases[i] = "op_" .. name
      values[i] = OPS .. "." .. name .. ".f"
    end
    lines[#lines + 1] = "  local " .. table.concat(aliases, ", ") .. " = " .. table.concat(values, ", ")
  end

  local env_vars = {}
  for name in pairs(scope.env_vars) do
    env_vars[#env_vars + 1] = name
  end
  table.sort(env_vars)
  if #env_vars > 0 then
    local locals_, values = {}, {}
    for i, name in ipairs(env_vars) do
      locals_[i] = "v_" .. name
      values[i] = ENV .. (name:match("^p%d+$") and ("." .. name) or ('["' .. name .. '"]'))
    end
    lines[#lines + 1] = "  local " .. table.concat(locals_, ", ") .. " = " .. table.concat(values, ", ")
  end

  if #names > 0 then
    local declared = {}
    for i, name in ipairs(names) do
      declared[i] = "v_" .. name
    end
    lines[#lines + 1] = "  local " .. table.concat(declared, ", ")
  end

  emit_body(instrument.body, scope, "i", lines, "  ")

  local inits = per_sample_inits(instrument.body, scope)

  lines[#lines + 1] = "  local " .. INDEX .. " = " .. OUT_BASE
  lines[#lines + 1] = "  for " .. SAMPLE .. " = " .. FIRST .. ", " .. LAST .. " - 1 do"
  lines[#lines + 1] = "    local " .. TICK .. " = " .. SAMPLE .. " * " .. STEP

  for _, statement in ipairs(inits) do
    lines[#lines + 1] = "    v_" .. statement.name .. " = " .. emit_expression(statement.expr, scope)
  end
  emit_body(instrument.body, scope, "a", lines, "    ")

  lines[#lines + 1] = "    " .. INDEX .. " = " .. INDEX .. " + 1"
  lines[#lines + 1] = "  end"
  lines[#lines + 1] = "end"

  local chunk, failure = compile_source(table.concat(lines, "\n"), "@" .. source_name)
  if not chunk then
    error(
      string.format("could not compile instrument %d of %s: %s", instrument.number, source_name, tostring(failure)),
      0
    )
  end
  return chunk()
end

local function compile_score(score, instruments, source)
  local notes = {}
  for _, event in ipairs(score) do
    if event.op == "note" then
      local p = { event.instr }
      for i, field in ipairs(event.p) do
        if field.op ~= "num" then
          error(string.format("%s:%d: score fields must be plain numbers", source, event.line), 0)
        end
        p[i + 1] = field.value
      end
      local instrument = instruments[p[1]]
      if not instrument then
        error(string.format("%s:%d: score note for instrument %d, which is not declared", source, event.line, p[1]), 0)
      end
      if p[2] < 0 then
        error(string.format("%s:%d: score note starts before zero (p2)", source, event.line), 0)
      end
      if p[3] <= 0 then
        error(string.format("%s:%d: score note has a zero duration (p3)", source, event.line), 0)
      end
      notes[#notes + 1] = { instrument = instrument, p = p, start = p[2], duration = p[3], line = event.line }
    end
  end
  table.sort(notes, function(a, b)
    return a.start < b.start
  end)
  return notes
end

-- Raises a "file:line: message" error when anything is malformed.
function engine.compile(orchestra_source, score_source, opts)
  opts = opts or {}
  local orchestra_name = opts.orchestra_name or "orchestra"
  local score_name = opts.score_name or "score"

  local parsed = parser.parse(orchestra_source, score_source, orchestra_name, score_name)

  local instruments = {}
  for number, instrument in pairs(parsed.instruments) do
    instruments[number] = generate_instrument(instrument, orchestra_name)
  end

  local source_of_note = score_source and score_source:match("%S") and score_name or orchestra_name
  return {
    notes = compile_score(parsed.score, instruments, source_of_note),
    sample_rate = parsed.header.sr or DEFAULT_SAMPLE_RATE,
    tick_step = 1,
    loop = false,
  }
end

function engine.load(orchestra_source, score_source, sample_rate, names)
  local program = engine.compile(orchestra_source, score_source, names)
  program.sample_rate = sample_rate or program.sample_rate
  return program
end

function engine.total_samples(program)
  local end_time = 0
  for i = 1, #program.notes do
    local note = program.notes[i]
    local note_end = note.start + note.duration
    if note_end > end_time then
      end_time = note_end
    end
  end
  return math.floor(end_time * program.sample_rate + 0.5)
end

local function make_env(program, note, out, total_samples)
  local effective_sr = program.sample_rate * (program.tick_step or 1)
  local env = { out = out, sr = effective_sr, nchnls = 1, ["0dbfs"] = 1, i = total_samples }
  local p = note.p
  for i = 1, #p do
    env["p" .. i] = p[i]
  end
  return env
end

local function render_span(program, out, out_base, from_index, count)
  local to_index = from_index + count
  local sample_rate = program.sample_rate
  local tick_step = program.tick_step
  local total_samples = engine.total_samples(program)

  for i = 1, #program.notes do
    local note = program.notes[i]
    local from = math.floor(note.start * sample_rate + 0.5)
    local to = math.floor((note.start + note.duration) * sample_rate + 0.5)
    if from < from_index then
      from = from_index
    end
    if to > to_index then
      to = to_index
    end
    if to > from then
      note.instrument(
        make_env(program, note, out, total_samples),
        from,
        to,
        out_base + (from - from_index),
        tick_step,
        opcodes
      )
    end
  end
end

-- Returns a 1-indexed buffer and its length; nil entries are silence.
function engine.render(program)
  local total_samples = engine.total_samples(program)
  local out = {}
  if total_samples > 0 then
    render_span(program, out, 1, 0, total_samples)
  end
  return out, total_samples
end

-- Mixes samples [start_index, start_index + count) into the 1-indexed `out`.
-- It adds rather than overwrites, so pass a fresh table per buffer.
function engine.render_range(program, out, start_index, count)
  if count <= 0 then
    return
  end
  local total_samples = engine.total_samples(program)
  if total_samples <= 0 then
    return
  end

  if program.loop then
    start_index = start_index % total_samples
    local base = 1
    while count > 0 do
      local span = total_samples - start_index
      if span > count then
        span = count
      end
      render_span(program, out, base, start_index, span)
      base = base + span
      count = count - span
      start_index = 0
    end
  else
    if start_index >= total_samples then
      return
    end
    if start_index + count > total_samples then
      count = total_samples - start_index
    end
    render_span(program, out, 1, start_index, count)
  end
end

-- NaN and inf (log(0), 1/0 in a score) become silence and overshoot is
-- clamped, so a broken orchestra produces a glitch instead of a full scale blast.
function engine.write_sound_data(sound_data, buffer, sample_count, first_sample)
  for i = 1, sample_count do
    local sample = buffer[i] or 0
    if sample ~= sample or sample == math.huge or sample == -math.huge then
      sample = 0
    elseif sample > 1 then
      sample = 1
    elseif sample < -1 then
      sample = -1
    end
    sound_data:setSample(first_sample + i - 1, sample)
  end
end

function engine.to_sound_data(buffer, sample_rate, sample_count)
  local sound_data = love.sound.newSoundData(sample_count, sample_rate, 16, 1)
  engine.write_sound_data(sound_data, buffer, sample_count, 0)
  return sound_data
end

return engine
