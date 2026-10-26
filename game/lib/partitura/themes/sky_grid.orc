; sky_grid.orc - a port of an HTML5 bytebeat, about 90 s long.
;
; The source runs an 8000 Hz t-clock with t *= 5.6 * .78. At 32 kHz native
; that is 1.092 source units per sample; tick_step 4 on web gives back the
; original 4.368 per 8000 Hz sample.
;
; The source's big expression is one `v < 640 ? MAIN : OUTRO`, so m6/m7 are
; not an always-on layer, and its jump() term never sounds in this cycle
; (its t>>18 == 11 window has v >= 640).
;
; One cycle is 768 * 4096 source ticks (about 90.022 s). The edge ramp at the
; end is the only change, so the looped SoundData does not click.

sr = 32000
nchnls = 1
0dbfs = 1

instr 1
  it = tick()
  bt = it * 1.092

  block = floor(bt / 4096)
  v = block % 768
  section20 = floor(bt / 1048576)
  section19 = floor(bt / 524288)
  section17 = floor(bt / 131072)

  m = "5:=5:=5:<5:<5:<:16:18:161:168:68"
  m2 = ": "
  m3 = ": : 5 8 ::::: :<= < : 8 ::::::: "
  m4b = ":: 55 ::6666 6:<<<<<88AA66666   "
  m4 = ":: 55 ::6666 6:<==<<::AA66666   "
  m5 = "                        ?A? = < "
  m6 = ":51...55:::::::<===<<<8811111111"
  m7 = ": ::: ::: ::: ::6 666 666 666 66"

  raw = 0

  if (v < 640) then
    ; ---------------------------------------------------------------------
    ; Main branch: M(6,5,m,triangle) + shadow octave.
    ; ---------------------------------------------------------------------
    arp_char = strchar(m, block % 32 + 1)
    arp_voice = 0
    arp_shadow = 0
    if (arp_char > 32) then
      arp_freq = cps(69 + arp_char + 6 - 60) / 440
      arp_phase = (bt % 8192) / 0.78 * arp_freq
      arp_x = (arp_phase % 255) / 128 - 1
      arp_voice = abs(arp_x) * 3 * 0.3
      arp_shadow_freq = cps(69 + arp_char + 6 - 36) / 440
      arp_shadow_phase = (bt % 8192) / 0.78 * arp_shadow_freq
      arp_shadow_x = (arp_shadow_phase % 255) / 128 - 1
      arp_shadow = abs(arp_shadow_x) * 3 * 0.01
    endif
    raw = raw + arp_voice + arp_shadow

    ; ---------------------------------------------------------------------
    ; Bell: M(6,4) + M(9,4) + M(13,4), with the source long decay.
    ; ---------------------------------------------------------------------
    bell_char = strchar(m2, floor(bt / 65536) % 2 + 1)
    bell_voice = 0
    if (v >= 128) then
      if (bell_char > 32) then
        bell_f1 = cps(69 + bell_char + 6 - 48) / 440
        bell_f2 = cps(69 + bell_char + 9 - 48) / 440
        bell_f3 = cps(69 + bell_char + 13 - 48) / 440
        bell_p1 = (bt % 8192) / 0.78 * bell_f1
        bell_p2 = (bt % 8192) / 0.78 * bell_f2
        bell_p3 = (bt % 8192) / 0.78 * bell_f3
        bell_x1 = (bell_p1 % 255) / 128 - 1
        bell_x2 = (bell_p2 % 255) / 128 - 1
        bell_x3 = (bell_p3 % 255) / 128 - 1
        bell_env = 1 - (bt % 65535) / 65535
        bell_voice = (abs(bell_x1) * 3 + abs(bell_x2) * 3 + abs(bell_x3) * 3) * bell_env * 0.05
      endif
    endif
    raw = raw + bell_voice

    ; ---------------------------------------------------------------------
    ; First melody: M(6,4,m3, pulse/saw).
    ; ---------------------------------------------------------------------
    melody_char = strchar(m3, block % 32 + 1)
    melody_voice = 0
    if (v >= 196) then
      if (melody_char > 32) then
        melody_freq = cps(69 + melody_char + 6 - 48) / 440
        melody_phase = (bt % 8192) / 0.78 * melody_freq
        melody_pulse = bitand(floor(melody_phase), 128) / 64 - 1
        melody_saw = (melody_phase % 255) / 128 - 1
        melody_voice = melody_saw * 0.05
        if (section17 % 2 == 1) then
          melody_voice = melody_pulse * 0.05
        endif
      endif
    endif
    raw = raw + melody_voice

    ; ---------------------------------------------------------------------
    ; Drum / second-melody branch: v>255 && (v<448 || v>511), nested.
    ; ---------------------------------------------------------------------
    second_active = 0
    if (v > 255) then
      if (v < 448) then
        second_active = 1
      elseif (v > 511) then
        second_active = 1
      endif
    endif

    if (second_active == 1) then
      ; Bass drum: the source pattern is parseInt("01",2), so it fires on
      ; alternate 8192-tick steps.
      kick_gate = 0
      if (floor(bt / 8192) % 2 == 0) then
        kick_gate = 1
      endif
      kick_drop = 40 * pow(1 - (bt % 8192) / 8192, 10) - 80
      kick_pitch = (bt % 8192) * pow(2, kick_drop / 12 - 1)
      kick_voice = sin(3.141592653589793 * kick_pitch) * pow(1 - (bt % 8192) / 8192, 10) * kick_gate

      ; High tom. The source pattern is parseInt("1111010111010111",2) read
      ; with >>, i.e. LSB first, hence the reversed string.
      tom_char = strchar("1110101110101111", floor(bt / 4096) % 16 + 1) - 48
      tom_env = 0
      if (tom_char > 0) then
        tom_env = pow(1 - (bt % 4096) / 4096, 10)
      endif
      tom_drop = 65 * pow(1 - (bt % 4096) / 4096, 10) - 80
      tom_pitch = (bt % 4096) * pow(2, tom_drop / 12 - 1)
      tom_voice = sin(3.141592653589793 * tom_pitch) * tom_env * 0.3

      ; Second melody: interpolated m4/m4b, triangle + saw.
      m4_idx = floor(bt / 8192) % 32 + 1
      m4_char = strchar(m4, m4_idx)
      m4b_char = strchar(m4b, m4_idx)
      m4_r = (m4_char - m4b_char) * ((bt % 32768) / 32768) + m4b_char
      second_voice = 0
      if (m4_r >= 33) then
        m4_tri_freq = cps(69 + m4_r + 6 - 48) / 440
        m4_tri_phase = (bt % 32768) / 0.78 * m4_tri_freq
        m4_tri_x = (m4_tri_phase % 255) / 128 - 1
        m4_tri = abs(m4_tri_x) * 3 * 0.1
        m4_saw_freq = cps(69 + m4_r + 6 - 36) / 440
        m4_saw_phase = (bt % 32768) / 0.78 * m4_saw_freq
        m4_saw_x = (m4_saw_phase % 255) / 128 - 1
        m4_saw = m4_saw_x * 0.05
        second_voice = m4_tri + m4_saw
      endif

      ; The source plays m5 only on odd t>>17 and from v >= 320.
      fill_voice = 0
      if (v >= 320) then
        if (section17 % 2 == 1) then
          fill_char = strchar(m5, block % 32 + 1)
          if (fill_char > 32) then
            fill_freq = cps(69 + fill_char + 6 - 48) / 440
            fill_phase = (bt % 8192) / 0.78 * fill_freq
            fill_x = (fill_phase % 255) / 128 - 1
            fill_voice = abs(fill_x) * 3 * 0.2
          endif
        endif
      endif

      raw = raw + kick_voice + tom_voice + second_voice + fill_voice
    endif

  else
    ; ---------------------------------------------------------------------
    ; Outro: the false side of the source's v < 640 ?:.
    ; ---------------------------------------------------------------------

    ; M(6,4,m6,sine)
    m6_char = strchar(m6, floor(bt / 8192) % 32 + 1)
    m6_voice = 0
    if (m6_char > 32) then
      m6_freq = cps(69 + m6_char + 6 - 48) / 440
      m6_phase = (bt % 8192) / 0.78 * m6_freq
      m6_x = (m6_phase % 255) / 128 - 1
      m6_voice = sin(3.141592653589793 * m6_x) * 0.05
    endif

    ; M(6,5,m7,triangle) with the original short decay.
    m7_char = strchar(m7, block % 32 + 1)
    m7_voice = 0
    if (m7_char > 32) then
      m7_freq = cps(69 + m7_char + 6 - 60) / 440
      m7_phase = (bt % 8192) / 0.78 * m7_freq
      m7_x = (m7_phase % 255) / 128 - 1
      m7_env = 1 - (bt % 4096) / 4096
      m7_voice = abs(m7_x) * 3 * m7_env * 0.05
    endif

    distorted_voice = 0
    if (floor(bt / 32768) % 4 == 0) then
      distorted_counter = bitand(floor(sqrt(bt % 8192)) * 64, 255)
      distorted_voice = (distorted_counter / 127 - 1) / (floor(bt / 8192) % 4 + 1) * 0.15
    endif

    raw = m6_voice + m7_voice + distorted_voice
  endif

  ; -----------------------------------------------------------------------
  ; The source's hihat, snare and rKick sit outside the main/outro ternary,
  ; so they play under both branches except when t>>19 is 14 or 15.
  ; -----------------------------------------------------------------------
  drums_voice = 0
  if (section19 != 14) then
    if (section19 != 15) then
      ; Hihat: noise(1, hihate, 0x800, 11, 32, .1)
      hihate = "10001000100010001000100010001000"
      if (section20 == 2) then
        hihate = "0000101010001000000001010100010000"
      elseif (section20 == 3) then
        hihate = "10000000000010000000000000000000"
      elseif (section20 == 4) then
        hihate = "0"
      endif
      hi_digit = strchar(hihate, floor(bt / 2048) % 32 + 1) - 48
      hi_voice = 0
      if (hi_digit > 0) then
        hi_decay = 2048 * hi_digit
        hi_env = 1 - (bt % hi_decay) / hi_decay
        hi_x = floor(bt / 2)
        hi_rand = cos(hi_x * cos(hi_x))
        hi_voice = hi_rand * hi_env * 0.1
      endif

      ; Snare: noise(3, snaree, 0x1000, 13, 8, .2)
      snare_pattern = "00200020"
      if (section20 == 3) then
        snare_pattern = "00008880"
      elseif (section20 == 4) then
        snare_pattern = "00002000"
      elseif (section20 == 5) then
        snare_pattern = "00002000"
      endif
      snare_digit = strchar(snare_pattern, floor(bt / 8192) % 8 + 1) - 48
      snare_voice = 0
      if (snare_digit > 0) then
        snare_decay = 4096 * snare_digit
        snare_env = 1 - (bt % snare_decay) / snare_decay
        snare_x = floor(bt / 8)
        snare_rand = cos(snare_x * cos(snare_x))
        snare_voice = snare_rand * snare_env * 0.2
      endif

      ; rKick(9, basee, 0x1000, 13, basemod, .3)
      base_pattern = "20200200"
      if (section20 == 1) then
        base_pattern = "20202020"
      elseif (section20 == 2) then
        base_pattern = "20200200"
      elseif (section20 == 3) then
        base_pattern = "00000000"
      endif
      base_digit = strchar(base_pattern, floor(bt / 8192) % 8 + 1) - 48
      base_voice = 0
      if (base_digit > 0) then
        base_decay = 4096 * base_digit
        base_env = 1 - (bt % base_decay) / base_decay
        base_counter = bitand(floor(sqrt(bt % 8192)) * 64, 255)
        base_voice = (base_counter / 127 - 1) * base_env * 0.3
      endif

      drums_voice = hi_voice + snare_voice + base_voice
    endif
  endif
  raw = raw + drums_voice

  ; Headroom: the raw mix peaks at 2.72.
  raw = raw * 0.58

  ; 0.20 s edge ramps, measured in bt rather than output samples: on web the
  ; tick advances 4 per output sample, so a sample-based ramp would be wrong.
  ; 3145728 is one 768 * 4096 cycle in bt on every platform.
  edge_ticks = 6990
  edge_gain = 1
  if (bt < edge_ticks) then
    edge_gain = bt / edge_ticks
  endif
  if (bt > 3145728 - edge_ticks) then
    edge_gain = (3145728 - bt) / edge_ticks
  endif

  ; The mix still overshoots full scale on a few drum hits (peak about 1.58,
  ; under 0.1% of samples). Scaling the whole piece down to fit would cost
  ; about 4 dB of loudness, so only the top 0.2 is bent with a tanh knee:
  ; everything below 0.8 is untouched and nothing can reach 1.
  mix = raw * edge_gain * p4
  if (mix > 0.8) then mix = 0.8 + 0.2 * tanh((mix - 0.8) / 0.2) endif
  if (mix < -0.8) then mix = -0.8 - 0.2 * tanh((-mix - 0.8) / 0.2) endif
  out mix
endin
