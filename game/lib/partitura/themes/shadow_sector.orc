; 96 BPM, 20 bars = 50 seconds.
sr = 32000
nchnls = 1
0dbfs = 1

instr 1
  ; Sparse kick and ghost snare to keep the motion understated.
  it = tick()
  step = floor(it / 5000) % 16
  age = (it % 5000) / 32000
  kg = (step == 0) || (step == 10)
  kick = sin(6.2831853 * (48 + 98 * exp(-age * 17)) * age) * exp(-age * 14) * kg * 0.32
  n = frac(sin(it * 14.2 + 8.1) * 43758.5453) * 2 - 1
  sg = (step == 6) || (step == 14)
  sn = n * exp(-age * 42) * sg * 0.06
  out (kick + sn) * p4
endin

instr 2
  ; Minor ostinato: E, B, D, A, with long note gaps.
  it = tick()
  eighth = floor(it / 10000) % 8
  bar = floor(it / 80000) % 20
  root = 52
  if (bar % 5 == 2) then root = 50 endif
  if (bar % 5 == 4) then root = 45 endif
  off = strchar("AHAEAC--                        ", eighth + 1) - 65
  hz = cps(root + off)
  ph = frac(hz * it / 32000)
  saw = ph * 2 - 1
  gate = 1
  if (off < 0) then gate = 0 endif
  env = exp(-((it % 10000) / 32000) * 4)
  out (saw * env * gate * 0.11) * p4
endin

instr 3
  ; Suspended synth pad with slow harmonic movement.
  it = tick()
  t = it / 32000
  bar = floor(it / 80000) % 20
  idx = bar % 5
  root = 64
  if (idx == 1) then root = 67 endif
  if (idx == 2) then root = 62 endif
  if (idx == 3) then root = 69 endif
  if (idx == 4) then root = 60 endif
  s1 = sin(6.2831853 * cps(root) * t)
  s2 = sin(6.2831853 * cps(root + 7) * t)
  s3 = sin(6.2831853 * cps(root + 14) * t)
  lfo = sin(6.2831853 * t / 12.5) * 0.25 + 0.75
  out ((s1 + s2 * 0.65 + s3 * 0.35) * lfo * 0.018) * p4
endin

instr 4
  ; Whisper lead, lots of rests and narrow intervals.
  it = tick()
  step = floor(it / 5000) % 16 + 1
  bar = floor(it / 80000) % 20
  motif = "K.-M.H.-F.-D.F H.-I.M.-K.H.-D   "
  ch = strchar(motif, step + 16 * (bar % 2))
  lead = 0
  if (bar >= 5 && ch >= 65 && ch <= 84) then
    hz = cps(69 + ch - 65)
    ph = frac(hz * it / 32000)
    env = exp(-((it % 5000) / 32000) * 3.8)
    lead = ((ph < 0.5) * 2 - 1) * env * 0.055
  endif
  out (lead) * p4
endin

instr 5
  ; High glass accents on bar boundaries.
  it = tick()
  localstep = it % 80000
  hit = (localstep < 20)
  note = 88 + floor(it / 80000) % 5
  env = exp(-localstep / 4000)
  out (sin(6.2831853 * cps(note) * it / 32000) * env * hit * 0.06) * p4
endin
