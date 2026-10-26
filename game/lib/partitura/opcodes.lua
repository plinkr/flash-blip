--[[
Functions an orchestra can call: { n = <argument count>, f = <function>, [rate = "a"] }.

Most are bare math functions on purpose: they run once per sample, so any
wrapper costs. NaN and inf results are silenced later, in write_sound_data.

Opcodes must stay pure, or rendering a slice would differ from the whole piece.
]]

local opcodes = {}

opcodes.abs = { n = 1, f = math.abs }
opcodes.ceil = { n = 1, f = math.ceil }
opcodes.cos = { n = 1, f = math.cos }
opcodes.exp = { n = 1, f = math.exp }
opcodes.floor = { n = 1, f = math.floor }
opcodes.log = { n = 1, f = math.log }
opcodes.max = { n = 2, f = math.max }
opcodes.min = { n = 2, f = math.min }
opcodes.pow = { n = 2, f = math.pow }
opcodes.sin = { n = 1, f = math.sin }
opcodes.sqrt = { n = 1, f = math.sqrt }
opcodes.tanh = { n = 1, f = math.tanh }

opcodes.int = {
  n = 1,
  f = function(x)
    if x >= 0 then
      return math.floor(x)
    end
    return -math.floor(-x)
  end,
}

opcodes.frac = {
  n = 1,
  f = function(x)
    return x - (x >= 0 and math.floor(x) or -math.floor(-x))
  end,
}

opcodes.limit = {
  n = 3,
  f = function(x, low, high)
    if x < low then
      return low
    end
    if x > high then
      return high
    end
    return x
  end,
}

-- MIDI note to Hz. Precomputed because it is called per sample.
local NOTE_HZ = {}
for pitch = 0, 127 do
  NOTE_HZ[pitch] = 440 * 2 ^ ((pitch - 69) / 12)
end

opcodes.cps = {
  n = 1,
  f = function(pitch)
    local hz = NOTE_HZ[pitch]
    if hz then
      return hz
    end
    return 440 * 2 ^ ((pitch - 69) / 12)
  end,
}

-- Bitwise ops on whole numbers in [0, 2^32), done with lookup tables because
-- love.js has no bit library. Bytebeat scores mostly use
-- 6 bit operands, so those get a single 64x64 lookup; wider values go a nibble
-- at a time.

local AND_SMALL, OR_SMALL, XOR_SMALL = {}, {}, {}
local AND_NIBBLE, OR_NIBBLE, XOR_NIBBLE = {}, {}, {}

for a = 0, 15 do
  for b = 0, 15 do
    local and_value, or_value, xor_value = 0, 0, 0
    for bit = 1, 4 do
      local mask = 2 ^ (bit - 1)
      local a_bit, b_bit = a % (mask * 2) >= mask, b % (mask * 2) >= mask
      if a_bit and b_bit then
        and_value = and_value + mask
      end
      if a_bit or b_bit then
        or_value = or_value + mask
      end
      if a_bit ~= b_bit then
        xor_value = xor_value + mask
      end
    end
    AND_NIBBLE[a + b * 16] = and_value
    OR_NIBBLE[a + b * 16] = or_value
    XOR_NIBBLE[a + b * 16] = xor_value
  end
end

for a = 0, 63 do
  for b = 0, 63 do
    local x, y = a, b
    local and_value, or_value, xor_value, bit = 0, 0, 0, 1
    for _ = 1, 6 do
      local a_bit, b_bit = x % 2, y % 2
      if a_bit == 1 and b_bit == 1 then
        and_value = and_value + bit
      end
      if a_bit == 1 or b_bit == 1 then
        or_value = or_value + bit
      end
      if a_bit ~= b_bit then
        xor_value = xor_value + bit
      end
      x, y, bit = (x - a_bit) * 0.5, (y - b_bit) * 0.5, bit * 2
    end
    AND_SMALL[a + b * 64] = and_value
    OR_SMALL[a + b * 64] = or_value
    XOR_SMALL[a + b * 64] = xor_value
  end
end

local MAX_BITS = 4294967295

-- Fractions are truncated, as bytebeat code expects. Out of range values,
-- including NaN and inf, map to 0: NaN survives `%` unchanged and would spin
-- bit_wide forever.
local function to_bits(x)
  if type(x) ~= "number" or x ~= x or x < 0 or x > MAX_BITS then
    return 0
  end
  if x % 1 == 0 then
    return x
  end
  return math.floor(x) % (MAX_BITS + 1)
end

local function bit_wide(nibble_table, a, b)
  a, b = to_bits(a), to_bits(b)
  local result, weight = 0, 1
  for _ = 1, 8 do
    if a == 0 and b == 0 then
      break
    end
    local a_low, b_low = math.floor(a) % 16, math.floor(b) % 16
    local value = nibble_table[a_low + b_low * 16]
    result = result + value * weight
    a, b, weight = (a - a_low) / 16, (b - b_low) / 16, weight * 16
  end
  return result
end

local function bit_binary(small_table, nibble_table)
  return function(a, b)
    if type(a) == "number" and type(b) == "number" and a >= 0 and a < 64 and b >= 0 and b < 64 then
      local value = small_table[a + b * 64]
      if value then
        return value
      end
    end
    return bit_wide(nibble_table, a, b)
  end
end

opcodes.bitand = { n = 2, f = bit_binary(AND_SMALL, AND_NIBBLE) }
opcodes.bitor = { n = 2, f = bit_binary(OR_SMALL, OR_NIBBLE) }
opcodes.bitxor = { n = 2, f = bit_binary(XOR_SMALL, XOR_NIBBLE) }
opcodes.bitnot = {
  n = 1,
  f = function(x)
    return MAX_BITS - to_bits(x)
  end,
}

local function as_string(x)
  if type(x) == "string" then
    return x
  end
  if type(x) == "number" then
    return tostring(x)
  end
  return ""
end

local function string_index(x)
  local index = math.floor(x)
  if index < 1 then
    return 1
  end
  return index
end

opcodes.strlen = {
  n = 1,
  f = function(s)
    return #as_string(s)
  end,
}
opcodes.strget = {
  n = 2,
  f = function(s, pos)
    s = as_string(s)
    local index = string_index(pos)
    if index > #s then
      return ""
    end
    return string.sub(s, index)
  end,
}
opcodes.strchar = {
  n = 2,
  f = function(s, pos)
    s = as_string(s)
    local index = string_index(pos)
    if index > #s then
      return 0
    end
    return string.byte(s, index)
  end,
}

-- The generated loop supplies tick() inline; this entry only marks it a-rate.
opcodes.tick = { n = 0, rate = "a" }

return opcodes
