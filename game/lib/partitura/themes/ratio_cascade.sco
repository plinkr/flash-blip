; Eight passes of the 65536 tick progression at the source's 8 kHz: 65.536 s.
; The (t >> 12) % 127 xor layer drifts against the progression and only lines
; up with it again after 1040 s, so the loop point resets it instead.
; p4 = output level

i1 0 65.536 0.2
e
