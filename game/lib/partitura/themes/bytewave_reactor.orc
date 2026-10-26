; bytewave_reactor.orc - the FLASH-BLIP stage 2 piece.
;
; A port of an HTML5 bytebeat that was rendered at 44.1 kHz. The source's
; ASCII patterns, envelopes and counter oscillators are kept as algorithms
; rather than rewritten as notes, so the output follows the original formula.
;
; Only sections 0..3 are kept: the first 95.1089 s of the original.
;
; The body is too large for the JIT and runs interpreted, so every statement
; costs. Each voice keeps its cheap envelope math outside its branch, and the
; pow() phase and waveform run only while its activity flag is on.

sr = 32000
nchnls = 1
0dbfs = 1

instr 1
  ; 44100 / 32000: maps the 32 kHz game clock onto the source's 44.1 kHz t.
  bt = tick() * 1.378125
  bt = bt % 4194304

  section = floor(bt / 1048576)
  half_section = floor(bt / 524288) % 8
  quarter = floor(bt / 262144) % 16

  ; Short fades at both ends so the loop does not click. Not in the source.
  loop_gain = 1
  if (bt < 33075) then
    loop_gain = bt / 33075
  endif
  if (bt > 4084054) then
    loop_gain = (4194304 - bt) / 110250
  endif

  ; Most voices step on the same 8192-unit counter; computed once here.
  step8192 = floor(bt / 8192)
  step2 = step8192 % 2
  step8 = step8192 % 8
  step32 = step8192 % 32
  step64 = step8192 % 64

  melody1 = "ADCHAAAA"
  melody1_env = "88424444"

  bass1 = "AAAAYMAMAAAAYMAMAAAAYMAMAAAAYMAM====UM=M====UM=M????WM?M????WM?M"
  bass1_env = "88882222"

  bass2 = "AAAAAAAC====????"

  bell1 = "AACCDDAAAACCDDAAAACCDDAAAACCDDAAAAHHKKFFAAHHKKFFFFHHMMKKKPOKMM  "
  bell1_env = "3030303030303030303030303030303030303030303030303030303033333300"

  bell2 = "ACDF"
  bell2_env = "02202000"

  melody2 = "=< 5 CD "
  melody2_env = "22020220"

  jump1 = "####8888####8888####8888####8D#&"
  jump2 = "----DDDD----DDDD----DDDD----DQ&!"
  jump_env = "2"

  melody3 = "D5CD?5C5"
  melody3_env = "42224242"

  bass3 = "AA=?AAAA"
  bass3_env = "2"

  melody4 = "AAHDDDDC"
  melody4_env = "40"

  hi_pattern = "10001000100010001000100010001000"
  if (section == 2) then
    hi_pattern = "0000101010001000000001010100010000"
  elseif (section == 3) then
    hi_pattern = "10000000000010000000000000000000"
  endif

  snare_pattern = "00200020"
  if (section == 3) then
    snare_pattern = "00008880"
  endif

  ; Section 3 has no bass drum except a denser fill in its last quarter.
  base_pattern = "20200200"
  if (section == 1) then
    base_pattern = "20202020"
  elseif (section == 3) then
    base_pattern = "00000000"
  endif
  base_mod = 8
  if (section == 3) then
    if (quarter == 15) then
      base_pattern = "20000000200000002000200020202000"
      base_mod = 32
    endif
  endif

  ; Sections 4..7 never play here; their cases mirror the source.
  melody1_active = 1
  if (section == 3) then
    melody1_active = 0
  endif

  bass1_active = 0
  if (section == 0) then
    bass1_active = 1
  elseif (half_section == 5) then
    bass1_active = 1
  endif

  bass2_active = 1
  if (section == 3) then
    bass2_active = 0
  elseif (section == 6) then
    bass2_active = 0
  elseif (section == 7) then
    bass2_active = 0
  endif

  bell1_active = 0
  if (section == 1) then
    bell1_active = 1
  endif

  bell2_active = 0
  if (section == 2) then
    bell2_active = 1
  endif

  jump_active = 0
  if (quarter == 11) then
    jump_active = 1
  endif

  melody3_active = 0
  if (section == 3) then
    melody3_active = 1
  endif

  melody4_active = 0
  if (section == 3) then
    melody4_active = 1
  endif

  bass3_active = 0
  if (section == 3) then
    bass3_active = 1
  elseif (section == 4) then
    bass3_active = 1
  elseif (section == 5) then
    bass3_active = 1
  endif

  ; Melody 1: exact tri() construction from the source
  melody1_env_value = 0
  melody1_digit = strchar(melody1_env, step8 + 1) - 48
  melody1_decay = 4096 * melody1_digit
  if (melody1_digit == 9) then
    melody1_env_value = 0.4
  elseif (melody1_digit > 0) then
    melody1_env_value = 1 - (bt % melody1_decay) / melody1_decay
  endif
  if (melody1_active == 1) then
    melody1_phase = bt * pow(2, strchar(melody1, step8 + 1) / 12 - 10)
    voice_melody1 = (abs(melody1_phase % 4 - 2) - 1) * 0.18 * melody1_env_value
  else
    voice_melody1 = 0
  endif

  ; Bass 1: exact pulse() construction
  bass1_env_value = 0
  bass1_env_digit = strchar(bass1_env, step8 + 1) - 48
  bass1_decay = 4096 * bass1_env_digit
  if (bass1_env_digit == 9) then
    bass1_env_value = 0.4
  elseif (bass1_env_digit > 0) then
    bass1_env_value = 1 - (bt % bass1_decay) / bass1_decay
  endif
  if (bass1_active == 1) then
    bass1_phase = bt * pow(2, strchar(bass1, step64 + 1) / 12 - 7)
    voice_bass1 = bitand(floor(bass1_phase), 128) / 128 * 0.2 * bass1_env_value
  else
    voice_bass1 = 0
  endif

  ; Bass 2: exact saw() construction
  bass2_env_value = 0
  bass2_env_digit = 0
  if (section == 0) then
    bass2_env_digit = 9
  else
    bass2_env_digit = step2 * 2
  endif
  bass2_decay = 8192 * bass2_env_digit
  if (bass2_env_digit == 9) then
    bass2_env_value = 0.4
  elseif (bass2_env_digit > 0) then
    bass2_env_value = 1 - (bt % bass2_decay) / bass2_decay
  endif
  if (bass2_active == 1) then
    bass2_phase = bt * pow(2, strchar(bass2, floor(bt / 32768) % 16 + 1) / 12 - 6)
    voice_bass2 = (bass2_phase % 255 / 127 - 1) * 0.3 * bass2_env_value
  else
    voice_bass2 = 0
  endif

  ; Bell layer in section 1
  bell1_env_value = 0
  bell1_env_digit = strchar(bell1_env, step64 + 1) - 48
  bell1_decay = 768 * bell1_env_digit
  if (bell1_env_digit == 9) then
    bell1_env_value = 0.4
  elseif (bell1_env_digit > 0) then
    bell1_env_value = 1 - (bt % bell1_decay) / bell1_decay
  endif
  if (bell1_active == 1) then
    bell1_phase = bt * pow(2, strchar(bell1, step64 + 1) / 12 - 9)
    voice_bell1 = (abs(bell1_phase % 4 - 2) - 1) * 0.15 * bell1_env_value
  else
    voice_bell1 = 0
  endif

  ; Bell 2 and melody 2 in section 2
  bell2_env_value = 0
  bell2_env_digit = strchar(bell2_env, step8 + 1) - 48
  bell2_decay = 1024 * bell2_env_digit
  if (bell2_env_digit == 9) then
    bell2_env_value = 0.4
  elseif (bell2_env_digit > 0) then
    bell2_env_value = 1 - (bt % bell2_decay) / bell2_decay
  endif
  if (bell2_active == 1) then
    bell2_phase = bt * pow(2, strchar(bell2, floor(bt / 65536) % 4 + 1) / 12 - 9)
    voice_bell2 = (abs(bell2_phase % 4 - 2) - 1) * 0.15 * bell2_env_value
  else
    voice_bell2 = 0
  endif

  melody2_env_value = 0
  melody2_env_digit = strchar(melody2_env, step8 + 1) - 48
  melody2_decay = 4096 * melody2_env_digit
  if (melody2_env_digit == 9) then
    melody2_env_value = 0.4
  elseif (melody2_env_digit > 0) then
    melody2_env_value = 1 - (bt % melody2_decay) / melody2_decay
  endif
  if (bell2_active == 1) then
    melody2_phase = bt * pow(2, strchar(melody2, step8 + 1) / 12 - 13)
    voice_melody2 = (abs(melody2_phase % 4 - 2) - 1) * 0.1 * melody2_env_value
  else
    voice_melody2 = 0
  endif

  ; Jump effect: exactly the source's interpolated pitch sweep
  jump_env_value = 1 - (bt % 8192) / 8192
  if (jump_active == 1) then
    jump_a = strchar(jump1, step32 + 1)
    jump_b = strchar(jump2, step32 + 1)
    jump_mix = (jump_b - jump_a) * ((bt % 8192) / 8192) + jump_a
    jump_phase = (bt % 8192) * pow(2, jump_mix / 12 - 8)
    voice_jump = sin(jump_phase) * 0.2 * jump_env_value
  else
    voice_jump = 0
  endif

  ; Intermezzo: section 3
  melody3_env_value = 0
  melody3_env_digit = strchar(melody3_env, step8 + 1) - 48
  melody3_decay = 4096 * melody3_env_digit
  if (melody3_env_digit == 9) then
    melody3_env_value = 0.4
  elseif (melody3_env_digit > 0) then
    melody3_env_value = 1 - (bt % melody3_decay) / melody3_decay
  endif
  if (melody3_active == 1) then
    melody3_phase = bt * pow(2, strchar(melody3, step8 + 1) / 12 - 4)
    voice_melody3 = (melody3_phase % 255 / 127 - 1) * 0.08 * melody3_env_value
  else
    voice_melody3 = 0
  endif

  melody4_env_value = 0
  melody4_env_digit = strchar(melody4_env, step2 + 1) - 48
  melody4_decay = 4096 * melody4_env_digit
  if (melody4_env_digit == 9) then
    melody4_env_value = 0.4
  elseif (melody4_env_digit > 0) then
    melody4_env_value = 1 - (bt % melody4_decay) / melody4_decay
  endif
  if (melody4_active == 1) then
    melody4_phase = bt * pow(2, strchar(melody4, floor(bt / 65536) % 8 + 1) / 12 - 9)
    voice_melody4 = (abs(melody4_phase % 4 - 2) - 1) * 0.1 * melody4_env_value
  else
    voice_melody4 = 0
  endif

  bass3_env_value = 1 - (bt % 8192) / 8192
  if (bass3_active == 1) then
    bass3_phase = bt * pow(2, strchar(bass3, floor(bt / 131072) % 8 + 1) / 12 - 6)
    voice_bass3 = (bass3_phase % 255 / 127 - 1) * 0.15 * bass3_env_value
  else
    voice_bass3 = 0
  endif

  ; Hihat: rand(bt >> 1) * gain * envelope
  hi_digit = strchar(hi_pattern, floor(bt / 2048) % 32 + 1) - 48
  hi_env = 0
  hi_decay = 2048 * hi_digit
  if (hi_digit == 9) then
    hi_env = 0.4
  elseif (hi_digit > 0) then
    hi_env = 1 - (bt % hi_decay) / hi_decay
  endif
  hi_x = floor(bt / 2)
  voice_hi = cos(hi_x * cos(hi_x)) * 0.1 * hi_env

  ; Snare: rand(bt >> 3) * gain * envelope
  snare_digit = strchar(snare_pattern, step8 + 1) - 48
  snare_env = 0
  snare_decay = 4096 * snare_digit
  if (snare_digit == 9) then
    snare_env = 0.4
  elseif (snare_digit > 0) then
    snare_env = 1 - (bt % snare_decay) / snare_decay
  endif
  snare_x = floor(bt / 8)
  voice_snare = cos(snare_x * cos(snare_x)) * 0.2 * snare_env

  ; Bass drum: exact rkick() counter
  base_digit = strchar(base_pattern, step8192 % base_mod + 1) - 48
  base_env = 0
  base_decay = 4096 * base_digit
  if (base_digit == 9) then
    base_env = 0.4
  elseif (base_digit > 0) then
    base_env = 1 - (bt % base_decay) / base_decay
  endif
  kick_counter = floor(sqrt(bt % 8192)) * 64
  kick_counter = bitand(kick_counter, 255)
  voice_kick = (kick_counter / 127 - 1) * 0.3 * base_env

  ; Kept from the source; half_section is % 8, so this never mutes here.
  drums_active = 1
  if (half_section == 14) then
    drums_active = 0
  elseif (half_section == 15) then
    drums_active = 0
  endif

  raw = voice_melody1 + voice_bass1 + voice_bass2
  raw = raw + voice_bell1 + voice_bell2 + voice_melody2
  raw = raw + voice_jump + voice_melody3 + voice_melody4 + voice_bass3
  raw = raw + (voice_hi + voice_snare + voice_kick) * drums_active

  out raw * loop_gain * p4
endin
