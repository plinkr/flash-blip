--[[
Render worker for native builds, started by music.lua. A render is one job: a
queue of chunk offsets shared by every worker of that job.

  thread:start(orchestra_path, score_path, sample_rate, queue, results, stop, sound_data)

queue, results and stop are channels owned by the job.

The first worker is started without sound_data. It compiles the piece to size
it, allocates the SoundData, queues every chunk offset and pushes
{ sound_data, chunks } to results, so the main thread never compiles a piece.
Helpers, the workers started later, receive that SoundData and take chunks
from the same queue.

Every worker pushes { first } to results for each chunk it writes, or
{ error } once, and exits when the queue is empty or stop holds a value.

Each worker compiles the piece itself, because compiled functions cannot cross
a thread boundary. Threads are never reused: a Lua state that has already
rendered other pieces runs 1.5 to 4 times slower, because its old JIT traces
get in the way.
]]

require("love.sound")

local engine = require("lib.partitura.engine")

local orchestra_path, score_path, sample_rate, queue, results, stop, sound_data = ...

local function read(path)
  local text = love.filesystem.read(path)
  if not text then
    error("could not read " .. tostring(path), 0)
  end
  return text
end

local function load_program()
  local names = { orchestra_name = orchestra_path, score_name = score_path }
  return engine.load(read(orchestra_path), read(score_path), sample_rate, names)
end

local function queue_chunks(program)
  local total = engine.total_samples(program)
  if total <= 0 then
    error(tostring(score_path) .. ": the piece has no length, it needs at least one note", 0)
  end
  sound_data = love.sound.newSoundData(total, sample_rate, 16, 1)
  local chunks = 0
  for first = 0, total - 1, engine.CHUNK_SIZE do
    queue:push(first)
    chunks = chunks + 1
  end
  results:push({ sound_data = sound_data, chunks = chunks })
end

local function render_chunks(program)
  local total = sound_data:getSampleCount()
  while stop:peek() == nil do
    local first = queue:pop()
    if not first then
      return
    end
    local count = math.min(engine.CHUNK_SIZE, total - first)
    local samples = {}
    engine.render_range(program, samples, first, count)
    engine.write_sound_data(sound_data, samples, count, first)
    results:push({ first = first })
  end
end

local ok, failure = pcall(function()
  local program = load_program()
  if not sound_data then
    queue_chunks(program)
  end
  render_chunks(program)
end)

if not ok then
  results:push({ error = "could not render " .. tostring(orchestra_path) .. ": " .. tostring(failure) })
end
