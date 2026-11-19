# SNES SPC Player

Build a 4 MB HiROM from your own `.spc` files with [SNES SPC Player Builder 1.4](https://github.com/PsychoSync/SNES-SPC-Player/releases/tag/v1.4) for macOS 13+ (Intel and Apple silicon).

- **512×224 player:** animated BIOS-style boot, spectrum panel, expandable song and playlist views, and a replaceable font.
- **Select** toggles the spectrum and expanded lists. **X + Start** opens the Mode 7 scene: **Up/Down** browse, **A** plays, and **Left/Right** steer. The list stays still until you browse; the selected title is blue. **Select** exits.
- **X + Select** opens the hidden T-Rex game from the player. **Select** exits; **L/R** still skip tracks.
- **SSPB** previews `.spc` and `.ssb` files, reports byte-based ROM capacity, and offers raw, Auto, LZSS and Exomizer codecs.

Extract the app and place it in the [matching source checkout](https://github.com/PsychoSync/SNES-SPC-Player/archive/refs/tags/v1.4.zip), alongside this README. Install Python 3.10+ and open the app. It bundles its build tools; normal ROM builds need neither Pillow nor an IPL dump. The optional prerecorded FFT spectrum needs a locally supplied IPL and a C++ toolchain. Playback controls depend on the SPC driver; unsupported songs may require resetting the console to switch tracks.

No music files or prefilled ROMs are distributed. Use SPC dumps you are entitled to use.

See the [builder guide](SnesCubicPlayer/macOS/SFCBuilder/README.md) for setup or the [player guide](SnesCubicPlayer/README.md) for command-line builds and driver details.
