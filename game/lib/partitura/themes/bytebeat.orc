; Everything derives from tick(), the global sample counter, so the web build
; can render this decimated (tick step 4, 32 kHz -> 8 kHz) without changes.
; Looping comes from the engine wrapping at the end of the score.

sr = 32000
nchnls = 1
0dbfs = 1

instr 1
  it = tick()

  ; Percussion: 3000/y flips between even and odd every few samples while y
  ; counts down from 16384, which is a buzzy click train rather than a drum.
  y = it % 16384
  drum = 0
  if (y != 0) then
    drum = (floor(3000 / y) % 2) * 35
  endif

  ; Bass: a 7 bit sawtooth whose rate changes per 65536 sample window,
  ; multiplied against the percussion counter.
  window = floor(it / 65536) % 4
  mult = strchar("6689", window + 1) - 48
  x = floor(it * mult / 24) % 128
  bass = x * y / 40000

  ; Lead: one xor and two ors over six bits is what turns noise into a tune.
  t8 = floor(it / 256)
  t10 = floor(it / 1024)
  low8 = t8 % 64
  low10 = t10 % 64
  low14 = floor(it / 16384) % 64
  lowx = x % 64
  lead = bitor(bitor(bitxor(low8, low10), low14), lowx)

  ; Melody: one step per 1024 samples. A character code is a semitone offset
  ; and a space is a rest; trailing rests pad the pattern to the 32 steps of
  ; one loop.
  pattern1 = "0 0     7 7     037:<<          "
  step1 = t10 % 32 + 1
  note1 = strchar(pattern1, step1)
  if (note1 == 32) then
    part1 = 0
  else
    part1 = (it % 32) * pow(2, note1 / 12 - 6)
  endif

  ; Faster figure, only in the second half of every 4096 samples.
  step2 = t8 % 3 + 1
  note2 = strchar("037", step2)
  if (floor(it / 4096) % 2 == 1) then
    part2 = (it % 32) * pow(2, note2 / 12 - 4) * ((4096 - (it % 4096)) / 4096)
  else
    part2 = 0
  endif

  raw = (drum + bass + lead) + (part1 + part2)
  out (raw / 128 - 1) * p4
endin
