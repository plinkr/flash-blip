--[[
Background music, played from the .orc/.sco pieces in lib/partitura/themes.

The piece asked for is the lead of a rotation: it plays its turn, then the rest
of the pool takes shorter turns and the lead comes back (see themes.rotation).

Native builds render a whole piece on background threads (thread_render.lua)
and loop it as a static source, so playback is free afterwards. Rendered
pieces stay in a memory cache. While one plays, the piece likely to be asked
for next renders on a single background thread: the hinted piece (see
Music.prefetch), else the next turn of the rotation. That makes most changes
instant. The main thread never compiles or renders a piece: compiling one
stalls a frame, up to 43 ms measured.

Web has no JIT, so a full render would take too long. There everything runs on
the main thread: the piece is streamed in small buffers at 8 kHz, and the next
piece is compiled and its first buffers rendered one step per frame.

A broken piece is printed and skipped, never fatal: whatever was playing keeps
playing and is_ready() still turns true, so the splash screen cannot hang.
]]

local Music = {}
local Settings = require("settings")
local engine = require("lib.partitura.engine")
local themes = require("lib.partitura.themes")

local THREAD_PATH = "lib/partitura/thread_render.lua"

local NATIVE_RATE = 32000
local WEB_RATE = 8000
local WEB_TICK_STEP = NATIVE_RATE / WEB_RATE

-- 16 buffers of 64 ms is about one second of slack, enough to ride out a slow
-- frame. Filling more up front would stall the first web frames.
local BUFFER_SECONDS = 0.064
local WEB_BUFFER_SAMPLES = math.floor(WEB_RATE * BUFFER_SECONDS)
local WEB_BUFFER_COUNT = 16
local WEB_INITIAL_BUFFERS = 4
local WEB_BUFFERS_PER_FRAME = 1

-- A helper thread is only worth starting if it gets a decent share of the
-- chunks. Only a piece someone is waiting for gets helpers: a second busy
-- thread makes frames late on a two core machine.
local MAX_RENDER_THREADS = 6
local CHUNKS_PER_THREAD = 4

-- The whole pool is about 25 MiB today, so this only bounds future growth.
local CACHE_MAX_BYTES = 32 * 1024 * 1024

-- The level selector hints on every frame; waiting until the selection rests
-- keeps scrolling through levels from starting a render per level.
local PREFETCH_DELAY_SECONDS = 0.3

local CROSSFADE_SECONDS = 0.6

-- Audible sources. Each keeps its own gain so a crossfade can move them
-- independently of the user volume.
local voices = {}
local active_voice
local fade
local lead_theme
local playing_theme
local rotation = {}
local rotation_index = 1
local piece_elapsed = 0
local hint
local hint_delay = 0
-- Pieces that failed: prefetch never retries them, or a broken piece would be
-- rendered again on every frame. An explicit request still retries.
local failed = {}
local is_ready = false
local is_muted = not Settings.IS_MUSIC_ENABLED

-- native: rendered pieces by name, and the single render in flight
local cache = {}
local cache_bytes = 0
local use_count = 0
local job

-- web: the stream, and the next piece prepared ahead of its turn
local queue_source
local program
local position = 0
local prepared

local function current_volume()
  return is_muted and 0 or Settings.IS_MUSIC_VOLUME
end

local function apply_voice_volumes()
  local volume = current_volume()
  for _, voice in ipairs(voices) do
    voice.source:setVolume(volume * voice.gain)
  end
end

local function find_voice(source)
  for _, voice in ipairs(voices) do
    if voice.source == source then
      return voice
    end
  end
  return nil
end

