# SNES SPC Player

A Super Nintendo ROM that plays SPC700 music from ID666 snapshots, with a
flyable Mode 7 map, a horizon sky, and a track list.

## Layout

- `snes-mode5-interlace/`: ROM generator and 65816 source (`asm/`, `tools/build_rom.py`).
- `snes-spc-player/`: SPC player engine and SPC preparation tools.
- `macOS/ROMBankBuilder/`: Swift app that loads `.spc` files into three banks and builds the ROM.

Keep the three folders side by side. `build_rom.py` finds the player by its parent folder.

## Music files are not included

This repository does not ship `.spc` files, ROMs, or tracker modules. They are
copyrighted. Supply your own `.spc` dumps from music you are entitled to use.

## Branches

- `master`: ExHiROM (8 MB, up to 54 songs). The default.
- `hirom`: HiROM (4 MB, up to 24 songs) for hardware or flash carts that need it.

## Building

Requires `64tass` and Python 3. The app needs Xcode or the Swift toolchain on macOS.

```sh
python3 snes-mode5-interlace/tools/build_rom.py --resolution 224
swift build --package-path macOS/ROMBankBuilder
```

Run `python3 snes-mode5-interlace/tools/build_rom.py --help` for the options.
See [snes-spc-player/README.md](snes-spc-player/README.md) for SPC preparation.
