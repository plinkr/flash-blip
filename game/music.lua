--[[
Background music, played from the .orc/.sco pieces in lib/partitura/themes.

Native builds render the whole piece up front, split across threads, and loop
it as a static source, so playback is free afterwards. Web has no JIT, so a full
render would take too long: there the piece is streamed in small buffers at
8 kHz instead.

A broken piece is printed and skipped, never fatal: whatever was playing keeps
playing and is_ready() still turns true, so the splash screen cannot hang.
]]

local Music = {}
local Settings = require("settings")
local engine = require("lib.partitura.engine")
local themes = require("lib.partitura.themes")

local THREAD_PATH = "lib/partitura/thread_render.lua"
local CHANNEL_NAME = "partitura_music"
local CANCEL_CHANNEL_NAME = "partitura_music_gen"

local NATIVE_RATE = 32000
local WEB_RATE = 8000
local WEB_TICK_STEP = NATIVE_RATE / WEB_RATE

-- 16 buffers of 64 ms is about one second of slack, enough to ride out a slow
-- frame. Filling more up front would stall the first web frames.
local BUFFER_SECONDS = 0.064
local WEB_BUFFER_COUNT = 16
local WEB_INITIAL_BUFFERS = 4
local WEB_BUFFERS_PER_FRAME = 1

-- A thread is only worth starting if it gets a decent chunk of work.
local MAX_RENDER_THREADS = 6
local MIN_SAMPLES_PER_THREAD = 131072

local CROSSFADE_SECONDS = 0.6

-- Audible sources, newest last. Each keeps its own gain so a crossfade can
-- move them independently of the user volume.
local voices = {}
local active_voice
local fade
local queue_source
local program
local render_threads = {}
local render_sound_data
local render_error
local render_generation = 0
local current_theme
local pending_slices = {}
local is_rendering = false
local position = 0
local is_ready = false
local is_muted = not Settings.IS_MUSIC_ENABLED

local function current_volume()
  return is_muted and 0 or Settings.IS_MUSIC_VOLUME
end

local function apply_voice_volumes()
  local volume = current_volume()
  for _, voice in ipairs(voices) do
    voice.source:setVolume(volume * voice.gain)
  end
end

