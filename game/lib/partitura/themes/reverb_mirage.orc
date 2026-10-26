; reverb_mirage.orc - a FLASH-BLIP theme built from a bytebeat's ideas
; (the "55545556" contour, XOR/AND rhythms, a near-tan oscillator) rather
; than its formula.
;
; 128 BPM, 16 bars, exactly 30 s: a sixteenth is 3750 samples at 32 kHz.

sr = 32000
nchnls = 1
0dbfs = 1

instr 1
  ; Chords, four bars each: Am - F - Dm - E.
  it = tick()
  istep = floor(it / 3750)
  ibar = floor(istep / 16)
  istrike = istep % 16 + 1
  ichord = strchar("ABCD", floor(ibar / 4) % 4 + 1) - 65

  iroot = 57 + (ichord == 1) * -4 + (ichord == 2) * -7 + (ichord == 3) * -5
  ithird = 3 + (ichord == 1) * 1 + (ichord == 3) * 1

  ; Lead contour: the source's 8-step "55545556" mapped onto A minor.
  isequence = strchar("55545556", floor(istep / 2) % 8 + 1) - 48
  ; The XOR adds a short answer phrase so the lead is not a plain 8-note loop.
  ianswer = bitxor(ibar % 4, floor(istep / 8) % 4)
  ilead_offset = (isequence == 4) * -2 + (isequence == 6) * 2 + (ianswer == 3) * 5

  aage = (it % 7500) / 32000
  alead_hz = cps(iroot + 12 + ilead_offset)
  aphase = frac(alead_hz * it / 32000)

  ; sin / (0.18 + |cos|) gives a tan-like shape without tan's poles.
  atan_like = sin(6.283185307 * aphase) / (0.18 + abs(cos(6.283185307 * aphase)))
  alead = tanh(atan_like * 0.48) * exp(-aage * 4.2)
  alead = alead * 0.20

  ; Clean sine under the distorted lead so its pitch stays readable.
  alead_support = sin(6.283185307 * alead_hz * it / 32000) * exp(-aage * 7.5) * 0.06

  ; Bass: the same 8-step digits pick root, fifth or octave.
  ibass_step = strchar("55545556", floor(istep / 2) % 8 + 1) - 48
  ibass_offset = (ibass_step == 4) * 7 + (ibass_step == 6) * 12

  abass_age = (it % 7500) / 32000
  abass_phase = frac(cps(iroot - 12 + ibass_offset) * it / 32000)
  abass = (abass_phase < 0.5) * 2 - 1
  abass = abass * exp(-abass_age * 5.5) * 0.16

  ; Sine sub keeps the lowest octave smooth on small speakers.
  asub = sin(6.283185307 * cps(iroot - 24 + ibass_offset) * it / 32000)
  asub = asub * exp(-abass_age * 4.0) * 0.045

  ; Arpeggio. XOR moves the muted step every bar so the pattern evolves
  ; while keeping the sixteenth pulse.
  iarp_index = bitand(istep, 7) + 1
  iarp_char = strchar("ACBDACBD", iarp_index) - 65
  iarp_offset = (iarp_char == 1) * ithird + (iarp_char == 2) * 7 + (iarp_char == 3) * 12

  igate = bitxor(bitand(istep, 3), ibar % 4)
  aarp_age = (it % 3750) / 32000
  aarp_phase = frac(cps(iroot + 24 + iarp_offset) * it / 32000)
  aarp = (aarp_phase < 0.22) * 2 - 1
  aarp = aarp * exp(-aarp_age * 16) * 0.045
  if (igate == 3) then
    aarp = 0
  endif

  ; Quiet metallic clicks; off-beat ones are cut further to keep it sparse.
  ipulse = bitand(istep + bitxor(ibar, floor(istep / 16)), 7)
  apulse_age = (it % 1875) / 32000
  apulse_noise = frac(sin(it * 31.917 + 19.7) * 43758.5453) * 2 - 1
  apulse_tone = sin(6.283185307 * (220 + 55 * ipulse) * apulse_age)
  apulse = (apulse_noise * 0.7 + apulse_tone * 0.3) * exp(-apulse_age * 58) * 0.024
  if (bitand(istep, 3) != 0) then
    apulse = apulse * 0.32
  endif

  ikick = (ibar >= 1) * (bitand(istep, 3) == 0) * 9

  akick_age = (it % 15000) / 32000
  akick_hz = 46 + 132 * exp(-akick_age * 28)
  akick = sin(6.283185307 * akick_hz * akick_age) * exp(-akick_age * 12) * (ikick / 9) * 0.23

  isnare = ((bitand(istep, 7) == 4) || (bitand(istep, 15) == 12)) * 1
  asnare_age = (it % 15000) / 32000
  asnare_noise = frac(sin(it * 17.131 + 91.1) * 43758.5453) * 2 - 1
  asnare_tone = sin(6.283185307 * 178 * asnare_age)
  asnare = (asnare_noise * 0.78 + asnare_tone * 0.35) * exp(-asnare_age * 30) * isnare * 0.075

  ihat = bitxor(bitand(istep, 7), ibar % 3)
  ahat_age = (it % 3750) / 32000
  ahat_noise = frac(sin(it * 43.791 + 5.3) * 43758.5453) * 2 - 1
  ihat_decay = 78 - (ihat == 0) * 34
  ahat = ahat_noise * exp(-ahat_age * ihat_decay) * 0.038

  ; The piece loops, so a real fade-in would be a hole in every loop. 96
  ; samples (3 ms) only lands the first sample on zero.
  aloop_in = min(1, it / 96)
  ; Headroom: the mix goes straight to int16 and theme changes crossfade it
  ; over another piece.
  amaster = 0.85

  out (alead + alead_support + abass + asub + aarp + apulse + akick + asnare + ahat) * p4 * aloop_in * amaster
endin

instr 2
  ; Pseudo-reverb. The engine has no delay lines, so the .sco starts several
  ; quiet delayed copies of this instrument to fake a room.
  lt = tick() - p2 * sr
  istep = floor(lt / 3750)
  ibar = floor(istep / 16)
  istrike = istep % 16 + 1
  ichord = strchar("ABCD", floor(ibar / 4) % 4 + 1) - 65

  iroot = 57 + (ichord == 1) * -4 + (ichord == 2) * -7 + (ichord == 3) * -5

  im = strchar("55545556", floor(istep / 2) % 8 + 1) - 48
  ioffset = (im == 4) * -2 + (im == 6) * 2

  age = (lt % 7500) / sr
  hz = cps(iroot + 24 + ioffset)
  phase = frac(hz * lt / sr)
  shimmer = abs(frac(phase) - 0.5) * 4 - 1
  shimmer2 = sin(6.283185307 * (hz * 1.005) * lt / sr)
  tail = exp(-age * 2.9)

  ; Fast-decaying noise grain hints at comb echoes without a stateful filter.
  grain = frac(sin(lt * 8.913 + 222.1) * 43758.5453) * 2 - 1
  grain = grain * exp(-age * 11.5) * 0.018

  out (shimmer * 0.026 + shimmer2 * 0.018) * tail * p4 + grain * p4
endin
