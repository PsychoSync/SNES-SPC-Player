# SNES SPC playlist

This project builds a SNES HiROM with a startup splash, an on-screen track
browser, and a song-information screen. The splash displays the title clearly
for up to three seconds, then proceeds to the browser; press any controller
button during the splash to skip it. The splash uses Mode 3's 8-bpp BG1 with a
256-color palette for the supplied seal logo and title. The portal background
stays hidden during the splash, then fades in behind the menu without fading
the text. Press **X + Select** from the menu or playback screens to open the
controller guide; its monochrome wireframe and dotted callouts draw in
gradually. D-pad descriptions are grouped on the left and face-button actions
on the right, aligned to the screen edge; **BROWSE** and **PLAY/PAUSE** sit
vertically beneath Select and Start. Press **X + Select** again or **B** to
return.
Use the D-pad Up/Down to select a track and press **A** or **B** to play it.
The text UI uses the SNES's 512x224-pixel Mode 5 output. Each character uses
an 8x8-pixel glyph cell with a 5x7-pixel glyph; metadata retains its case and
lowercase letters have their own glyphs. Mode 5 maps two adjacent glyph
tiles into each 16x8-pixel cell; the text renderer builds those tile pairs for
64 characters across 28 visible rows. Indented lines fit fewer characters:
56 from the metadata fields' column and 50 from the track-list column. The
text parser honors line feeds and clips text at the screen edges. The browser
shows 15 tracks per page, leaves one blank row after the `TRACK LIST` heading,
left-aligns the track names, and moves the cursor in place without redrawing
the screen. The control prompts are right-aligned along the bottom. A dark,
full-screen, warped BG1 portal texture sits behind the BG2 text; after the
splash, its palette fades up over eight frames and then drifts as its colors
shift, while every color channel stays low for legibility. Palette shifting
updates once every 12 frames; horizontal scrolling advances every four frames.
In the menus and during play, D-pad Left cycles four dark color patterns,
D-pad Right chooses a new pseudo-random diagonal scrolling direction. Hold
**X** while pressing D-pad Up to generate a different portal shape.

The ROM copies the chosen SPC snapshot into WRAM, restores its APU RAM and DSP
state, and resumes the saved SPC700 program counter. The song screen displays
the SPC's ID666 title, game, and artist fields. Missing ID666 values appear as
the track filename for the title and `N/A` for game and artist.

## Add music

Place valid SPC v0.30 files in `assets/tracks/`. A non-empty ID666 song title
is shown in the menu; otherwise, the filename (without `.spc`) is used.
Displayed text preserves case and is shortened to 44 characters. The supplied
track in `assets/sd2-41.spc` is included in the list as well. Up to 31 tracks
are supported; each reserves a 128 KiB HiROM slot. The output image grows to
the next supported power-of-two size as tracks are added.

The ten additional authorized tracks in `assets/tracks/` are `sd2-28a`,
`sd2-28b`, `sd2-29`, `sd2-30`, `sd2-31a`, `sd2-31b`, `sd2-32`, `sd2-33`,
`sd2-34`, and `sd2-35`. The supplied SPCs are included with the user's express
permission to redistribute them. `prepare` validates and copies an SPC
byte-for-byte; it does not modify the original input.

## Build and test

Build requirements: Python 3.9+ and [64tass](https://tass64.sourceforge.net/).
The regular ROM build uses checked-in splash binaries and has no Python package
dependencies.

```sh
make -C snes-spc-player prepare \
  SPC=/path/to/your/song.spc
make -C snes-spc-player build
make -C snes-spc-player test
```

The logo binaries are generated from `assets/splash_logo_source.jpg` with
nearest-neighbor scaling, background removal, and 8-bpp palette quantization.
To regenerate them, install Pillow and run
`cd snes-spc-player && python3 -m tools.convert_splash_logo`; this also writes
a preview to `build/splash_logo_preview.png`.

The generated ROM is `build/spc-player.sfc`. Open it from Snes9x using
**File > Load Game...**. While music is playing, **Select** toggles between the
song-information screen and track browser; music continues while browsing.
**A/B** loads the selected track in the browser, **L/R** skips to the previous
or next track (wrapping at the ends), and **Start** toggles pause/resume. The
D-pad Left cycles portal colors, and D-pad Right randomizes the scrolling
direction in the menus and during playback. Hold **X + Up** to change the
portal shape; **X + Select** opens the controller guide, and **B** closes it.
The bundled SPCs share a recognized
APU driver; the ROM installs
per-track hooks in that driver's `$84` and `$85` command-dispatch entries. Those hooks pause or
resume playback and stop the current SPC program, initialize its RAM, re-enter
the SPC IPL, and reload the selected snapshot for track changes.
The hook code is placed in the snapshots' fill-only `$FA00` area, outside the
bundled tracks' echo buffers; build-time checks disable hooks if the region
contains non-fill data or its echo buffer overlaps it.

Pause saves and silences the DSP's master and echo output volumes, sets the
global mute bit, and saves and stops the APU timer-control state. Resume restores
those saved DSP and timer settings without keying off voices or clearing the
echo buffer. Starting a track begins with master volume at zero and ramps to
the snapshot's saved volume over eight frames to reduce the startup pop.
The S-DSP's internal sample/echo phases continue advancing while paused, so
this preserves the song's sequencer
position, not a bit-exact freeze of every active sample. Live volume adjustment
is still unavailable and is shown as `VOL N/A`. Tracks with an unrecognized APU
driver play normally, but the ROM leaves their unsupported controls disabled.
APU command and initial IPL-ready handshakes are bounded. If one times out, the
message identifies command echo, pause response, IPL readiness, or IPL start
acknowledgment so the failed stage is visible; the line below reports the last
APU port 0, port 1, and command values in hexadecimal for diagnosis. The menu
uses the controller's auto-read results once per video frame. Control commands
are reasserted once per frame until a stable APU echo arrives. For control
timeouts, `P0:D1` confirms the custom command hook was entered; `P0:00` means
the command was not echoed and the custom hook was not reached.

`inspect` reports the SPC structure and ID666 text fields, while `test` covers
parsing, metadata table generation, and multi-track ROM packaging:

```sh
make -C snes-spc-player inspect \
  SPC=/path/to/your/song.spc
make -C snes-spc-player test
```

## Implementation and licensing

The player uses 64tass to assemble its 65816 code. HiROM provides access to
consecutive track-slot banks. At startup, the selected SPC is copied through
the SNES WRAM data port into a contiguous buffer before APU upload; the
snapshot's optional `xid6` trailer is stored in ROM but is not sent to APU RAM.

The transfer/handoff routines and SPC700 machine-code snippets are adapted
from the GPL-2.0-licensed [sd2snes project](https://github.com/mrehkopf/sd2snes),
files `snes/spcplay.a65` and `snes/spc700.a65`, originally authored by Shay
Green (blargg), with later corrections by Maximilian Rehkopf. Attribution and
notices are in the assembly source; the full license is in [COPYING](./COPYING).