local function add_voice(new_source, loops)
  local voice = { source = new_source, gain = 0 }
  local crossfading = active_voice ~= nil and CROSSFADE_SECONDS > 0

  if crossfading then
    for _, existing in ipairs(voices) do
      existing.gain_from = existing.gain
    end
    fade = { elapsed = 0 }
  else
    voice.gain = 1
  end

  if loops then
    new_source:setLooping(true)
  end
  voices[#voices + 1] = voice
  active_voice = voice
  new_source:play()
  apply_voice_volumes()
end

local function update_fade(dt)
  if not fade then
    return
  end

  fade.elapsed = fade.elapsed + dt
  local progress = math.min(1, fade.elapsed / CROSSFADE_SECONDS)
  -- smoothstep: a linear ramp has an audible kink at both ends
  local shape = progress * progress * (3 - 2 * progress)

  if active_voice then
    active_voice.gain = shape
  end
  local alive = {}
  for _, voice in ipairs(voices) do
    if voice == active_voice then
      alive[#alive + 1] = voice
    else
      voice.gain = (voice.gain_from or voice.gain) * (1 - shape)
      if voice.gain > 0.001 then
        alive[#alive + 1] = voice
      else
        voice.source:stop()
      end
    end
  end
  voices = alive
  apply_voice_volumes()
  if progress >= 1 then
    fade = nil
  end
end

local function stop_voices()
  for _, voice in ipairs(voices) do
    voice.source:stop()
  end
  voices = {}
  active_voice = nil
  fade = nil
end

-- Leaves the playing music alone so the next piece can crossfade over it.
-- Old threads are told to stop but not joined, since waiting would block the
-- main thread for the rest of their render. Their late messages are ignored by
-- generation, because the new render may reuse the same slice offsets.
local function cancel_render()
  render_generation = render_generation + 1
  love.thread.getChannel(CANCEL_CHANNEL_NAME):clear()
  love.thread.getChannel(CANCEL_CHANNEL_NAME):push(render_generation)
  render_threads = {}
  pending_slices = {}
  render_sound_data = nil
  render_error = nil
  is_rendering = false
  love.thread.getChannel(CHANNEL_NAME):clear()
  program = nil
  position = 0
end

local function load_music(orchestra_path, score_path)
  local orchestra = love.filesystem.read(orchestra_path)
  local score = love.filesystem.read(score_path)
  if not orchestra or not score then
    return nil, "could not read " .. tostring(orchestra and score_path or orchestra_path)
  end
  local names = { orchestra_name = orchestra_path, score_name = score_path }
  local ok, result = pcall(engine.load, orchestra, score, NATIVE_RATE, names)
  if not ok then
    return nil, tostring(result)
  end
  return result
end

local function queue_more_buffers(limit)
  local buffer_size = math.floor(WEB_RATE * BUFFER_SECONDS)
  local generated = 0
  while generated < limit and queue_source:getFreeBufferCount() > 0 do
    local samples = {}
    engine.render_range(program, samples, position, buffer_size)
    position = position + buffer_size
    queue_source:queue(engine.to_sound_data(samples, WEB_RATE, buffer_size))
    generated = generated + 1
  end
end

local function start_streaming()
  program.sample_rate = WEB_RATE
  program.tick_step = WEB_TICK_STEP
  program.loop = true

  queue_source = love.audio.newQueueableSource(WEB_RATE, 16, 1, WEB_BUFFER_COUNT)
  position = 0
  queue_more_buffers(WEB_INITIAL_BUFFERS)
  -- looping is done by the engine; a looping queue would replay stale buffers
  add_voice(queue_source, false)
  is_ready = true
end

local function split_piece(total_samples, threads)
  local slices = {}
  local first = 0
  for index = 1, threads do
    local last = index == threads and total_samples or math.floor(total_samples * index / threads)
    slices[#slices + 1] = { first = first, count = last - first }
    first = last
  end
  return slices
end

local function start_render_threads(orchestra_path, score_path)
  love.thread.getChannel(CHANNEL_NAME):clear()
  love.thread.getChannel(CANCEL_CHANNEL_NAME):clear()
  love.thread.getChannel(CANCEL_CHANNEL_NAME):push(render_generation)

  local total_samples = engine.total_samples(program)
  local threads = math.min(MAX_RENDER_THREADS, math.floor(total_samples / MIN_SAMPLES_PER_THREAD))
  threads = math.max(1, math.min(threads, love.system.getProcessorCount() or 1))

  pending_slices = {}
  render_error = nil

  -- newThread raises on a missing file and newSoundData on out of memory; the
  -- game should run without music rather than die on the splash screen
  local ok, failure = pcall(function()
    render_sound_data = love.sound.newSoundData(total_samples, NATIVE_RATE, 16, 1)
    for _, slice in ipairs(split_piece(total_samples, threads)) do
      local thread = love.thread.newThread(THREAD_PATH)
      thread:start(
        orchestra_path,
        score_path,
        NATIVE_RATE,
        CHANNEL_NAME,
        render_sound_data,
        slice.first,
        slice.count,
        render_generation,
        CANCEL_CHANNEL_NAME
      )
      render_threads[#render_threads + 1] = thread
      pending_slices[slice.first] = thread
    end
  end)

  if not ok then
    render_error = tostring(failure)
  end

  is_rendering = #render_threads > 0
  if not is_rendering then
    print(render_error or "no renderer could be started")
    render_sound_data = nil
    is_ready = true
  end
end

local function collect_render_messages()
  local channel = love.thread.getChannel(CHANNEL_NAME)
  while true do
    local message = channel:pop()
    if not message then
      break
    end
    -- a cancelled render can report the same slice offset as the live one
    if message.generation == render_generation then
      pending_slices[message.first] = nil
      if message.error and not render_error then
        render_error = message.error
      end
    end
  end

  -- A thread that crashed never reports, which would hang the splash screen.
  -- Drain the channel first: a thread that just finished may have pushed its
  -- result after the loop above ran.
  for first, thread in pairs(pending_slices) do
    if not thread:isRunning() then
      local thread_err = thread:getError()
      local message = channel:pop()
      while message do
        if message.generation == render_generation then
          pending_slices[message.first] = nil
          if message.error and not render_error then
            render_error = message.error
          end
        end
        message = channel:pop()
      end
      if pending_slices[first] then
        pending_slices[first] = nil
        if not render_error then
          render_error = thread_err or "the renderer stopped before finishing the music"
        end
      end
    end
  end
end

local function finish_rendered_piece()
  -- every slice has reported, so these threads are already exiting
  for _, thread in ipairs(render_threads) do
    thread:wait()
  end
  render_threads = {}
  pending_slices = {}
  is_rendering = false

  if render_error then
    print(render_error)
  elseif render_sound_data then
    add_voice(love.audio.newSource(render_sound_data, "static"), true)
  end
  render_sound_data = nil
  render_error = nil

  is_ready = true
end

-- With no argument it replays the current piece, falling back to the main
-- theme. Asking for the piece already playing is a no-op, otherwise it would
-- restart and crossfade over itself.
function Music.play(theme_name)
  local wanted = theme_name or current_theme or themes.main
  if wanted == current_theme and (is_rendering or active_voice ~= nil) then
    is_ready = true
    return
  end

  local orchestra_path, score_path = themes.paths(wanted)
  local loaded, failure = load_music(orchestra_path, score_path)
  if not loaded then
    print("Music: " .. failure)
    is_ready = true
    return
  end

  cancel_render()

  current_theme = wanted
  program = loaded

  if Settings.IS_WEB then
    start_streaming()
  else
    start_render_threads(orchestra_path, score_path)
  end
end

function Music.theme_for_level(level_id)
  return themes.for_level(level_id)
end

function Music.stop()
  cancel_render()
  stop_voices()
  queue_source = nil
  is_ready = false
end

function Music.toggle_mute(mute)
  is_muted = mute
  apply_voice_volumes()
end

function Music.set_volume(volume)
  volume = math.max(0, math.min(1, tonumber(volume) or 1.0))
  if volume < 0.005 then
    volume = 0
  end
  Settings.IS_MUSIC_VOLUME = volume
  apply_voice_volumes()
end

function Music.update(dt)
  if is_rendering then
    collect_render_messages()
    if next(pending_slices) == nil then
      finish_rendered_piece()
    end
  end

  if queue_source and program then
    queue_more_buffers(WEB_BUFFERS_PER_FRAME)
  end

  -- clamp so a long hitch does not skip the crossfade straight to its end
  update_fade(math.min(dt, 0.1))
end

function Music.is_ready()
  return is_ready
end

return Music
