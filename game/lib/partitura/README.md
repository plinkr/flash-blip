# Partitura

The game music is written as small text scores in a Csound-like syntax and
rendered by this engine while the game runs. To change the music, edit a
`.orc`/`.sco` pair in `themes/`; no Lua changes needed.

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
| `thread_render.lua` | `love.thread` body that renders chunks of a piece from a shared queue. |
| `themes.lua` | The pool of pieces, their level order and the rotation turn lengths. |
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
  `aout limit x, 0, 1`. Unknown opcodes, wrong argument counts, undefined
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

### Native

A piece is rendered once into a `SoundData` and looped as a static source, so
playing it costs nothing.

* Rendering runs on worker threads (`thread_render.lua`), never on the main
  thread, where compiling a piece alone would stall a frame. The first worker
  compiles the piece, allocates the `SoundData` and queues it in 32768-sample
  chunks; every worker takes chunks from that queue.
* A piece the game is waiting for gets up to six workers. A piece prefetched in
  the background gets one, because a second busy thread makes frames late on a
  two core machine. Asking for a piece that is being prefetched adds workers to
  its queue instead of starting over.
* Each piece gets fresh threads. A Lua state that renders piece after piece is
  1.5 to 4 times slower, because traces from earlier pieces get in the way of
  the JIT.
* Rendered pieces stay in a cache capped at 32 MiB, least recently used out
  first. The whole pool is 25 MiB today, so nothing is evicted yet.
  `Music.stop()` empties the cache.

### Web (love.js)

Without a JIT a full render takes too long, so the piece is streamed in 64 ms
buffers at 8 kHz and no audio is cached. `tick_step` keeps the same orchestra
at the same pitch at any output rate, and `loop` wraps the render.

The next piece is compiled and its first buffers rendered ahead of time, one
step per frame, so the change does not stall a frame. Only one piece is
prepared at a time.

### Changing pieces

While a piece plays, the game prepares the one it expects to need next:

* the piece hinted with `Music.prefetch`. The level selector hints the theme of
  the selected level, and the game hints the theme of the player's current
  level when it starts. A hint has to rest for 0.3 s before it is prepared, so
  scrolling through the levels does not start a render for each one;
* otherwise, the next piece of the rotation.

A piece that is ready starts in the frame it is asked for. One that is not
renders while the old piece keeps playing on native, and is compiled on the
spot on web, which can stall that frame. Either way the change crossfades over
0.6 s.

A missing or broken piece is printed and skipped; whatever was playing carries
on, and `Music.is_ready()` still turns true so the splash screen never hangs.
A piece that failed is not prefetched again, but asking for it retries.

## Theme pool

`themes.lua` lists the pieces in level order, wrapping after the last one. The
game starts on `themes.main` (`bytebeat`) until a level asks for its own piece.
Endless mode plays the main theme.

The piece asked for is the lead of a rotation, so a long level does not loop a
single piece. The lead plays for `lead_seconds` (2 minutes), then every other
piece takes a `guest_seconds` turn (1 minute) in pool order, and the lead comes
back. Asking for the lead already in rotation is a no-op, so re-entering a
level does not restart its music.

To hear the changes without waiting, run the game with `--debug` and press `n`
to end the current turn.

To add a piece, put the two files in `themes/` and append its name to
`themes.lua`. Inserting it earlier changes the piece of every later level.

## Checking it

```
cd game && luajit -e 'require("lib.partitura.test_partitura")()'
```

The key check renders `bytebeat.orc` and compares it sample by sample with the
formula the game used to hardcode, so any edit that changes a sample fails.
It also checks:

* every piece in the pool: audible, in range, no click at the loop point, web
  render in range, and its chunks rendered out of order equal to a full render;
* that the small buffers web streams match a full render;
* the level order and the rotation of every lead;
* that malformed sources give a readable error.

It runs under plain LuaJIT, without LOVE, in about a minute.

## Keeping it fast

These are what make rendering cheap, and each one is easy to break by accident:

* instruments are compiled to Lua source, never interpreted per sample;
* constant expressions and constant opcode calls are folded at compile time,
  and every variable becomes a Lua local rather than a table lookup;
* bitwise opcodes use lookup tables, with a single 64x64 table for the 6 bit
  operands bytebeat scores mostly use.

Opcodes must stay pure. That is what makes any slice of a piece render the same
as the whole, which both the threaded native render and web streaming rely on.
