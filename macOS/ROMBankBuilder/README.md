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
   holds at most 19 songs, and the total across all banks is at most 57. If
   the ROM falls back to HiROM, the total is 28.
4. Give a bank a custom name by typing into its name box.
5. Add a background for a bank with **Choose Background**, or drop a picture on
   its preview. Banks without a background use the wallpapers bundled in the ROM,
   which you cycle with X+Y on the device. Hover over a preview and click the
   circled **x** to remove it.
6. Click **Generate ROM** (needs at least one song in BANK 1) and choose where
   to save the `.sfc` file.

Backgrounds are 512 × 448 pixels in 16 colours by default. Any picture is accepted. It is
scaled to cover the wallpaper size without going smaller than either side, centre-cropped,
and reduced to 16 exact SNES colours. The SNES can display at most 512 distinct
16 × 8 cells per wallpaper. If the picture has more, rare cells are merged into
similar ones, so fine detail can be lost.

Tick **Low resolution 256 × 224 (Mode 1)** to build for a 256 × 224 screen instead.
Backgrounds then cover 256 × 224. Pictures already loaded are scaled again from
their original files when the box changes. The 224 build passes `--resolution 224`
to the generator. The 224 build is in progress: the voice-mute and controls page
is not built yet.

The generator must be run from the project. The app defaults to
`~/ATV1sm/snes-mode5-interlace`.
The build needs `python3` and `64tass` on the PATH (`/usr/local/bin` or
`/opt/homebrew/bin`).

## Build and run

Requires macOS 12 or later and the Swift command-line tools.

```sh
make app
open "build/SPC Player ROMbuilder.app"
```
