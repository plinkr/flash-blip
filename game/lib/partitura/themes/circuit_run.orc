; circuit_run.orc - the FLASH-BLIP stage 3 piece.
;
; A chiptune in A minor: 128 BPM, 16 bars, exactly 30 s, looped.
;
; Patterns hold one character per sixteenth note:
;
;   'A' .. 'T'   semitones above the voice's base note (A=0, B=1, ... T=19)
;   '.'          hold whatever the step before played
;   '-'          rest
;
; Drum patterns use digits: 1 to 9 is the velocity, anything else is silence.
; In the arpeggio row letters are chord tones (A root, B third, C fifth,
; D octave). The chord row has one letter per bar: A=Am, B=F, C=C, D=G.
;
;   bar  1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16
;   Am Am F  F  G  G  Am Am F  F  C  C  G  G  Am Am
;
; The lead enters at bar 7 after two bars of intro and four of groove, and
; ends on Am so the loop closes cleanly.

sr = 32000
nchnls = 1
0dbfs = 1

instr 1
  ; A sixteenth is 3750 samples at 32 kHz, a bar 60000, the loop 960000.
  it = tick()
  istep = floor(it / 3750)
  ibar = floor(istep / 16)
  istrike = istep % 16 + 1

  ichord = strchar("AABBDDAABBCCDDAA", ibar + 1) - 65
  iroot = 45
  ithird = 3
  if (ichord == 1) then
    iroot = 41
    ithird = 4
  elseif (ichord == 2) then
    iroot = 48
    ithird = 4
  elseif (ichord == 3) then
    iroot = 43
    ithird = 4
  endif

  ikick = strchar("9...9...9...9...", istrike) - 48
  isnare = strchar("....9.......9...", istrike) - 48
  ihat = strchar("8565856585658765", istrike) - 48
  ibass_char = strchar("AAHAMAHA", floor(istep / 2) % 8 + 1)
  ibass_note = ibass_char - 65

  ; Four bars per phrase.
  imelody = "-"
  if (ibar >= 6 && ibar < 10) then
    imelody = "H.H.K.H.F.D.C.C." .. "D.H.K.P.O.M.M.M." .. "H.K.M.K.H.F.F.F." .. "D.H.F.D.C.A.A.A."
  elseif (ibar >= 10 && ibar < 14) then
    imelody = "I.M.P.M.I.I.I.I." .. "K.O.R.O.K.K.K.K." .. "I.K.M.P.O.O.O.O." .. "M.K.I.H.F.D.D.D."
  elseif (ibar >= 14) then
    imelody = "H.H.K.H.F.D.C.C." .. "D.H.F.D.C.A.A.A."
  endif
  ilead_char = strchar(imelody, istrike) - 65

  akick = 0
  if (ikick > 0 && ibar >= 2) then
    akick_age = (it % 15000) / 32000
    akick_hz = 44 + 130 * exp(-akick_age * 30)
    akick = sin(6.283185307 * akick_hz * akick_age) * exp(-akick_age * 13) * (ikick / 9) * 0.55
  endif

  asnare = 0
  if (isnare > 0 && ibar >= 2) then
    asnare_age = (it % 15000) / 32000
    anoise = frac(sin(it * 12.9898 + 3.1) * 43758.5453) * 2 - 1
    asnare = (anoise * 0.75 + sin(6.283185307 * 187 * asnare_age) * 0.45) * exp(-asnare_age * 26) * (isnare / 9) * 0.2
  endif

  ahat = 0
  if (ihat > 0) then
    ahat_age = (it % 7500) / 32000
    ahiss = frac(sin(it * 45.233 + 7.7) * 43758.5453) * 2 - 1
    ahat_decay = 90
    if (ihat >= 7) then ahat_decay = 34 endif
    ahat = ahiss * exp(-ahat_age * ahat_decay) * (ihat / 9) * 0.07
  endif

  abass = 0
  if (ibass_note >= 0 && ibass_note <= 19) then
    abass_age = (it % 7500) / 32000
    abass_phase = frac(cps(iroot + ibass_note) * it / 32000)
    abass = (abass_phase < 0.5) * 2 - 1
    abass = abass * exp(-abass_age * 7) * 0.2
  endif

  iarp_tone = strchar("ABCDCBDABCDCBDAB", istrike) - 65
  iarp_offset = 0
  if (iarp_tone == 1) then
    iarp_offset = ithird
  elseif (iarp_tone == 2) then
    iarp_offset = 7
  elseif (iarp_tone == 3) then
    iarp_offset = 12
  endif
  aarp_age = (it % 3750) / 32000
  aarp_phase = frac(cps(iroot + iarp_offset) * it / 32000)
  aarp = (aarp_phase < 0.25) * 2 - 1
  aarp = aarp * exp(-aarp_age * 15) * 0.085

alead = 0
  if (ilead_char >= 65 && ilead_char <= 84 && ibar >= 6) then
    alead_age = (it % 7500) / 32000
    alead_vibrato = (abs(frac(it * 0.000172) - 0.5) * 4 - 1) * 0.006
    alead_hz = cps(57 + ilead_char - 65) * (1 + alead_vibrato)
    alead_phase = frac(alead_hz * it / 32000)
    alead = (alead_phase < 0.5) * 2 - 1
    alead = alead * exp(-alead_age * 2.6) * 0.155
  endif

  ; Pad ducks under the kick so the mix breathes.
  at = it / 32000
  apad_root = abs(frac(cps(iroot + 12) * at) - 0.5) * 4 - 1
  apad_third = abs(frac(cps(iroot + ithird + 12) * at) - 0.5) * 4 - 1
  apad_fifth = abs(frac(cps(iroot + 19) * at) - 0.5) * 4 - 1
  apad = (apad_root + apad_third + apad_fifth) * 0.03 * (1 - abs(akick) * 0.45)

  out (abass + aarp + alead + apad + akick + asnare + ahat) * p4
endin