-- A cached source can be asked for again while it is still fading out: it
-- keeps its voice and ramps back up from where it is, instead of playing twice.
local function add_voice(new_source, loops)
  local voice = find_voice(new_source)
  if not voice then
    voice = { source = new_source, gain = 0 }
    voices[#voices + 1] = voice
  end

  if active_voice ~= nil and CROSSFADE_SECONDS > 0 then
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

  local alive = {}
  for _, voice in ipairs(voices) do
    local from = voice.gain_from or voice.gain
    if voice == active_voice then
      voice.gain = from + (1 - from) * shape
      alive[#alive + 1] = voice
    else
      voice.gain = from * (1 - shape)
      if voice.gain > 0.001 then
        alive[#alive + 1] = voice
      else
        -- stop() also rewinds a cached source for its next turn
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

local function rotation_next()
  if #rotation < 2 then
    return nil
  end
  return rotation[rotation_index % #rotation + 1]
end

-- The lead only changes once its piece plays: a piece that fails to render
-- leaves the previous lead and rotation in place.
local function begin_piece(name, as_lead)
  if as_lead then
    lead_theme = name
    rotation = themes.rotation(name)
    rotation_index = 1
  end
  playing_theme = name
  is_ready = true
end

-- Evicting any of these would bring back the wait the cache exists to remove,
-- or release a source that is still audible.
local function is_protected(name)
  if name == lead_theme or name == hint or name == rotation_next() then
    return true
  end
  return find_voice(cache[name].source) ~= nil
end

local function least_recently_used()
  local oldest
  for name, entry in pairs(cache) do
    if not is_protected(name) and (not oldest or entry.used < cache[oldest].used) then
      oldest = name
    end
  end
  return oldest
end

local function evict(name)
  local entry = cache[name]
  entry.source:release()
  cache_bytes = cache_bytes - entry.bytes
  cache[name] = nil
end

-- ponytail: when every cached piece is protected the new one is stored anyway,
-- so the cache can exceed the cap by the protected set (the voices, the lead,
-- the hint and the next turn: a handful of pieces). If that ever matters,
-- refuse to cache the new piece and stream it instead.
local function make_room(bytes)
  while cache_bytes + bytes > CACHE_MAX_BYTES do
    local name = least_recently_used()
    if not name then
      return
    end
    evict(name)
  end
end

local function release_cache()
  for name in pairs(cache) do
    evict(name)
  end
end

local function play_cached(name, as_lead)
  local entry = cache[name]
  use_count = use_count + 1
  entry.used = use_count
  add_voice(entry.source, true)
  begin_piece(name, as_lead)
end

-- Never joins the workers: that would block the main thread for the rest of
-- their chunk. They hold their own reference to the SoundData, so releasing
-- ours is safe.
local function cancel_job()
  if not job then
    return
  end
  job.stop:push(true)
  -- the first worker may have pushed the SoundData before it was read
  local message = job.results:pop()
  while message do
    if message.sound_data then
      message.sound_data:release()
    end
    message = job.results:pop()
  end
  if job.sound_data then
    job.sound_data:release()
  end
  job = nil
end

local function fail_job(message)
  print("Music: " .. tostring(message))
  failed[job.name] = true
  if job.is_foreground then
    is_ready = true
  end
  cancel_job()
end

-- newThread raises on a missing file; the game should run without music
-- rather than die on the splash screen
local function start_worker()
  local orchestra_path, score_path = themes.paths(job.name)
  local ok, failure = pcall(function()
    local thread = love.thread.newThread(THREAD_PATH)
    thread:start(orchestra_path, score_path, NATIVE_RATE, job.queue, job.results, job.stop, job.sound_data)
    job.threads[#job.threads + 1] = thread
  end)
  if not ok then
    fail_job(failure)
  end
  return ok
end

-- ponytail: one job slot, so asking for a piece other than the one rendering
-- throws away a half-rendered prefetch. If that wastes too much, keep a
-- paused background job aside and resume it after the foreground one.
local function start_job(name, is_foreground, as_lead)
  job = {
    name = name,
    is_foreground = is_foreground,
    as_lead = as_lead,
    queue = love.thread.newChannel(),
    results = love.thread.newChannel(),
    stop = love.thread.newChannel(),
    threads = {},
    done = 0,
  }
  start_worker()
end

local function read_results()
  local message = job.results:pop()
  while message do
    if message.error then
      return message.error
    end
    if message.sound_data then
      job.sound_data = message.sound_data
      job.chunks = message.chunks
    else
      job.done = job.done + 1
    end
    message = job.results:pop()
  end
  return nil
end

local function thread_error()
  for _, thread in ipairs(job.threads) do
    local failure = thread:getError()
    if failure then
      return failure
    end
  end
  return nil
end

local function has_running_thread()
  for _, thread in ipairs(job.threads) do
    if thread:isRunning() then
      return true
    end
  end
  return false
end

local function is_job_complete()
  return job.chunks ~= nil and job.done == job.chunks
end

-- Counts the chunks still to render, so a job promoted near its end does not
-- start helpers that would only find the queue empty.
local function wanted_threads()
  if not job.is_foreground then
    return 1
  end
  local cores = love.system.getProcessorCount() or 1
  local useful = math.max(1, math.floor((job.chunks - job.done) / CHUNKS_PER_THREAD))
  return math.min(MAX_RENDER_THREADS, cores, useful)
end

-- A promoted background job gets its helpers here, on the same queue, so it
-- carries on instead of starting over.
local function start_helpers()
  if not job.sound_data then
    return
  end
  while #job.threads < wanted_threads() do
    if not start_worker() then
      return
    end
  end
end

local function finish_job()
  local bytes = job.sound_data:getSize()
  make_room(bytes)
  local ok, source = pcall(love.audio.newSource, job.sound_data, "static")
  if not ok then
    fail_job(source)
    return
  end
  -- the source holds its own copy of the samples
  job.sound_data:release()

  local finished = job
  job = nil
  failed[finished.name] = nil
  cache[finished.name] = { source = source, bytes = bytes, used = 0 }
  cache_bytes = cache_bytes + bytes
  if finished.is_foreground then
    play_cached(finished.name, finished.as_lead)
  end
end

local function update_job()
  if not job then
    return
  end

  local failure = read_results() or thread_error()
  if failure then
    fail_job(failure)
    return
  end

  -- A thread that crashed never reports, which would hang the splash screen.
  -- Read again first: a worker that just exited may have pushed its last
  -- chunk after the read above.
  if not is_job_complete() and not has_running_thread() then
    failure = read_results()
    if failure or not is_job_complete() then
      fail_job(failure or "the renderer stopped before finishing the music")
      return
    end
  end

  if is_job_complete() then
    finish_job()
    return
  end
  start_helpers()
end

local function load_music(name)
  local orchestra_path, score_path = themes.paths(name)
  local orchestra = love.filesystem.read(orchestra_path)
  local score = love.filesystem.read(score_path)
  if not orchestra or not score then
    return nil, "could not read " .. tostring(orchestra and score_path or orchestra_path)
  end
  local names = { orchestra_name = orchestra_path, score_name = score_path }
  local ok, result = pcall(engine.load, orchestra, score, WEB_RATE, names)
  if not ok then
    return nil, tostring(result)
  end
  result.tick_step = WEB_TICK_STEP
  -- looping is done by the engine; a looping queue would replay stale buffers
  result.loop = true
  return result
end

local function render_buffer(piece, first)
  local samples = {}
  engine.render_range(piece, samples, first, WEB_BUFFER_SAMPLES)
  return engine.to_sound_data(samples, WEB_RATE, WEB_BUFFER_SAMPLES)
end

local function queue_more_buffers(limit)
  local generated = 0
  while generated < limit and queue_source:getFreeBufferCount() > 0 do
    queue_source:queue(render_buffer(program, position))
    position = position + WEB_BUFFER_SAMPLES
    generated = generated + 1
  end
  return generated
end

local function start_streaming(loaded, prepared_buffers)
  program = loaded
  queue_source = love.audio.newQueueableSource(WEB_RATE, 16, 1, WEB_BUFFER_COUNT)
  for _, buffer in ipairs(prepared_buffers) do
    queue_source:queue(buffer)
  end
  position = #prepared_buffers * WEB_BUFFER_SAMPLES
  queue_more_buffers(WEB_INITIAL_BUFFERS - #prepared_buffers)
  add_voice(queue_source, false)
end

local function take_prepared(name)
  if not prepared or prepared.name ~= name then
    return { buffers = {} }
  end
  local ready = prepared
  prepared = nil
  return ready
end

local function stream_piece(name, as_lead)
  local ready = take_prepared(name)
  if not ready.program then
    local loaded, failure = load_music(name)
    if not loaded then
      print("Music: " .. failure)
      failed[name] = true
      is_ready = true
      return
    end
    ready.program = loaded
  end
  start_streaming(ready.program, ready.buffers)
  begin_piece(name, as_lead)
end

-- One step per frame, so preparing never costs more than one compile or one
-- buffer in a frame.
local function step_preparation()
  if not prepared.program then
    local loaded, failure = load_music(prepared.name)
    if not loaded then
      print("Music: " .. failure)
      failed[prepared.name] = true
      prepared = nil
      return
    end
    prepared.program = loaded
    return
  end

  local buffers = prepared.buffers
  if #buffers < WEB_INITIAL_BUFFERS then
    buffers[#buffers + 1] = render_buffer(prepared.program, #buffers * WEB_BUFFER_SAMPLES)
  end
end

local function ask_native(name, as_lead)
  if cache[name] then
    -- a job still rendering must not take over from this piece when it ends
    if job then
      job.is_foreground = false
      job.as_lead = false
    end
    play_cached(name, as_lead)
    return
  end

  if job and job.name == name then
    job.is_foreground = true
    job.as_lead = job.as_lead or as_lead
    return
  end

  cancel_job()
  start_job(name, true, as_lead)
end

local function ask_for_piece(name, as_lead)
  -- Reset before asking: when the piece fails, the piece already playing gets
  -- this turn, rather than the rotation retrying on every frame.
  piece_elapsed = 0
  if Settings.IS_WEB then
    stream_piece(name, as_lead)
  else
    ask_native(name, as_lead)
  end
end

local function is_rendering_foreground()
  return job ~= nil and job.is_foreground
end

-- The turn clock waits while the next piece renders, so the render time is
-- not taken out of its turn.
-- ponytail: turns end on the clock, not on a bar line. If the cut sounds
-- wrong, end turns on a loop boundary.
local function update_rotation(dt)
  if is_rendering_foreground() or not active_voice or #rotation < 2 then
    return
  end

  piece_elapsed = piece_elapsed + dt
  local turn_seconds = rotation_index == 1 and themes.lead_seconds or themes.guest_seconds
  if piece_elapsed < turn_seconds then
    return
  end

  rotation_index = rotation_index % #rotation + 1
  ask_for_piece(rotation[rotation_index], false)
end

local function is_prefetch_candidate(name)
  return name ~= nil and not failed[name] and name ~= playing_theme and not cache[name]
end

-- Returns nothing while a hint settles, so the rotation's next piece does not
-- take the only render slot just before the hint is due.
local function prefetch_target()
  if hint and hint_delay > 0 then
    return nil
  end
  if is_prefetch_candidate(hint) then
    return hint
  end
  local upcoming = rotation_next()
  if is_prefetch_candidate(upcoming) then
    return upcoming
  end
  return nil
end

local function is_wanted_soon(name)
  return (name == hint and hint_delay <= 0) or name == rotation_next()
end

-- A prefetch never competes with a foreground render: that would make the
-- splash screen and every uncached change longer.
local function update_native_prefetch()
  if job and not job.is_foreground and not is_wanted_soon(job.name) then
    cancel_job()
  end
  if job or not active_voice then
    return
  end
  local target = prefetch_target()
  if target then
    start_job(target, false, false)
  end
end

-- ponytail: one prepared piece only. With a hint set the rotation's next piece
-- is not prepared, so that change still stalls a frame as before (10-32 ms).
-- If it matters, keep a second prepared slot.
local function update_web_prefetch()
  if not active_voice then
    return
  end
  local target = prefetch_target()
  if prepared and prepared.name ~= target then
    prepared = nil
  end
  if not target then
    return
  end
  prepared = prepared or { name = target, buffers = {} }
  step_preparation()
end

-- Plays theme_name as the lead of a new rotation. With no argument it replays
-- the current lead, or the main theme if there is none. Asking for the lead
-- already in rotation is a no-op, otherwise re-entering a level would restart
-- its music and crossfade over itself. The exception is another lead that is
-- still rendering: the latest request wins.
function Music.play(theme_name)
  local wanted = theme_name or lead_theme or themes.main
  hint = nil
  hint_delay = 0

  local is_switching_lead = job ~= nil and job.as_lead and job.name ~= wanted
  if wanted == lead_theme and (is_rendering_foreground() or active_voice ~= nil) and not is_switching_lead then
    is_ready = true
    return
  end
  ask_for_piece(wanted, true)
end

-- Hints that theme_name is likely to be asked for next, so it is prepared
-- ahead of time. The level selector calls this every frame, so it must stay
-- cheap and must not restart the wait while the selection rests.
function Music.prefetch(theme_name)
  if not theme_name or theme_name == hint then
    return
  end
  hint = theme_name
  hint_delay = PREFETCH_DELAY_SECONDS
end

-- Debug aid: ends the current turn on the next update.
function Music.skip_turn()
  piece_elapsed = math.huge
end

function Music.theme_for_level(level_id)
  return themes.for_level(level_id)
end

-- Keeps lead_theme: Shift+M stops and plays again and expects the same piece.
function Music.stop()
  cancel_job()
  stop_voices()
  release_cache()
  failed = {}
  hint = nil
  hint_delay = 0
  playing_theme = nil
  queue_source = nil
  program = nil
  prepared = nil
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
  hint_delay = math.max(0, hint_delay - dt)
  update_job()
  update_rotation(dt)

  local streamed = 0
  if queue_source and program then
    streamed = queue_more_buffers(WEB_BUFFERS_PER_FRAME)
  end

  if not Settings.IS_WEB then
    update_native_prefetch()
  elseif streamed == 0 then
    -- a frame that rendered a stream buffer has done its share of the work
    update_web_prefetch()
  end

  -- clamp so a long hitch does not skip the crossfade straight to its end
  update_fade(math.min(dt, 0.1))
end

function Music.is_ready()
  return is_ready
end

return Music
