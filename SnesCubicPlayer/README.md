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

### Track switching (legacy per-game driver hook)

The safe/audio policies below retain their original selection paths. The opt-in
adaptive OCP policy also supports native controls; see "Adaptive compatibility".

Once a song is playing, the SPC700 is inside the song's own driver and no
longer returns to the boot ROM. Each builder-supported song is therefore
patched with a small hook: a trampoline at the driver's idle poll read of
port 0 (`tools/spc_hook.py`). When the 65816 writes the magic
byte `$A5` to `$2140`, the trampoline jumps back into the IPL, and the next
song uploads normally.

- A starts a different track when the current driver is hooked.
- Songs without a hook can be the last switch. After one of them plays,
  A is ignored until power-cycle.
- A song is hooked at build time only when all of these hold:
  1. Its hot port-0 read (found by `tools/spc_probe.c`, six minutes of SPC time, which
     is needed because the free RAM a driver leaves can change later in a song) is
     in the accepted table `tools/hook_sites.json`. The table is keyed by the code
     bytes around the read, and each entry comes from `tools/hook_verify.py`.
  2. The trampoline fits in RAM the probe never touched. Any byte value is allowed,
     and the trampoline may be split into pieces of at least 8 bytes joined by `JMP`s.
  3. The accurate emulator (`tools/spc_accurate.py`, which wraps blargg's `snes_spc`)
     shows the same control registers for the unhooked and hooked song over one minute
     of playback. The hooked copy also gets the leftover port values of a DSP exchange
     (`LINGER_PORTS`) from mid-song, because the exchange writes ports 1-3. ENVX, OUTX
     and ENDX are ignored, since they move with sample timing.
- `tools/hook_verify.py` accepts a read only when the accurate emulator shows 40 DSP
  exchanges that each echo a distinct command byte on port 3, the IPL handshake after
  `$A5`, and the playback check in item 3. A driver that stalls after an exchange (its PC
  enters song data and hits STOP) stops echoing, so the echo check catches it.
- After a hooked song starts, the player sends one DSP exchange per text-view
  frame, for up to 90 frames. Skip, the spectrum and the DSP fade stay off until
  an echo arrives. If none arrives, the song counts as unhooked. This is
  `hook_confirm` in `asm/ocp_spec.s`.
- Coverage on a random 1,000-song sample of the 34,917-song collection: 18 songs
  (1.8%) are hooked. The table has 39 accepted read sites. Most driver groups hook
  nothing, because a hook changes control registers within a minute for most songs.
  Building costs one probe run and a 60-second accurate comparison per candidate song.
- The trampoline is about 125 bytes.
- The Mesen switch test (`tests/mesen/switch_songs.lua`) passes on a four-song ROM of
  hooked songs. Mesen's IPL check is not used for acceptance, because it passes before
  `$A5` when a snapshot already maps the IPL ROM.

Loading is incremental. The Exomizer decode runs one block per frame while the
current song keeps playing. The final upload then blocks for about 1.3 s, and
button presses during that window can be lost. Measured switch latency for a
Chrono Trigger song is about 3.4 s of decode plus about 1.3 s of upload.

The driver hook mutes the DSP and disables echo writes before returning to IPL.
Snapshot restoration holds that protection while restoring RAM, key-on and
master levels, then releases the original DSP flags just before resuming the
saved driver PC. The old 24-vblank pause/ramp with the driver stopped is removed.
SPC dumps do not contain hidden DSP envelope/sample-decoder state, so mid-note
reconstruction can still differ; clean startup remains a hardware test target.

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
returns to songs. Both lists scroll past their visible window. A starts the selected
item, Y adds a song to the playlist, and B removes the selected playlist item.
Holding Up/Down scrolls at a steady rate for three seconds and then
accelerates. X toggles shuffle; playback always advances automatically and
consumes unplayed playlist entries first, then falls back to the songs. L/R
skip to the next item using the active ordering. The current song continues
while the next snapshot is prefetched; only once that exact image is ready does
controllable playback fade to acknowledged zero and switch. Repeated skips are
coalesced; paused/muted playback switches without waiting on a frozen fade.
The final APU upload still interrupts music (about 2.2 seconds measured in Mesen);
prefetch time no longer adds to the silence. A failed prefetch reports `ERR9`,
keeps the current song playing and allows an explicit skip retry.
Select toggles between ten list rows with spectrum and expanded text lists.
The divider and LEFT/RIGHT labels slide down one tile row at a time, revealing
up to twenty song/playlist rows. Press Select again to slide them back up;
the spectrum returns when the lists reach ten rows. The animation can reverse
mid-slide, and both cursors remain visible. **X + Start** enters the CUBIC scene
from either list view; **Select** exits to ten rows with spectrum.
The `playing:` line scrolls the game, title and artist from the SPC
tags; `zip:` shows `LZSS`, `EXOMIZ` or `NONE`.
Start toggles native musical-position pause for supported FF6 snapshots
(`paused:`); adjustable-gain FF4 snapshots instead mute while playback and the
clock continue (`muted:`). Resume restores the saved user volume. Other control
paths are not yet supported by Start and report an error rather than pretend
to pause. Native pause cannot freeze hidden DSP sample/envelope/echo state.

#### CUBIC scene

The scene is entered with **X + Start**. It follows the supplied reflections
mockup at 256x224: purple die at `(26,59)`, green die at `(188,59)`,
red die at `(104,41)` and SNES console at `(56,128)`, over the scrolling floor.
Each object has its own 15-color palette. The mockup's green caption is not
part of the scene. Reflections reuse the object tiles, flipped
vertically and half-added to the floor. The console is in front of the red
die's reflection and deliberately hides its middle/lower portion.
Song loading, auto-advance, fades and volume keep running in the scene. Start, X and L/R retain
their player functions; **Select** exits. The entry chord does not pause music
or toggle shuffle. Hold D-pad Left/Right to steer the floor
between -8 and +8 degrees in two-degree steps.

The left die starts falling 0.5 seconds after entry, the right at 1.5 seconds,
and the console and red die together at 2.5 seconds (NTSC 60-frame timing).
Side dice have a small bounce/shake; the final pair has a larger bounce/shake
comparable to the previous scene. Waiting objects remain hidden during earlier
impacts. Reflections follow each object's bounce after its first contact.
Re-entering restarts the intro.

The song browser occupies the mockup's `(16,8,224,56)` region, with no gray
rectangle. **Up/Down** select a song; **A** plays it using the same request path
as the player. Holding Up/Down repeats with the player's acceleration.
The four-row viewport scrolls only when navigation moves the selection outside
it, clamps at the first/last song, and never advances on its own. Selection is
shared with the main player and survives leaving/re-entering the scene.

A Mode 0 2bpp text band supplies normal 8x8 glyphs, twice their apparent width
in the 512-pixel player. Unselected songs are gray; the selection is blue.
The first and last eight scanlines fade into black. Two glyph banks use pixel
indices 1/2, allowing the existing CGRAM HDMA channels to shade both text
colors above and restore floor colors below, without another DMA channel.
Titles are numbered and clipped to 24 characters after the four-character
number. The red die draws in front of the list. Only selection changes rebuild
the four titles; their seven tilemap rows (448 bytes) upload next vblank.

HDMA channels 0-6 keep matrices, floor colors, video-mode/map splits and
independent list/floor scrolling intact. Scene OAM, text-map uploads and
song staging synchronously share DMA channel 7. Outside the scene, staging
still uses channel 6 so it cannot collide with runner NMI DMA on channel 7.
The blocking APU upload keeps the scene and HDMA visible. Each two-byte packet
is published with a token and acknowledged only after both bytes are stored,
so HDMA stalls cannot split a packet. Scene motion briefly holds during the
blocking transfer; this is not uninterrupted animation.

The art is in `assets/graphics`: `cubic_floor_1024.png`, `snes-console.png`,
`red-dice.png`, `purple-dice.png` and `green-dice.png`. `tools/gfx_scene.py`
uses `tools/scene_objects.py` to convert the images into `cubic_scene.bin`
and `cubic_scene.json`, which
`build_rom.py` places in the 64 KB bank at `$FF:0000` and passes to the
assembler as generated `GFX_*` source assignments. The committed binary is used
by the build; steering tables are appended without Pillow. To regenerate the
art, run `tools/gfx_scene.py` with Pillow installed.

The floor is a perspective view of the texture. Each screen line has its own
Mode 7 matrix. The generator writes paired A/B and C/D HDMA tables for nine
orientations; the center orientation preserves the original A/D projection.
The floor scrolls towards the viewer by one texel per
frame: the 65816 writes the camera row to M7Y and HDMA restores the matching
floor HOFS/VOFS after the independently positioned text band.
Texture/camera indices wrap at 1024, but VOFS retains the signed 13-bit
camera-relative offset (+8 texels, plus shake). Independently wrapping VOFS at
1024 flattened the plane briefly every 1024 frames (about 17 seconds).
The camera and the vanishing line (line 56) are set in
`tools/gfx_scene.py` (`CAMERA_F`, `SQUARE_PX_PER_DEPTH`, `VANISH`), with the
square size taken from `cppic000.png`.

The scene uses 100 16x16 sprites including reflections. The generator
checks all 211 intro frames against both SNES scanline limits (32 sprites and
34 8x8 tile slivers). OAM order makes the console occlude the red reflection.
VRAM words `$0000..$3FFF` hold Mode 7, `$4000..$5FFF` hold OBJ tiles,
`$6000..$6FFF` hold both 2bpp glyph banks, `$7400..$77FF` are the blank top-margin map,
and `$7800..$7BFF` hold the text map. Word addresses are used here.
WRAM OAM is at `$7F5000`, the scroll HDMA table at `$7F5240`, and the song
map at `$7F5800..$7F5FFF`, below the runner framebuffer at `$7F6000`.

The floor also fades towards the horizon. HDMA channel 2 sets CGRAM index 1 on
every floor line, and channels 3 and 4 write the blue and grey floor colours to
indices 1 and 2, scaled by the brightness of each line. `FADE_STRENGTH` is 1.0,
so the first floor line is black and the floor fades into the black sky. The code
is in `asm/ocp_gfx.s`.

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
once the song is staged and waiting, using that staged record's actual codec:
`LZSS`, `EXOMIZ` (six characters), or `NONE` for uncompressed storage.

Staging runs one slice per frame, so the screen keeps updating during a
preload. OCP Make targets now default to LZSS (`CODEC=lzss`); use `CODEC=none`
for raw staging or `CODEC=exomizer` for Exomizer. Raw staging only copies data.
With compressed blocks (`--codec auto`, LZSS or Exomizer) a slice
decodes at most 256 bytes and the decoder resumes it on the next frame. That
keeps frames short but takes several seconds per song.

#### How the spectrum works

The 65816 cannot directly read the S-DSP audio stream. New OCP builds therefore
render each original snapshot locally with snes_spc and store **actual stereo PCM
FFT bands** in ROM. A 2048-sample Hann-window FFT, with DC removal, measures each
of the 29 third-octave bands independently for left and right, including echo
and noise. Sparse voices are not copied into artificial groups of bars; adjacent
bands can still correlate naturally. Natural silence has zero targets and
releases bar heights by two lines on alternating main-loop passes, including
the final drop to zero. A full 72-line peak takes roughly 1.2-1.5 seconds to release;
lower peaks release sooner. Idle and supported mute/fade-to-zero still clear
immediately on the next update.

FFT targets are now rendered in the same pass, ahead of UI/staging work, using
precomputed row contributions. The full-panel impulse regression reaches actual
VRAM in three frames instead of four (about 50 ms instead of 67 ms at 60 Hz).
This removes one measured frame of display overhead, not the FFT window/hop delay.

Each entry packs the left/right four-bit levels of all 29 bands into 29 bytes:
15 entries per second, about 435 bytes/second, up to 300 seconds per snapshot.
The index follows real NMI time, including frames spent preloading. These tables
can cross ROM banks; compressed upload blocks remain bank-local. Identical
renders are cached with snapshot and analysis-source hashes. Larger tables reduce
the number of songs that fit, so use the builder's reported included count.

This is prerecorded FFT visualization, **not a live hardware FFT**. Supported
user volume/fades apply an estimated level adjustment; revision-specific driver
timing and separate native echo envelopes can differ from that estimate.
Fixed-volume adapters are not falsely visualized as responding to a disabled knob.
After the recorded window, a supported hook uses the existing live sample/pitch
model below; unsupported songs have no measured continuation rather than an
invented repeating spectrum. Legacy non-OCP builds retain the old envelope format.

For hooked drivers (see
"Track switching") the build installs a small hook in the SPC driver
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
change lowers the bars along with the sound. Artificial bar jitter is disabled.

Legacy songs without a hook have no live DSP state to read, so their bars follow a
timeline stored in ROM (`tools/spc_timeline.py`). At build time the song is run
in snes_spc and the envelope (ENVX) of each voice is sampled 15 times a second,
4 bits per voice, about 60 bytes per second of song (songs are cut off at 300 s).
Each band takes the level of one voice (`BAND_VOICE` in `asm/ocp_spec.s`), so
these bars are coarser than the profile bars of a hooked song. The timeline
index follows the NMI frame counter from the moment the song starts. The
checker `tests/mesen/check_spectrum_bars.py` compares the bars read from Mesen
with the ROM timeline (`tests/mesen/spectrum_bars.lua`).

Live-model limits: it follows notes, instruments, pitch and panning but not echo/reverb
or noise voices, and the band levels are estimates. The hook needs about 125 bytes
of free RAM outside the echo buffer and the driver's code, which may be split
across several pieces of untouched RAM.

Build the player with the bundled OpenCubicPlayer font
(`assets/fonts/font8x8.inc.c`, GPL-2.0, see `assets/fonts/OpenCubicPlayer-NOTICE.txt`):

```
make ocp-rom SPC_DIR=/path/to/spcs
```

This builds the same player as [SSPB 1.4](macOS/SFCBuilder/README.md) using the
`release` control policy. It enables the validated FF6 revision and admitted
FF4 snapshots only; other songs still play but may require a console reset to
switch tracks. The CLI needs a C compiler for admitted FF4 songs; SSPB bundles
the probe. The prerecorded FFT spectrum is optional: supply a local
`build/spc_accurate/ipl_rom.hex` and a C++ compiler to enable it. Full FFT
timelines use additional ROM space. The target reports any trailing songs that
do not fit. Neither the scene nor runner needs Pillow at ROM build time; run
`python3 tools/trex_assets.py` with Pillow only to regenerate the runner art.

Set `OCP_FONT=/path/to/other/font8x8.inc.c` to use a different table. This target takes a `font8x8.inc.c` table only. The SFCBuilder app also accepts TrueType and OpenType fonts and converts them before it calls `build_rom.py`.

The experimental build uses an audio gate for the driver hook instead of the strict
control-register check:

```
make ocp-exp-rom SPC_DIR=/path/to/spcs
```

It writes `build/OCP_Experimental_ExHiROM.sfc` (8 MB, ExHiROM because the hooked songs need more room).
A candidate hook is kept only when the snes_spc acceptance (`spc_accurate.accept`, the DSP exchange and IPL handshake)
passes and the hooked song's audio matches the unhooked song over 120 s (level within 1 dB, envelope correlation at least 0.95,
no stall, drift within 50 ms). Candidates are any instruction the probe executed, most frequent first (`hot_sites`),
not only port-0 reads. The site table is `tools/hook_sites_audio.json`. It was built in two passes (the first with
`--tries 4`, then the 60 unhooked songs with `--tries 16`) and merged:

