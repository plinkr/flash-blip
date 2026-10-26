--[[
Parser for a small subset of Csound's orchestra (.orc) and score (.sco) syntax.

  header      sr = 32000        globals, only allowed before the first instr
              nchnls = 1
              0dbfs = 1

  instrument  instr 1           ; "instr 1, 2" also declares several
              i1 = p2 + 1
              aout oscili 0.5, 220
              out aout
              endin

  control     if p1 > 0 then    ; runtime (per sample) branching
                aout = 0
              else
                aout = 1
              endif

  score       i1 0 4 220        ; p1..pn: instrument, start, duration, args
              e                 ; end of score (optional)

Grammar of an expression, loosest binding first:
  ||  &&  == != < <= > >=  + -  * / %  ..  unary - !  ^  ( )
]]

local parser = {}

local HEADER_GLOBALS = { sr = true, nchnls = true, ["0dbfs"] = true }

local KEYWORDS = {
  instr = true,
  endin = true,
  ["if"] = true,
  ["then"] = true,
  ["else"] = true,
  ["elseif"] = true,
  ["endif"] = true,
  out = true,
}

local TWO_CHAR_OPS = {
  ["<="] = true, [">="] = true, ["=="] = true, ["!="] = true, ["&&"] = true, ["||"] = true, [".."] = true,
}
local ONE_CHAR_OPS = {
  ["+"] = true, ["-"] = true, ["*"] = true, ["/"] = true, ["%"] = true, ["^"] = true,
  ["<"] = true, [">"] = true, ["="] = true, ["!"] = true, ["("] = true, [")"] = true, [","] = true,
}

local COMPARISONS = { ["<"] = true, [">"] = true, ["<="] = true, [">="] = true, ["=="] = true, ["!="] = true }

