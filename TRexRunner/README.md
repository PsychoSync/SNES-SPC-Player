# Standalone SNES T-Rex Runner

A playable, silent HiROM prototype, independent of the SPC player.

- Mode 5, **512x224**, non-interlaced.
- Playfield **448x80** at **(32, 72)**, surrounded by a thin gray border.
  The border sits outside the game area: 2 hi-res pixels wide on each side and
  1 scanline above/below, with outer bounds **(30, 71)** through **(481, 152)**.
  The rest of the screen stays black.
- **28x10 hardware 16x8 cells** = **56x10 8x8 pattern tiles**.
- Light-gray artwork on black; nearest-neighbor character resizing, with
  coverage-preserving reduction for the thin ground line and clouds.
- The upright T-Rex is 48x24 hi-res pixels. Its approximately 2:1 pixel shape
  compensates for hi-res pixels being narrower than scanlines are tall.
- Running/ducking animation, variable-height jumps, scrolling ground/cloud,
  small/large cacti, birds, collisions, increasing speed, score and session best.

## Controls

| Button | Action |
| --- | --- |
| A / B / Up | Start, jump, restart after a crash |
| Hold jump | Higher jump |
| Down | Duck; fast fall while airborne |
| Start | Start/restart, pause/resume |

Restart is enabled half a second after a crash. Best score survives a restart,
but is not saved across reset/power-off. This is a native 65816 adaptation, not
a JavaScript runtime or a complete Chromium port. Audio, night/day cycling and
SRAM persistence are not implemented. Hardware testing is still needed.

## Build and test

Requires Python 3.10+, Pillow and `64tass` on `PATH`. Mesen is optional for tests.
No network access is needed to build; the licensed source sprite sheet is bundled.

```sh
cd TRexRunner
python3 -m venv build/venv
build/venv/bin/python -m pip install -r requirements.txt
make rom PYTHON=build/venv/bin/python
make test mesen PYTHON=build/venv/bin/python MESEN=/path/to/Mesen
```

Output: [`build/TRexRunner_HiROM.sfc`](build/TRexRunner_HiROM.sfc), **512 KiB HiROM**.
The ROM, asset manifest, preview and emulator captures stay in ignored `build/`.
Distribute the accompanying `build/LICENSE` and `build/LICENSE.chromium` with
the ROM.

The emulator test exercises boot, start/jump/landing, 60 Hz frame progression,
pause/resume, collision, restart, high score, ducking under a bird and jumping
over a large cactus. It checks edge clipping, screenshot geometry, black margins,
the score/character/cloud layers, continuity of the resized ground line and
every pixel of the stationary outer border.
Mesen exports 512x448 PNGs with doubled scanlines; the test verifies the duplicates
before saving native **512x224** screenshots.

## Rendering

BG1 (4bpp) holds the scrolling ground. BG2 (2bpp) holds the software-composited
actors, text and score, so no low-resolution OBJ sprites are needed. Both main
and sub screens carry the layers. Window 1 clips the ground to the 448-pixel band.
BG2's border uses static patterns outside the dynamic playfield and is uploaded
only at boot, so it remains stationary without adding per-frame DMA.

The BG2 buffer stores **only bitplane 0**: 560 patterns x 8 bytes = **4480 bytes**.
Vblank DMA writes only `$2118`, incrementing after the low byte, leaving bitplane 1
zero. This avoids an 8960-byte full-2bpp upload that would exceed normal vblank.
Pre-shifted masks support single-pixel X/Y positioning without shifting pixels
at runtime; edge tiles are clipped before compositing. No forced blank is used
for gameplay uploads.

The SPC player reuses the same engine with `RUNNER_EMBEDDED=1`. That conditional
omits standalone reset/PPU/input/header code, relocates state through direct page
`$1C00` and renders into separate player-owned WRAM. The player's adapter
composites ground locally and schedules tile uploads without touching the APU.
The default standalone build remains byte-identical.

## Source and licenses

Artwork and sprite coordinates come from
[wayou/t-rex-runner](https://github.com/wayou/t-rex-runner), revision
`5455bfa408ec6b707c7300ff194b7390733a766d`:
`assets/default_100_percent/100-offline-sprite.png`.

The original Chromium runner credits:
Copyright (c) 2014 The Chromium Authors. All rights reserved.
Extracted from Chromium by @liuwayong.

Retained notices: [upstream BSD license](assets/upstream/LICENSE) and
[Chromium BSD license](assets/upstream/LICENSE.chromium).
The small control-message font is original to this adaptation.