```
python3 tools/hook_audio.py SONG_DIR build/hook_audio.json --tries 16 --table tools/hook_sites_audio.json
```

Historical coverage was 78 hooked out of 135, but that count predates corrected
dBFS silence detection and stronger integration testing. It is not a reliable
compatibility claim. Songs without controls cannot be left without reset.
The safe policy keeps the strict gate. The separate adaptive policy below
avoids generic hot-site hooks that passed host checks but failed actual ROM
switching. Hardware is untested for all policies.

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

## Adaptive compatibility

```sh
make ocp-adaptive-rom SPC_DIR=/path/to/spcs
make ocp-controlled-rom SPC_DIR=/path/to/spcs
```

This writes a separate `build/OCP_Adaptive_ExHiROM.sfc`; it does not replace the
safe or previous experimental outputs. Selection is revision-locked FF6 native
controls, individually tested scheduler services, and explicit common-runtime
exports. Unsupported songs remain uncontrolled, with timeline bars; generic
hot-site hooks are not an adaptive fallback. The builder's JSON reports counts.

The recommended switching-test output is the separate
`build/OCP_Adaptive_Controlled_ExHiROM.sfc`: **15 accepted records** (seven native,
eight scheduler services), all exercised in full-ROM Mesen switching/bar checks.
The stronger bounded-response gate excludes two previously accepted services;
the earlier 17-record ROM remains a historical result, not current coverage.
The builder excludes the other 120 explicitly. The full 135-song research output can
still trap playback if an unsupported original is selected. This is not yet
most-song compatibility.

