# SnesCubicPlayer

A barebones SNES ROM that plays SPC700 music files on a light-grey screen.
The track list uses the two-tone font. The cursor row cycles through the colour
presets quickly. The playing row keeps the normal colours but blinks between
them and the backdrop colour, so it disappears into the background for half of
each cycle. A hand cursor sprite points at the cursor row.

Status: built and verified in headless Mesen only. Not yet tested on real
hardware or flashcarts.

## Controls

- Up / Down: move the cursor. Holding the button repeats the move slowly at
  first, then faster after about 1.5 s (90 frames).
- A: play the song under the cursor
- Hold X, then:
  - Left / Right: step the font fill / shadow colour through the presets
  - Up: step the backdrop colour through the presets

The presets are for testing. Preset 0 is the default (teal fill, black shadow,
light grey backdrop). Transparent stays transparent. The final palette is not
chosen yet.

Colour rule: the font colours must not equal the backdrop, or part of the title
would blend into the background. The colour steps skip any preset that clashes.
Two highlight effects are exceptions by design:

- Cursor row: `update_highlights` steps fill and shadow together through the
  presets every 4 frames, skipping any preset that clashes with the backdrop.
- Playing row: it shows its normal fill and shadow for 16 frames, then the
  backdrop colour for 16 frames. The backdrop colour makes it transparent.

When the cursor is on the playing row, the playing row's blink takes priority.

### Bottom rows

- Row 24 shows the compression mode of the playing song, or of the song being
  loaded. It is right-aligned, for example `EXOMIZER 52  RAW 13` (Exomizer
  blocks, then raw blocks).
- Row 25 is a load progress bar while a song is decoding, and fills left to
  right. Otherwise it shows the SPC700 RAM used by the playing song, for
  example `SPC RAM USED 51/64 KB`. The count is the number of nonzero bytes in
  the 64 KB RAM, taken from the SPC file before the driver hook is installed
  (the same definition as Inspect SPC), rounded to the nearest KB. The builder
  stores it in each record at offset `$014C`.

### Track switching (per-game driver hook)

Once a song is playing, the SPC700 is inside the song's own driver and no
longer returns to the boot ROM. Each builder-supported song is therefore
patched with a small hook: a trampoline in the driver's idle poll loop
(`tools/build_rom.py`, `HOOK_TRAMPOLINE`). When the 65816 writes the magic
byte `$A5` to `$2140`, the trampoline jumps back into the IPL, and the next
song uploads normally.

- A starts a different track when the current driver is hooked.
- Songs without a hook can be the last switch. After one of them plays,
  A is ignored until power-cycle.
- For Chrono Trigger, 89 of 92 songs are hookable. Songs 28, 30 and 66 (in
  sorted filename order) have no safe idle window and are one-shot.
- The driver hook is per game, not generic. It was located by scanning the
  driver's idle poll. The scan is in `Song.hookable` in `tools/build_rom.py`.

Loading is incremental. The Exomizer decode runs one block per frame while the
current song keeps playing. The final upload then blocks for about 1.3 s, and
button presses during that window can be lost. Measured switch latency for a
Chrono Trigger song is about 3.4 s of decode plus about 1.3 s of upload.

The song under the cursor is prefetched. While nothing else is loading, the
player decodes the cursor song into the staging buffer one block per frame.
Pressing A on a prefetched song only does the final upload. In a 4-song LZSS
test, a prefetched switch took 57 frames with no decoding, and an unprefetched
switch took about 300 frames. Moving the cursor to another song drops an
unfinished prefetch. Pressing A before a prefetch finishes uses the normal
decode.

Raw blocks decode faster but use more ROM. The default `--codec auto` picks the
smallest encoding per block, so it fits the most songs. Use `--codec none` to
trade ROM space for faster switching.

## Building

Requires Python 3.10+, 64tass, and (for the Exomizer codec) the `exomizer`
encoder. `build_rom.py` finds them on PATH, or takes them explicitly with
`--tass PATH` and `--exomizer PATH`. The SNES SPC Player Builder app passes
its bundled copies, so the app needs no separate install. The ROM itself
carries only the 65816 decruncher.

```
make test
make rom SPC_DIR=/path/to/spcs                  # HiROM, 4 MB
make rom SPC_DIR=/path/to/spcs MODE=exhirom     # ExHiROM, 8 MB
make mesen MESEN=/path/to/Mesen ROM=build/SnesCubicPlayer_HiROM.sfc
```

The builder skips files that are not valid SPC files and reports them.
`--fit-first` keeps the songs that fit and drops the rest.

ROM space: HiROM holds about 4 MB of data and ExHiROM about 8 MB. Each song
block is stored as zero, raw, LZSS, or Exomizer, whichever is smallest.

## Known limits

- Only hooked drivers can switch songs. See "Track switching" above.
- Chrono Trigger is the only game tested for switching. Other games need their
  own hook search.
- Hardware behaviour is untested. Mesen was the only emulator used.
- An earlier Mesen test run released a held D-pad for one frame mid-hold, so
  the cursor moved twice. The cause was not established. The current build
  passes `tests/mesen/switch_songs.lua`, and the hold probe shows a continuous
  cursor move under a long hold.
- Only ASCII text is drawn. Characters the font sheet lacks, such as `&` and `~`,
  become `?`. The curly quotes and `´` are in the sheet but cannot be reached
  from ASCII input.
- ExHiROM relies on the CPU seeing full 64 KB banks in `$00–$7D`. Mesen
  confirms this. Flashcarts and real hardware have not been checked.
- A WRAM-to-WRAM DMA path was removed because it is not reliable on real
  hardware. Decoders write straight to their destination.

## Credits and licences

- The 65816 Exomizer decruncher (`asm/exo_decrunch.s`) is a port of Magnus
  Lind's `exodec.c`, which is zlib licensed. The zlib notice stays in that file.
- The SPC snapshot restore and APU upload code (`asm/spc_transplant.s`) is
  adapted from sd2snes (`snes/spcplay.a65`, `snes/spc700.a65`) by Maximilian
  Rehkopf and contributors. The APU upload sequences originate with Shay Green
  (blargg). Check the upstream licence terms before distributing a binary. This
  project has not yet confirmed them.
- The font is the user's two-tone sheet, `assets/fonts/2tones4x7fonts.png`.
  `tools/dual_layer_font.py` loads it. The loader checks the layout and the
  two colours. The highlight effect (cursor cycle, playing blink) is a test
  and still needs the user's confirmation.
- The Exomizer encoder (`exomizer` 3.x) and 64tass are not shipped in this
  folder. The builder app bundles both. Only the decruncher is in the ROM.

No `.spc` or `.sfc` files are stored in this repository. Bring your own SPC dumps.
