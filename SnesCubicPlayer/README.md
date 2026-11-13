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
patched with a small hook: a trampoline at the driver's idle poll read of
port 0 (`tools/spc_hook.py`). When the 65816 writes the magic
byte `$A5` to `$2140`, the trampoline jumps back into the IPL, and the next
song uploads normally.

- A starts a different track when the current driver is hooked.
- Songs without a hook can be the last switch. After one of them plays,
  A is ignored until power-cycle.
- A song is hookable only when its driver is in the verified table
  (`tools/hook_sites.json`, 202 entries). The table keys each verified read by
  the code bytes around it, so a song is hooked only when those bytes match a
  verified driver. Candidate reads come from `tools/spc_probe.c`, which runs the
  driver offline for six minutes of SPC time; that length is needed because the
  free RAM a driver leaves can change later in a song. About 12,400 of the
  34,917 songs have a candidate whose code matches a verified entry. That is an
  upper bound: the free-RAM test has not been run on every one of them yet.
- The trampoline is about 125 bytes. It can be split across several free RAM
  runs of at least 8 bytes, joined by `JMP`s, outside the echo buffer and the
  driver's code.
- `tools/hook_verify.py` checks candidate reads in Mesen (DSP exchange echo,
  then the IPL switch). Only the reads that pass are added to the table. A song
  Mesen cannot load is skipped, not counted as a failure. The check ends each
  run with `emu.stop`, which is safe only with Mesen's rewind feature turned off.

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

### Experimental BIOS boot screen

The experimental OCP player starts with a simulated BIOS POST in 512x224
non-interlaced mode. Memory counts from 0 to 128K, then three checks populate
dots and finish with OK, one line at a time. After a short pause it returns to
the player. Any controller button skips it. The displayed checks are
decorative, not hardware tests.
The supplied banner and EnergySC artwork appear behind the text. This does not
change the standard player.

The experimental player stays in true 512x224 mode with 64 columns of
8x8 text. Complementary BG1/BG2 tile pairs draw even and odd characters at
native width, without sprite stretching. The layout follows the second
mockup: a two-row teal `Snes SPC Player` band with `(C) 2026 PsychoSync`,
lowercase blue labels, a volume row of 16 CP437 block characters, ten visible
song rows beside ten playlist rows, CP437 line-drawing separators and two
panels of 29 shaded spectrum bars (the bars and their gradient are BG1 tiles
built by `tools/ocp_ui.py`). The OpenCubicPlayer font is converted into native
background tiles.

Controls: Up/Down select songs, with Up from the first song selecting volume;
Left/Right adjust volume while volume is selected (it also changes the live
DSP master volume of the playing song). Right enters the playlist and Left
returns to songs. Both lists scroll past ten entries. A starts the selected
item, Y adds a song to the playlist, and B removes the selected playlist item.
Holding Up/Down scrolls at a steady rate for three seconds and then
accelerates. X toggles shuffle; playback always advances automatically and
consumes unplayed playlist entries first, then falls back to the songs. L/R
skip to the next item using the active ordering. Select cycles the graphics
modes: text with the spectrum, text without it, and the CUBIC scene (see below),
then back. The `playing:` line scrolls the game, title and artist from the SPC
tags; `zip:` shows `LZSS`, `EXO` or `NONE`.

#### CUBIC scene

The scene is the first graphics mode. It is a Mode 7 floor with the CUBIC logo
and a spinning dice, in 256x224 because Mode 7 has no 512-pixel hi-res mode.
Song loading, auto-advance, fades and volume keep running in the scene, and
X, L/R and Select work as in the text screen.

The art is in `assets/graphics`: `cubic_floor_1024.png` (the two-colour floor),
`cubic_logo_192.png` (the logo, reduced to 15 colours), and `dice_spin/` (16
frames of 4bpp tiles and a palette). `tools/gfx_scene.py` converts the
images into `cubic_scene.bin` and `cubic_scene.json`, which `build_rom.py`
places in the 64 KB bank at `$FF:0000` and passes to the assembler as `GFX_*`
defines. The committed binary is used by the build and needs no Pillow. To
regenerate it, run `tools/gfx_scene.py` with Pillow installed.

Mode 7 uses the low VRAM words for its map and characters, so the sprite tiles
live above them (name base 2, word $4000). The dice streams in one 2 KB frame
every four vblanks. The floor scrolls through a per-line HDMA table in WRAM
bank $7F. The floor also fades towards the horizon: HDMA channel 4 writes a
fixed colour to $2132 on every line, and colour math subtracts it from BG1
only, so the sprites keep their colours. The fade strength is `FADE_DARK` in
`tools/gfx_scene.py`. The code is in `asm/ocp_gfx.s`.

Shuffle picks uniformly at random among the unplayed playlist entries, or
among all songs when the playlist is empty. A playlist entry counts as played
when its song starts. The random generator is seeded when shuffle is switched
on.

