--[[
Renders one slice of a piece into a SoundData shared with the other render
threads (native builds only, see music.lua).

  thread:start(orchestra_path, score_path, sample_rate, channel_name, sound_data,
    first, count, generation, cancel_channel_name)

Pushes { first, generation[, error] } when done. Each thread recompiles the
piece itself because compiled functions cannot cross a thread boundary.
]]

require("love.sound")

local engine = require("lib.partitura.engine")

local orchestra_path, score_path, sample_rate, channel_name, sound_data, first_sample, sample_count, generation, cancel_channel_name =
  ...
local channel = love.thread.getChannel(channel_name)
local cancel_channel = cancel_channel_name and love.thread.getChannel(cancel_channel_name)

-- small enough to notice a cancel quickly, large enough to keep overhead low
local CHUNK_SIZE = 32768

local function is_cancelled()
  if not cancel_channel then
    return false
  end
  local current = cancel_channel:peek()
  return current ~= nil and current ~= generation
end

local function report(message)
  channel:push({ first = first_sample, generation = generation, error = message })
end

local orchestra = love.filesystem.read(orchestra_path)
local score = love.filesystem.read(score_path)

if not orchestra or not score then
  report("could not read " .. tostring(orchestra_path) .. " or " .. tostring(score_path))
  return
end

local cancelled = false
local ok, failure = pcall(function()
  local program =
    engine.load(orchestra, score, sample_rate, { orchestra_name = orchestra_path, score_name = score_path })
  local rendered = 0
  while rendered < sample_count do
    if is_cancelled() then
      cancelled = true
      return
    end
    local chunk = math.min(CHUNK_SIZE, sample_count - rendered)
    local samples = {}
    engine.render_range(program, samples, first_sample + rendered, chunk)
    if is_cancelled() then
      cancelled = true
      return
    end
    engine.write_sound_data(sound_data, samples, chunk, first_sample + rendered)
    rendered = rendered + chunk
  end
end)

if cancelled then
  return
end

if ok then
  channel:push({ first = first_sample, generation = generation })
else
  report("could not render " .. tostring(orchestra_path) .. ": " .. tostring(failure))
end