local function tokenize(source, source_name)
  local tokens = {}
  local pos = 1
  local line = 1
  local len = #source

  local function fail(at_line, message)
    error(string.format("%s:%d: %s", source_name, at_line, message), 0)
  end

  local function push(kind, value, at_line)
    tokens[#tokens + 1] = { t = kind, v = value, line = at_line }
  end

  while pos <= len do
    local c = source:sub(pos, pos)

    if c == "\n" then
      push("nl", nil, line)
      line = line + 1
      pos = pos + 1
    elseif c == " " or c == "\t" or c == "\r" then
      pos = pos + 1
    elseif c == ";" or (c == "/" and source:sub(pos, pos + 1) == "//") then
      local stop = source:find("\n", pos, true)
      pos = stop or (len + 1)
    elseif c == "/" and source:sub(pos, pos + 1) == "/*" then
      local close = source:find("*/", pos + 2, true)
      if not close then
        fail(line, "unterminated block comment")
      end
      local _, count = source:sub(pos, close):gsub("\n", "")
      line = line + count
      pos = close + 2
    elseif c == '"' then
      local close = source:find('"', pos + 1, true)
      if not close then
        fail(line, "unterminated string")
      end
      push("str", source:sub(pos + 1, close - 1), line)
      line = line + select(2, source:sub(pos, close):gsub("\n", ""))
      pos = close + 1
    elseif source:sub(pos, pos + 4) == "0dbfs" then
      push("name", "0dbfs", line)
      pos = pos + 5
    elseif c:match("%d") or (c == "." and source:sub(pos + 1, pos + 1):match("%d")) then
      -- Lua patterns cannot anchor at an init position, so find from pos and
      -- check where the match started. The exponent is looked for separately
      -- because an optional group is not expressible in a Lua pattern.
      local first, last = source:find("%d*%.?%d+", pos)
      if first ~= pos then
        fail(line, "malformed number '" .. source:sub(pos, pos + 8) .. "'")
      end
      if source:sub(last + 1, last + 1) == "e" or source:sub(last + 1, last + 1) == "E" then
        local exponent_first, exponent_last = source:find("[-+]?%d+", last + 2)
        if exponent_first == last + 2 then
          last = exponent_last
        end
      end
      local consumed = last - pos + 1
      local number = tonumber(source:sub(pos, pos + consumed - 1))
      local next_char = source:sub(pos + consumed, pos + consumed)
      if not number or (next_char and next_char:match("[%w_.]")) then
        fail(line, "malformed number '" .. source:sub(pos, pos + 8) .. "'")
      end
      push("num", number, line)
      pos = pos + consumed
    elseif c:match("[%a_]") then
      local first, last = source:find("[%a_][%w_]*", pos)
      local word = source:sub(first, last)
      push("name", word, line)
      pos = pos + #word
    else
      local two = source:sub(pos, pos + 1)
      if TWO_CHAR_OPS[two] then
        push("op", two, line)
        pos = pos + 2
      elseif ONE_CHAR_OPS[c] then
        push("op", c, line)
        pos = pos + 1
      else
        fail(line, "unexpected character '" .. c .. "'")
      end
    end
  end

  push("eof", nil, line)
  return tokens
end

local Parser = {}
Parser.__index = Parser

local function new_parser(tokens, source_name)
  return setmetatable({ tokens = tokens, pos = 1, name = source_name }, Parser)
end

function Parser:fail(message, at_line)
  error(string.format("%s:%d: %s", self.name, at_line or self:peek().line, message), 0)
end

function Parser:peek()
  return self.tokens[self.pos]
end

function Parser:advance()
  local token = self.tokens[self.pos]
  self.pos = self.pos + 1
  return token
end

function Parser:skip_newlines()
  while self:peek().t == "nl" do
    self:advance()
  end
end

function Parser:at_end_of_line()
  local kind = self:peek().t
  return kind == "nl" or kind == "eof"
end

function Parser:expect_op(oper)
  local token = self:peek()
  if token.t ~= "op" or token.v ~= oper then
    self:fail("expected '" .. oper .. "'")
  end
  return self:advance()
end

function Parser:expect_keyword(word)
  local token = self:peek()
  if token.t ~= "name" or token.v ~= word then
    self:fail("expected '" .. word .. "'")
  end
  return self:advance()
end

function Parser:expect_number(what)
  local token = self:peek()
  if token.t ~= "num" then
    self:fail("expected a number for " .. what)
  end
  self:advance()
  return token.v
end

function Parser:parse_expression()
  return self:parse_or()
end

function Parser:parse_or()
  local left = self:parse_and()
  while self:peek().t == "op" and self:peek().v == "||" do
    self:advance()
    left = { op = "bin", oper = "||", left = left, right = self:parse_and(), line = left.line }
  end
  return left
end

function Parser:parse_and()
  local left = self:parse_comparison()
  while self:peek().t == "op" and self:peek().v == "&&" do
    self:advance()
    left = { op = "bin", oper = "&&", left = left, right = self:parse_comparison(), line = left.line }
  end
  return left
end

function Parser:parse_comparison()
  local left = self:parse_additive()
  while self:peek().t == "op" and COMPARISONS[self:peek().v] do
    local oper = self:advance().v
    left = { op = "bin", oper = oper, left = left, right = self:parse_additive(), line = left.line }
  end
  return left
end

function Parser:parse_additive()
  local left = self:parse_multiplicative()
  while self:peek().t == "op" and (self:peek().v == "+" or self:peek().v == "-") do
    local oper = self:advance().v
    left = { op = "bin", oper = oper, left = left, right = self:parse_multiplicative(), line = left.line }
  end
  return left
end

function Parser:parse_concat()
  local left = self:parse_unary()
  while self:peek().t == "op" and self:peek().v == ".." do
    self:advance()
    left = { op = "bin", oper = "..", left = left, right = self:parse_concat(), line = left.line }
  end
  return left
end

function Parser:parse_multiplicative()
  local left = self:parse_concat()
  while self:peek().t == "op" and (self:peek().v == "*" or self:peek().v == "/" or self:peek().v == "%") do
    local oper = self:advance().v
    left = { op = "bin", oper = oper, left = left, right = self:parse_concat(), line = left.line }
  end
  return left
end

function Parser:parse_unary()
  local token = self:peek()
  if token.t == "op" and (token.v == "-" or token.v == "!") then
    self:advance()
    return { op = "un", oper = token.v, operand = self:parse_unary(), line = token.line }
  end
  return self:parse_power()
end

function Parser:parse_power()
  local base = self:parse_atom()
  if self:peek().t == "op" and self:peek().v == "^" then
    self:advance()
    return { op = "bin", oper = "^", left = base, right = self:parse_unary(), line = base.line }
  end
  return base
end

function Parser:parse_arguments()
  self:expect_op("(")
  local args = {}
  if not (self:peek().t == "op" and self:peek().v == ")") then
    args[1] = self:parse_expression()
    while self:peek().t == "op" and self:peek().v == "," do
      self:advance()
      args[#args + 1] = self:parse_expression()
    end
  end
  self:expect_op(")")
  return args
end

function Parser:parse_atom()
  local token = self:advance()

  if token.t == "num" then
    return { op = "num", value = token.v, line = token.line }
  end

  if token.t == "str" then
    return { op = "str", value = token.v, line = token.line }
  end

  if token.t == "name" then
    if self:peek().t == "op" and self:peek().v == "(" then
      return { op = "call", name = token.v, args = self:parse_arguments(), line = token.line }
    end
    if KEYWORDS[token.v] then
      self:fail("'" .. token.v .. "' cannot be used as a value", token.line)
    end
    return { op = "var", name = token.v, line = token.line }
  end

  if token.t == "op" and token.v == "(" then
    local inner = self:parse_expression()
    self:expect_op(")")
    return inner
  end

  self:fail("unexpected '" .. (token.v or token.t) .. "' in an expression", token.line)
end

function Parser:parse_block(stop_words, expected)
  local body = {}
  while true do
    self:skip_newlines()
    local token = self:peek()
    if token.t == "eof" then
      self:fail("missing '" .. expected .. "'")
    end
    if token.t == "name" and stop_words[token.v] then
      return body
    end
    body[#body + 1] = self:parse_statement()
  end
end

function Parser:parse_statement()
  local token = self:peek()

  if token.t == "name" and token.v == "if" then
    return self:parse_if()
  end

  if token.t == "name" and token.v == "out" then
    return self:parse_out()
  end

  if token.t == "name" and not KEYWORDS[token.v] then
    self:advance()
    local expr
    if self:peek().t == "op" and self:peek().v == "=" then
      self:advance()
      expr = self:parse_expression()
    elseif self:peek().t == "op" and self:peek().v == "(" then
      expr = { op = "call", name = token.v, args = self:parse_arguments(), line = token.line }
    elseif self:peek().t == "name" and not KEYWORDS[self:peek().v] then
      -- csound also writes "aout oscili 0.5, 220", without an '=' or parens
      local call_token = self:advance()
      local args = {}
      if not self:at_end_of_line() then
        args[1] = self:parse_expression()
        while self:peek().t == "op" and self:peek().v == "," do
          self:advance()
          args[#args + 1] = self:parse_expression()
        end
      end
      expr = { op = "call", name = call_token.v, args = args, line = call_token.line }
    else
      self:fail("expected '=', or an opcode call, after '" .. token.v .. "'", token.line)
    end
    return { op = "assign", name = token.v, expr = expr, line = token.line }
  end

  if token.t == "name" and token.v == "instr" then
    self:fail("'instr' cannot be nested")
  end

  self:fail("expected a statement (assignment, 'out' or 'if')")
end

function Parser:parse_if()
  local token = self:expect_keyword("if")
  local branches = {}

  repeat
    local cond = self:parse_expression()
    self:expect_keyword("then")
    local stop_words = { ["else"] = true, ["elseif"] = true, ["endif"] = true }
    branches[#branches + 1] = { cond = cond, body = self:parse_block(stop_words, "endif") }
    if self:peek().t == "name" and self:peek().v == "elseif" then
      self:advance()
    else
      break
    end
  until false

  local else_body
  if self:peek().t == "name" and self:peek().v == "else" then
    self:advance()
    else_body = self:parse_block({ ["endif"] = true }, "endif")
  end

  self:expect_keyword("endif")
  return { op = "if", branches = branches, else_body = else_body, line = token.line }
end

function Parser:parse_out()
  local token = self:expect_keyword("out")
  local exprs = { self:parse_expression() }
  while self:peek().t == "op" and self:peek().v == "," do
    self:advance()
    exprs[#exprs + 1] = self:parse_expression()
  end
  return { op = "out", exprs = exprs, line = token.line }
end

function Parser:parse_instrument_number()
  local numbers = {}
  while true do
    local token = self:peek()
    if token.t ~= "num" then
      self:fail("expected an instrument number after 'instr'")
    end
    self:advance()
    if token.v < 1 or token.v % 1 ~= 0 then
      self:fail("instrument numbers start at 1 and must be whole", token.line)
    end
    numbers[#numbers + 1] = token.v
    if self:peek().t == "op" and self:peek().v == "," then
      self:advance()
    else
      return numbers
    end
  end
end

function Parser:parse_instrument()
  local token = self:expect_keyword("instr")
  self.seen_instr = true
  local numbers = self:parse_instrument_number()
  local body = self:parse_block({ endin = true }, "endin")
  self:expect_keyword("endin")

  for _, number in ipairs(numbers) do
    if self.instruments[number] then
      self:fail("instrument " .. number .. " is declared twice", token.line)
    end
    self.instruments[number] = { number = number, body = body, line = token.line }
  end
end

-- Returns true when the line was consumed as a score event.
function Parser:parse_score_event()
  local token = self:peek()
  if token.t ~= "name" then
    return false
  end

  local letter = token.v:match("^([%a])(%d*)$")
  if not letter then
    return false
  end

  if letter == "i" then
    local number = tonumber(token.v:match("%d+"))
    if not number then
      self:fail("a score note needs a number, like 'i1 0 4'", token.line)
    end
    self:advance()
    local event = { op = "note", instr = number, p = {}, line = token.line }
    while not self:at_end_of_line() do
      event.p[#event.p + 1] = self:parse_expression()
    end
    if #event.p < 2 then
      self:fail("a score note needs at least a start and a duration (p2, p3)", token.line)
    end
    self.score[#self.score + 1] = event
    return true
  end

  if letter == "e" and token.v:match("^e%d*$") then
    self:advance()
    self.score[#self.score + 1] = { op = "end", line = token.line }
    return true
  end

  self:fail("score letter '" .. token.v .. "' is not supported: only 'i' notes and 'e' are", token.line)
end

function Parser:parse_orchestra()
  while true do
    self:skip_newlines()
    local token = self:peek()
    if token.t == "eof" then
      return
    end

    if token.t == "name" and token.v == "instr" then
      self:parse_instrument()
    elseif not self:parse_score_event() then
      self:parse_header_assignment()
    end

    if not self:at_end_of_line() then
      self:fail("unexpected token after the end of the statement")
    end
    if self:peek().t == "nl" then
      self:advance()
    end
  end
end

function Parser:parse_header_assignment()
  local token = self:advance()
  if token.t ~= "name" or not HEADER_GLOBALS[token.v] then
    if token.t == "name" and KEYWORDS[token.v] then
      self:fail("'" .. token.v .. "' is only valid inside an instrument", token.line)
    end
    self:fail("only sr, nchnls and 0dbfs can be set at the top of the file", token.line)
  end
  if self.seen_instr then
    self:fail("'" .. token.v .. "' must be set before the first 'instr'", token.line)
  end
  self:expect_op("=")
  self.header[token.v] = self:expect_number("'" .. token.v .. "'")
end

function Parser:parse_score()
  while true do
    self:skip_newlines()
    local token = self:peek()
    if token.t == "eof" then
      return
    end
    if not self:parse_score_event() then
      self:fail("only score notes ('i1 0 4') and 'e' are allowed in a score file", token.line)
    end
    if self:peek().t == "nl" then
      self:advance()
    end
  end
end

-- Score lines may also live in the orchestra; those come first, then the score
-- file's. Raises a "file:line: message" error when the source is malformed.
function parser.parse(orchestra_source, score_source, orchestra_name, score_name)
  local result = {
    header = { sr = 32000, nchnls = 1, ["0dbfs"] = 1 },
    instruments = {},
    score = {},
  }

  local name = orchestra_name or "orchestra"
  local first = new_parser(tokenize(orchestra_source or "", name), name)
  first.header, first.instruments, first.score = result.header, result.instruments, result.score
  first:parse_orchestra()

  if score_source and score_source:match("%S") then
    local second = new_parser(tokenize(score_source, score_name or "score"), score_name or "score")
    second.score = result.score
    second:parse_score()
  end

  return result
end

return parser