Exact-revision Mario Kart and Star Fox services now pass host gates on 29/52
and 20/53 local snapshots respectively. A separate 23-record demo includes nine
Mario Kart and thirteen Star Fox music/longer-jingle snapshots plus native FF6.
All demo records pass full-ROM switching/bar checks, with actual DSP
mute/half/full master-volume checks for both new games. Other snapshots,
including the original collection's Corneria, remain excluded from that service
policy.

### Experimental native-reset build

```sh
make ocp-native-rom SPC_DIR=/path/to/spcs
```

This writes the separate `build/OCP_Native_Reset_Experimental_HiROM.sfc` using
`--hook-policy native-experimental --require-controls`. Exact Kart/Fox revisions
use their native uploaders and a skip-time stack-return escape to the real IPL,
then the existing full-SPC loader. Their playback code stays unpatched.
Corneria, Asteroid/Venom and Bowser's Castle now pass full-ROM switching through
this route, including repeated/backward transitions to other drivers.

The delivered 122-record collection passed 247 playback/switch checks, including
all 52 Kart and 55 Fox snapshots, seven FF6 snapshots and eight older services.
Tests verified incoming code/sample bytes, actual changing bars, fixed-volume
labels and bounded reset-error rendering. The Python suite passed 221 tests.

Kart/Fox currently have **timeline bars and fixed volume**, not live DSP reads
or arbitrary gain. The UI labels this explicitly. FF6 native controls and
validated older services remain selectable. Unsupported records are excluded;
this is not universal compatibility or real-hardware certification.
The safe and previous experimental outputs are not overwritten.

