# Partitura

The game music is written as small text scores in a Csound-like syntax and
rendered by this engine at load time. To change the music, edit a `.orc`/`.sco`
pair in `themes/`; no Lua changes needed.

```
themes/<name>.orc + .sco -> parser.lua -> engine.lua -> samples -> love.audio
                            (text to AST)  (AST to Lua source)
```

Each instrument is compiled into a Lua function instead of being interpreted,
so LuaJIT turns the per sample loop into plain machine arithmetic.

## Files

| File | Purpose |
|---|---|
| `parser.lua` | Parses `.orc` and `.sco`; errors come out as `file:line: message`. |
| `opcodes.lua` | Functions an orchestra can call, with fixed arity. |
| `engine.lua` | Decides what runs per note vs per sample, generates the Lua, renders. |
| `thread_render.lua` | `love.thread` body that renders one slice of a piece. |
| `themes.lua` | The pool of pieces and the order levels play them in. |
| `themes/` | The pieces, one `<name>.orc` and `<name>.sco` each. |
| `test_partitura.lua` | Self-check, see below. |

## The language

An orchestra declares instruments, a score says when they play. Score lines can
also go at the bottom of the orchestra.

```
sr = 32000                 ; sr, nchnls and 0dbfs, before the first instr
nchnls = 1
0dbfs = 1

instr 1                    ; "instr 1, 2" declares several at once
  it = tick()              ; the global sample counter
  aout = 0
  if (p4 > 0) then         ; if / elseif / else / endif, decided per sample
    aout = it % 32
  endif
  out aout * 0.2           ; mixed into the output
endin

i1 0 2 0.5                 ; p1 instrument, p2 start, p3 duration, p4 argument
e                          ; end of score (optional)
```

* One statement per line; expressions cannot span lines.
* Rates: anything that depends on `tick()` runs once per sample, everything
  else once per note. Once a variable is per sample, all of its assignments
  are, so statements keep the order you wrote them in.
* A top level `voice = 0` is re-applied every sample, as in Csound, so a later
  `voice = ...` inside an `if` means "zero unless this branch fires" instead of
  carrying the previous sample's value over.
* Variables must be assigned before use. `p1`..`pN` are the note's p-fields;
  `sr`, `nchnls`, `0dbfs` and `i` (piece length in output samples) are globals.
* Operators, loosest first: `|| && == != < <= > >= + - * / % .. - ! ^`.
  Comparisons and logic give 1 or 0. `..` joins strings, which is how a long
  pattern is written one bar per line. Comments are `;`, `//` and `/* */`.
* Opcodes are calls, `floor(x)`, or the Csound statement form
  `aout oscili 0.5, 220`. Unknown opcodes, wrong argument counts, undefined
  variables and a missing `endin` are reported when the piece loads, not
  halfway through playing it.
* Opcodes: `int floor ceil frac abs sqrt exp log pow tanh sin cos min max
  limit cps`, `bitand bitor bitxor bitnot`, `strlen strget strchar`, `tick`.
  `cps(69)` is 440 Hz. `strchar` returns 0 past the end of a string, so pad a
  pattern with spaces to the length of its loop.

Not implemented until something needs them: function tables (`f` lines), user
defined opcodes, k-rate, stereo, and any opcode with state between samples.

## Writing music

A pattern is a string with one character per sixteenth note:

```
  ; A..T = semitones above the base note, '.' holds, '-' rests
  imelody = "H.H.K.H.F.D.C.C." .. "D.H.K.P.O.M.M.M." ..
            "H.K.M.K.H.F.F.F." .. "D.H.F.D.C.A.A.A."
```

Drums usually use digits `1`-`9` as velocity. Voices are built from basic
shapes: square `(frac(phase) < 0.5) * 2 - 1`, triangle
`abs(frac(phase) - 0.5) * 4 - 1`, saw `frac(phase) * 2 - 1`, envelope
`exp(-age * decay)`, and noise as a hash of the sample counter.

## Playback

`game/music.lua` owns playback, volume and mute.

* Native: the piece is split across up to six threads that write into one
  shared `SoundData`, then it loops as a static source. Rendering happens once,
  during the splash screen, and costs nothing afterwards.
* Web (love.js): without a JIT a full render takes too long, so the piece is
  streamed in 64 ms buffers at 8 kHz. `tick_step` keeps the same orchestra at
  the same pitch at any output rate, and `loop` wraps the render.

Switching pieces crossfades over 0.6 s: the old piece keeps playing while the
new one renders. A missing or broken piece is printed and skipped; whatever was
playing carries on, and `Music.is_ready()` still turns true so the splash screen
never hangs.

## Theme pool

`themes.lua` lists the pieces in level order and wraps around after the last
one. The game starts on `themes.main` (`bytebeat`) until a level asks for
something else. Asking for the piece already playing is a no-op, so re-entering
a level does not restart its music.

To add a piece, put the two files in `themes/` and add its name to
`themes.lua`.

## Checking it

```
cd game && luajit -e 'require("self_check")()'
```

The key check renders `bytebeat.orc` and compares it sample by sample with the
formula the game used to hardcode, so any edit that changes a sample fails.
It also checks every piece in the pool (audible, in range, no click at the loop
point, web render in range), that sliced and chunked renders match a full one,
and that malformed sources give a readable error. It runs under plain LuaJIT,
without LOVE.

## Keeping it fast

These are what make rendering cheap, and each one is easy to break by accident:

* instruments are compiled to Lua source, never interpreted per sample;
* constant expressions and constant opcode calls are folded at compile time,
  and every variable becomes a Lua local rather than a table lookup;
* bitwise opcodes use lookup tables, with a single 64x64 table for the 6 bit
  operands bytebeat scores mostly use.

Opcodes must stay pure. That is what makes any slice of a piece render the same
as the whole, which both the threaded native render and web streaming rely on.
