# SNES SPC Player

Build a 4 MB HiROM from your own `.spc` files with [SNES SPC Player Builder 1.4](https://github.com/PsychoSync/SNES-SPC-Player/releases/tag/v1.4) for macOS 13+ (Intel and Apple silicon).

- **512×224 player:** animated BIOS-style boot, spectrum panel, expandable song and playlist views, and a replaceable font.
- **Select** toggles the spectrum and expanded lists. **X + Start** opens the Mode 7 scene: **Up/Down** browse, **A** plays, and **Left/Right** steer. The list stays still until you browse; the selected title is blue. **Select** exits.
- **X + Select** ...Does something... **Select** exits; **L/R** still skip tracks.
- **SSPB** previews `.spc` and `.ssb` files, reports byte-based ROM capacity, and offers raw, Auto, LZSS and Exomizer codecs.

Playback controls (volume, song skip, pause) depend on the SPC driver. Each game developer made their own custom sound driver back in the snes days, Konami, Square, Capcom, Kemco, Interplay (infamously) etc..., so support for playback controls depends on knowing how each developer implemented these features and if they even did. Here is a list of known sound drivers: [https://vgmpf.com/Wiki/index.php?title=Super_Famicom/Super_NES_Sound_Driver_List]. So a lot of reverse engineering would have to be done to make this work 100% with all games. It is a work in progress, i want to support as many as possible. So in the meantime, unsupported songs may require resetting the console to switch tracks.

No music files or prefilled ROMs are distributed. Use SPC dumps you are entitled to use.

See the [builder guide](SnesCubicPlayer/macOS/SFCBuilder/README.md) for setup or the [player guide](SnesCubicPlayer/README.md) for command-line builds and driver details.
