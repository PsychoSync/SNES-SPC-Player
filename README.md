# SNES SPC Player

A Super Nintendo ROM that plays SPC700 music. (rom interface still a work-in-progress)

Smaller songs, more songs per ROM

- Shared sample pool: Identical instrument samples are stored once, even when many songs use them.
- Shared RAM pages: Identical 256-byte blocks of song memory are stored once across songs. The builder keeps whichever layout is smaller.
- Automatic tag stripping: Song metadata is removed to save space.
- Smart block compression: Song data is compressed in 4 KB blocks. Each block uses the best of raw, LZSS, Exomizer, or zero-fill. Blocks that wouldn't shrink stay uncompressed.
- Empty-space elimination: Unused memory costs almost nothing in the ROM.
- Choice of compressor: Pick LZSS or Exomizer in Settings (Cmd-,).
- Byte-based capacity meter: The builder shows exactly how much ROM space is left, not a guessed song count.
- Built-in SPC inspector: Shows a full report for any song: sample map, hashes, and checks on the sound-chip state.


## Layout

- `SnesCubicPlayer/`: the current SPC700 player ROM. It has the 65816 source (`asm/`), the ROM builder (`tools/build_rom.py`), and tests.
- `macOS/SFCBuilder/`: the macOS app (SNES SPC Player Builder). It previews `.spc` and `.ssb` files, picks songs, and builds the ROM with `SnesCubicPlayer/tools/build_rom.py`.
- `archive/`: the previous ROM generator, SPC player, and bank builder apps. They are kept for reference only and are not maintained.

Keep `SnesCubicPlayer/` and `macOS/SFCBuilder/` in this checkout. The app finds `SnesCubicPlayer` by searching up from its own location.

## Music files are not included

This repository does not ship `.spc` files, ROMs, or tracker modules. They are
copyrighted. Supply your own `.spc` dumps from music you are entitled to use.

## Building

Requires `64tass`, `exomizer` and Python 3.10 or newer. The app needs the Swift toolchain (Xcode) on macOS.

```sh
make -C SnesCubicPlayer test
make -C SnesCubicPlayer rom SPC_DIR=/path/to/spcs MODE=hirom   # or MODE=exhirom
make -C macOS/SFCBuilder app                                    # build/SNES SPC Player Builder.app
```

Run `python3 SnesCubicPlayer/tools/build_rom.py --help` for the options. The HiROM or ExHiROM choice is made when the ROM is built.
See [SnesCubicPlayer/README.md](SnesCubicPlayer/README.md) for the player and [macOS/SFCBuilder/README.md](macOS/SFCBuilder/README.md) for the app.
