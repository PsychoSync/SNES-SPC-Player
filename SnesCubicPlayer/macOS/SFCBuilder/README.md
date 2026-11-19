# SNES SPC Player Builder

A macOS 13+ app (Intel and Apple silicon) that builds a 4 MB HiROM from your own `.spc` files. [Download SSPB 1.4](https://github.com/PsychoSync/SNES-SPC-Player/releases/tag/v1.4) and its matching source archive. Place the extracted app next to the repository's top-level README, install Python 3.10+, then open the app.

Version 1.4 builds the current player, including the manual Mode 7 song browser, expandable lists and hidden T-Rex game. See the [player controls](../../README.md#cubic-scene). The analysis dialog reports whether a collection has prerecorded FFT data or songs without validated controls.

## Build the app

```sh
make app      # build/SNES SPC Player Builder.app (universal: arm64 and x86_64)
make release  # build/SNES-SPC-Player-Builder-<version>-universal.zip and .sha256
make run      # build and open it
make clean
```

The app locates `SnesCubicPlayer/tools/build_rom.py` by searching up from the app and working directory, then `~/SNES-SPC-Player`. It bundles 64tass, Exomizer and the SPC probe. Normal builds do not need Pillow, Xcode or an IPL dump. To enable prerecorded FFT, supply your own `SnesCubicPlayer/build/spc_accurate/ipl_rom.hex` and install the Xcode Command Line Tools.

`make app` bundles `exomizer` and `64tass` with their licence notices. Both are universal (arm64 and x86_64), so the app runs natively on Apple silicon and Intel Macs. `make app` stops with an error if either tool is missing or lacks an arm64 or x86_64 slice. Homebrew on Intel installs x86_64-only copies, so point the build at universal copies with `make EXOMIZER_SRC=... TASS_SRC=...`.

`make release` runs `make app` and then writes `build/SNES-SPC-Player-Builder-<version>-universal.zip` with a `.sha256` checksum. The release is ad-hoc signed, not notarised, so macOS will ask for confirmation on first launch (right-click, Open).

## Use

- **ROM options**: the app builds the 512×224 player. HiROM (4 MB) is the only option for now, because the 512×224 player is HiROM only. ExHiROM is shown but disabled. Hi-res is shown but disabled, because SnesCubicPlayer has no 448-line mode yet.
- **Font**: **Settings > Font** replaces the player's 8×8 font. The built-in font is OpenCubicPlayer's `font8x8.inc.c`. Choose a TrueType (`.ttf`) or OpenType (`.otf`) font, or a `font8x8.inc.c` table. Outline fonts are drawn at 8 pixels without antialiasing, centred in each cell, in CP437 layout. Pixel fonts designed for 8 pixels look sharpest, and characters a font lacks show as blank. The app converts the font when you build. **Use built-in** goes back to the OpenCubicPlayer font. Collections (`.ttc`) are not supported.
- **Space**: the ROM is limited by its byte capacity, not a song count. The window shows the free space. A song is added only if the ROM can still hold it.
- **Drag .spc or .ssb files onto the window** to add them. If the songs do not fit, the first ones that fit are kept and the rest are reported. Switching ROM types never deletes songs.
- **Package all songs from same game** ignores ROM space when adding songs. Build writes one `.ssb` per game for the whole list, then asks before building a ROM from the songs that fit (Cancel or Build). If no song fits, only the `.ssb` files are written.
- **Select songs** opens a browser. Double-click a file to play it, use the tape-deck controls to play, pause, stop, and skip, and drag or use ADD TO ROM to add songs. Hover a file for its ID666 tag, and after 3 seconds for its size. The window is fixed-size. Now Playing sits above the tape-deck controls and scrolls when the tag is long.
- **Build .SFC** writes the ROM.
- Open an `.ssb` bank in **Select songs** (or from Finder) to browse and preview
  its songs. Bank versions 1-3 are supported, including shared RAM pages from the
  SPC Bank Compiler. The reader restores RAM and samples to their original
  addresses before playback. Select any subset and use **ADD TO ROM**, or drag
  individual bank songs or a complete bank to **Songs in ROM**. Imported songs
  are copied to playlist-owned temporary storage, so closing the browser is safe.
  Only selected songs are repackaged for the ROM; unused bank samples/pages are
  not carried along. The original `.ssb` is never modified.
  New banks retain usable per-song ID666 durations even when text tags are
  stripped. Songs with unknown timing still show the player's 2:30 fallback;
  that display value is not a measured song length.

## Compression

**Settings** (Command-comma) chooses the block codec for the ROM:

- **None**: every block is stored as it is. This is the largest ROM, but a song loads without any decoding, so preloads are fast. It is the default, and it is what the 512×224 player's build uses.
- **Auto**: each block is stored in whichever form is smallest (raw, LZSS or Exomizer).
- **LZSS**: built in, fast to decode.
- **Exomizer** (bundled, usually smaller, slower to build and load).

The **Use compression** checkbox in the main window is on for any codec other than None. Choosing None in Settings turns it off, and the last compressed codec is kept for when it is turned on again.

Each song is split into 1 KB blocks: its 64 KB APU RAM and 128-byte DSP block give
65 blocks. Every block is stored as zero, raw, LZSS, or Exomizer. Identical blocks
are stored once in the ROM, which is always on. The 65816 player decodes blocks
when a song loads. The **Analysis…** button shows the ROM space used, the encoding
of each block type, and any files that were skipped because they are not valid SPC.

The **Share identical data** and **Keep descriptive header tags** settings are saved
but have no effect yet. ROM builds always share identical blocks. `.ssb` packaging
always uses LZSS and keeps the header tags.

Different games can still have identical bytes, and tracks with the same game name
can differ. Sharing depends on the bytes, not on game names. No copyrighted sample
assets are included in tests.

## Tests

```sh
make test          # Python unit tests (codec, ROM map, driver hook); run from SnesCubicPlayer
```

Run `swift test` in this folder for the argument building, the `.ssb` reader, malformed maps, timing and
partial-bank imports. Hardware checks require Mesen (`make mesen MESEN=... ROM=...`).
The Mesen script runs the track-switch test. Nothing here tests real hardware.

## Notes

- The OpenCubicPlayer font `font8x8.inc.c` (`plFont88`) is taken unmodified from [mywave82/opencubicplayer](https://github.com/mywave82/opencubicplayer) `stuff/font8x8.inc.c`, under GPL-2.0. The licence text is in `Licenses/OpenCubicPlayer-GPL-2.0.txt` and the source link is in `Licenses/OpenCubicPlayer-NOTICE.txt`, both copied by `make app`.
- Playback uses [Game_Music_Emu](https://bitbucket.org/mpyne/game-music-emu/) (LGPL), vendored in `Sources/CGme`. See `Sources/CGme/LICENSE-GME.txt`.
- Exomizer 3.1.2 is bundled unmodified in the app for song packing (Zlib AND GPL-3.0-or-later with Bison exception). Its notice and source link are in `Licenses/EXOMIZER-NOTICE.txt`, which `make app` copies into `Contents/Resources/Licenses/`.
- 64tass 1.60.3243 is bundled unmodified to assemble the ROM (GPL-2.0, with LGPL-2.0/2.1 and my_getopt parts). Its notice, source link, and licence texts are in `Licenses/TASS64-NOTICE.txt` and `Licenses/TASS64-LICENSE-*.txt`, copied by `make app`.
- The Exomizer decruncher in SnesCubicPlayer derives from Lind's zlib-licensed `exodec.c`. The notice is in `SnesCubicPlayer/asm/exo_decrunch.s`.