### Experimental FF4 service build

```sh
make ocp-ff4-rom SPC_DIR=/path/to/spcs
```

This separate `ff4-experimental` policy adds an exact-revision, per-song-gated
FF4 scheduler service to the native-reset policy. The 45-record experimental
collection contains 42 accepted FF4 snapshots plus one each of FF6, Mario Kart
and Star Fox; 30 FF4 snapshots remain excluded. FF4 uses **live DSP-derived bars,
complete-SPC switching and fixed volume**, with no automatic gain fades.
Other build policies and the previously delivered 122-record ROM are unchanged.
See [FF4 ROM validation and hardware checks](docs/spc-native-experiments.md#experimental-ff4-complete-spc-rom).
This remains emulator-tested experimental software, not hardware certification.

### Isolated FF4 adjustable-gain test

`ff4-gain-experimental` is a separate **opt-in** policy. Only the exact
eight FF4 music snapshots that passed both aged gain/audio gates and separate
muted-start checks are accepted for adjustable FF4 volume; rejected snapshots
are not silently promoted.
The fixed-volume policy above is unchanged.

```sh
python3 tools/build_rom.py /path/to/Land_of_Dwarves.spc /path/to/The_Dreadful_Fight.spc \
  /path/to/FF6_reference.spc \
  --mode hirom --codec lzss --hook-policy ff4-gain-experimental \
  --require-controls --ocp-font assets/fonts/font8x8.inc.c \
  --out build/OCP_Custom_Gain_LZSS_HiROM.sfc --json
```

The latest driver batch is a 4 MB HiROM with fifteen songs: eight FF4 and seven
FF6. FF4 supports levels
0..16, signed dry/echo scaling, mute/recovery, fades and complete-SPC switching.
It starts muted while preserving native mixer shadows; full gain restores
the original writer routes. Spectrum timelines still use the **original**
unmuted PCM. The optimized idle dispatcher preserves native register/flag effects
and reduces timing overhead; Within the Giant and Illusionary World still fail
strict audio gates and remain excluded. Hardware feedback confirms adjustable volume for all three songs in the previous
expanded build, including The Dreadful Fight. Subsequent user testing of the
fifteen-song batch found no major bugs; the follow-up build below needs new hardware testing.
See [gain evidence and exclusions](docs/spc-native-experiments.md#isolated-adjustable-gain-hirom).

The fifteen-song FF4/FF6 Mode 7 browser build was verified in Mesen. No new
driver controls were admitted. The public release contains the builder, not
those songs or a prefilled ROM.

### Hidden T-Rex game

Press **X + Select** from either player list view. The bordered **448x80**
playfield is centered at `(256,180)` below the lists; an expanded divider slides
up first and LEFT/RIGHT labels disappear. The shortcut is ignored in Mode 7.
**Select** exits and restores the previous spectrum/expanded-list view.

While open, **A/B/Up** start, jump or restart; hold jump for height and use
**Down** to duck or fall faster. **Start** starts/restarts or pauses/resumes the
game, not the music. **L/R** retain the player's existing next-song skipping
and late-fade behavior. Other player controls are captured by the game. Best
score survives closing/reopening the panel until reset.

The native engine is shared with [`TRexRunner`](../TRexRunner/), not launched
as another cartridge. Its buffers do not overlap SPC staging or player maps.
Completed frames upload early in NMI, separately from player map transfers,
without forced blank. The game uses the player's gray foreground and does not
change its palette or upper text. Blocking full-SPC uploads still briefly hold
game motion, just as they hold Mode 7 motion; this is not gapless playback.
The runner reserves cartridge offsets `$390000..$3EFFFF`; remaining collection
capacity is reported by the builder.

Build outputs include `T-Rex-LICENSE` and `T-Rex-LICENSE.chromium`: distribute
them with the ROM. Existing font notices still apply. Integration checks:

```sh
Mesen --testRunner tests/mesen/hidden_runner.lua build/OCP_View_Toggle_LZSS_HiROM.sfc \
  --timeout=300 --enableStdout --snes.disableFrameSkipping=true --doNotSaveSettings \
  > build/runner/mesen.log
python3 tests/mesen/check_hidden_runner.py build/runner/mesen.log
```

All Makefile test-ROM targets now default to **HiROM**, with mapping-specific
output filenames. Larger collections may be truncated by `--fit-first`; check
the included/rejected counts. Explicit `MODE=exhirom` still selects the existing
8 MB format, which is **not supported by the target flashcart**. Its 6 MB ExHiROM
support does not make those 8 MB outputs usable; a 6 MB builder is not implemented.

- [VGMTrans family knowledge and detector](docs/spc-families.md): pinned inventory
  of 20 upstream families; detection is not permission to send driver commands.
- [Compatibility implementation and validation](docs/spc-compatibility.md):
  native adapters, scheduler/port isolation, evidence and limits.
- [Mario Kart / Star Fox driver study](docs/spc-kart-fox.md): pinned disassemblies,
  game-specific input isolation, tested revisions and remaining failures.
- [Hardware-control audit and automated inspector assessment](docs/spc-analysis-audit.md):
  shared DSP access versus universal hooks, confirmed echo/gain limitations,
  SPCdra and a trace-driven driver archive.
- [Headless execution-evidence archive](docs/spc-archive.md): resumable SQLite
  batch tracing, conservative engine clustering and local, trace-seeded Ghidra
  disassembly/decompilation. Expanded to 305 snapshots and 36 trace/revision
  groups; 40 representative/longer cases passed 28,697 instruction-byte checks.
  A bounded local SPCdra addressing repair passes ten semantic fixtures;
  generated C remains unverified and does not authorize player controls.
- [Native-command experiments](docs/spc-native-experiments.md): opt-in,
  isolated FF6/Kart/Fox tests, paired native-gain measurements and an experimental
  native-uploader/stack-return route to the real IPL, now integrated into a
  separate opt-in full-SPC ROM loader.
- [Isolated FF4 scheduler-service research](docs/spc-native-experiments.md#isolated-ff4-scheduler-service):
  live eight-voice telemetry and actual IPL/uploaded-code execution, with 42/72
  snapshots passing the strict paired-audio/response gate at two ages.
  A separate opt-in FF4 ROM policy now tests complete loads/live bars at fixed
  gain; no default FF4 adapter or blanket family approval.
- [Native-sequence conversion](docs/spc-sequence.md): explicit opt-in subset,
  exported to the player-owned runtime; unsupported commands reject conversion.
- [Replay experiments](docs/spc-replay.md): bounded RAM/DSP capture, compression,
  loops and replay report; cartridge streaming is not implemented.
  Exports cover only their explicitly PCM-validated window, not complete songs.

FF6 native music volume follows the snapshot's initial level and can be restored
after muting. It replaces that driver's volume envelope, not an independent
gain stage; native automatic fades are deliberately not enabled. `ERR4` in the
codec position reports a native-volume acknowledgement timeout.

## Known limits

- In the legacy policies only hooked songs can switch songs. See "Track switching" above. The safe build
  previously hooked 1 and 78 of 135 respectively; the latter count is superseded,
  not verified compatibility.
  Unhooked songs play one-shot and cannot be left until a reset. Every song has bars
  (hooked songs use the profile bars, the rest the timeline).
- The hook for `007_Prologue_to_the_Tale` passed the snes_spc audio gate but was silent in Mesen (11 of 900
  frames audible, against 877 unhooked). Its keys were removed from `tools/hook_sites_audio.json`, so the song plays
  unhooked with a spectrum timeline (877 of 900 audible). Eight other hooked songs sampled in Mesen were audible.
  The adaptive revision-specific Cardmaster service now passes this song,
  including leaving it again, in the full-ROM test. The old generic-hook result
  must not be used as evidence of an emulator defect.
- Hardware behaviour is untested. Mesen and blargg's `snes_spc` are the only
  emulators used. Different test outcomes are not evidence of an emulator
  port-latch bug; protocol integration and timing must be checked independently.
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
