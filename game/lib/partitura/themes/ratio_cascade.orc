; ratio_cascade.orc - a port of this html5bytebeat postfix formula at 8 kHz:
;
;   t 16 >> 4 % 1 + t 10 >> 5 % 2 + + t 12 >> 3 % - t * 3 / DUP
;   (t<<1)*[8/9,1,9/8,6/5,4/3,3/2,0][[0xd2d2c8,0xce4088,0xca32c8,0x8e4009]
;     [t>>14&3]>>(0x3dbe4688>>((t>>10&15)>9?18:t>>10&15)*3&7)*3&7]
;   DUP 9 + | t 4 >> & 19 + t 12 >> 127 % ^
;
; Everything before the first DUP stays on the stack unread, so it is dropped.
; Only the low 8 bits of the result are heard and + only carries upwards, so
; every value is reduced mod 256 before the bit ops.

sr = 32000
nchnls = 1
0dbfs = 1

instr 1
  ; the source runs at 8 kHz: one source tick per four game ticks
  bt = floor(tick() / 4)

  ; The nested hex lookups only depend on (t >> 10) & 63, so they are
  ; flattened into one ratio index per 1024 ticks.
  degree = strchar("0131556556444444" .. "0120446446333333" .. "0131336446222222" .. "1100444444333333", floor(bt / 1024) % 64 + 1) - 48
  ratio = 0
  if (degree == 0) then
    ratio = 8 / 9
  elseif (degree == 1) then
    ratio = 1
  elseif (degree == 2) then
    ratio = 9 / 8
  elseif (degree == 3) then
    ratio = 6 / 5
  elseif (degree == 4) then
    ratio = 4 / 3
  elseif (degree == 5) then
    ratio = 3 / 2
  endif

  y = floor(bt * 2 * ratio) % 256
  z = bitor(y, (y + 9) % 256)
  w = (bitand(z, floor(bt / 16) % 256) + 19) % 256
  raw = bitxor(w, floor(bt / 4096) % 127)

  out (raw / 128 - 1) * p4
endin
