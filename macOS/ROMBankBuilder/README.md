# SPC Player ROMbuilder

A small macOS app that builds a Mode 5 interlace SNES ROM from SPC files
organised into three banks. It calls `snes-mode5-interlace/tools/build_rom.py`
with a manifest of the selected files.

## Use

1. Add `.spc` files to a bank by clicking its box or dropping files onto it.
   Each click or drop adds to that bank.
2. Each song row shows its ID666 title, and its artist and game when tagged.
   Files without a title tag show their file name. Hover over a row and click
   the circled **x** to remove that song from the bank.
3. Each bank shows its count against the most songs it can hold. Each bank
   holds at most 19 songs, and the total across all banks is at most 54.
4. Give a bank a custom name by typing into its name box.
5. Choose the ROM type: **ExHiROM 8 MB** (up to 54 songs) or **HiROM 4 MB**
   (up to 24 songs, for hardware that needs HiROM).
6. Click **Generate ROM** (needs at least one song in BANK 1) and choose where
   to save the `.sfc` file.

The ROM's pictures are built in: the sky strip on the horizon and the voice
picture on the voice screen.

Tick **Low resolution 256 × 224 (Mode 1)** to build for a 256 × 224 screen instead.
The 224 build passes `--resolution 224`
to the generator. The 224 build is in progress: the voice-mute and controls page
is not built yet.
The HiROM choice passes `--hirom` to the generator.

The generator must be run from the project. The app defaults to
`~/SNES-SPC-Player/snes-mode5-interlace`.
The build needs `python3` and `64tass` on the PATH (`/usr/local/bin` or
`/opt/homebrew/bin`).

## Build and run

Requires macOS 12 or later and the Swift command-line tools. `make app` builds a
universal binary that runs natively on Apple silicon and Intel Macs.

```sh
make app
open "build/SPC Player ROMbuilder.app"
```