Automatic advance: about 10 seconds before the end of a song, the next track
is chosen and loaded in the background. The current song fades out over its
last 3 seconds and the next one fades in over 2 seconds. The three times are
`PRELOAD_SEC`, `FADE_OUT_SEC` and `FADE_IN_SEC` in `asm/ocp.s`, meant for a
future settings page. Songs whose driver cannot take the volume hook play
without fades.

While a song is staged, the codec in `zip:` is replaced by the preload: a `-`
for each sixth done, a spinner (`| / - \`, since the CP437 font has no braille
glyphs) in the sixth being made, and nothing after it. The codec comes back
once the song is staged and waiting.

Staging runs one slice per frame, so the screen keeps updating during a
preload. The experimental build stores every block raw (`make ocp-rom` passes
`--codec none`, about 2.6 MB), so a preload only copies data and takes about
1.5 seconds. With compressed blocks (`--codec auto`, LZSS or Exomizer) a slice
decodes at most 256 bytes and the decoder resumes it on the next frame. That
keeps frames short but takes several seconds per song.

#### How the spectrum works

The S-DSP output cannot be read by the SNES, so the bars are a model driven
by the live DSP state, not an FFT of the audio. For Chrono Trigger style
drivers the build installs a small hook in the SPC driver
(`tools/spc_hook.py`) that lets the 65816 read DSP registers through ports 1-3.
Every other frame the player reads the envelope (ENVX) of the 8 voices, and
the pitch, sample number and volumes of the active ones.

At build time `tools/spc_bands.py` decodes every BRR sample of a song, takes
an FFT and stores its strength in the 29 third-octave bands of the EQ table
(22 Hz to 18 kHz). At run time a voice shifts its sample's profile along the
band axis by its pitch (3 bands per octave), lowers it by its envelope and
volume, and the loudest voice sets each band, separately for left and right.
All levels are small integers in steps of two bar lines (about 1.2 dB), so the
65816 only adds and compares. Bars rise at once and fall slowly. A volume
change lowers the bars along with the sound. Each sounding bar also moves its
target by one step now and then (about one time in eight each way), so bars
that play the same note do not all draw the same height.

Limits: it follows notes, instruments, pitch and panning but not echo/reverb
or noise voices, and the band levels are estimates. Songs whose driver cannot
be hooked still play, but their bars stay empty. The hook needs about 125 bytes
of free RAM outside the echo buffer and the driver's code, which may be split
across several zero runs.

Build the player with the bundled OpenCubicPlayer font
(`assets/fonts/font8x8.inc.c`, GPL-2.0, see `assets/fonts/OpenCubicPlayer-NOTICE.txt`):

```
make ocp-rom SPC_DIR=/path/to/spcs
```

Set `OCP_FONT=/path/to/other/font8x8.inc.c` to use a different table. This target takes a `font8x8.inc.c` table only. The SFCBuilder app also accepts TrueType and OpenType fonts and converts them before it calls `build_rom.py`.

Its headless boot/skip check can be run with:

```
Mesen --testRunner tests/mesen/bios_boot.lua build/OCPExperimental_HiROM.sfc --enableStdout
Mesen --testRunner tests/mesen/ocp_hires.lua build/OCPExperimental_HiROM.sfc --enableStdout
Mesen --testRunner tests/mesen/autoadvance.lua build/OCPExperimental_HiROM.sfc --enableStdout
```

`autoadvance.lua` plays five playlist songs in shuffle with a short song
length. It checks that the order is not ascending, that fades run, and that
each song advances.

The hi-res test needs a ROM of at least 14 Chrono Trigger songs (hooked
drivers) to exercise list scrolling, the playlist, volume and the hook.

The BIOS text uses a pre-rasterized ASCII subset of BlockZone. To regenerate
that bitmap, install Pillow separately and run `python3 tools/rasterize_bios_font.py`.
Pillow is not needed for normal builds.

## Known limits

- Only hooked drivers can switch songs. See "Track switching" above. 202
  driver read sites are verified; about 12,400 songs match them, and the rest
  of the 34,917 SPC files in the collection are not hookable yet.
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
- The experimental BIOS screen is inspired by
  [NCOT Technology's Award BIOS recreation](https://github.com/ncot-tech/award-bios-recreation);
  its MIT notice is in `assets/AwardBiosRecreation.LICENSE`.
- The BIOS bitmap is derived from BlockZone by Stefan Vogt, Andy Herbert,
  Frederic Cambus and Brian Cassidy. The original font and SIL OFL 1.1 notice
  are in `assets/fonts/BlockZone.ttf` and `assets/fonts/BlockZone.LICENSE`.

No `.spc` or `.sfc` files are stored in this repository. Bring your own SPC dumps.
