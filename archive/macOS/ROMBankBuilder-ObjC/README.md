# ROM Bank Builder (Objective-C, Mac OS X Tiger)

A PowerPC port of the Swift `ROMBankBuilder` app for Mac OS X 10.4 Tiger. It
builds the same ROMs as the Swift app by calling `tools/build_rom.py`.

## Building on Tiger (10.4.11, Xcode 2.5)

Requirements:

- Xcode 2.5 (gcc 4.0.1, 10.4u SDK)
- Python 3 (see below)
- `64tass` on `PATH`

```sh
make test   # self-tests (ID666 parsing, bank names, manifest JSON, song adding)
make        # build/ROMBankBuilder.app
```

`-fobjc-exceptions` is required in `CFLAGS` because gcc 4.0 needs it for `@try`.

## Runtime setup

- The project is expected at `~/SNES-SPC-Player/snes-mode5-interlace`.
- Python 3 is found from the `PythonPath` default first, then common locations,
  then `PATH`. Set it with, for example:
  `defaults write com.distrohopper.ROMBankBuilder PythonPath /path/to/python3`
- GUI-launched apps only see `/usr/local/bin` and the system PATH, so put
  `64tass` in `/usr/local/bin` (for example as a symlink).

## Verification

A ROM built through the app path (`BankStore` → `ROMGenerator` → `build_rom.py`)
matched the direct `build_rom.py` build byte-for-byte on Tiger and on macOS
(SHA-256 identical), for a four-song ExHiROM build.

## Layout

- `src/Song.*`: ID666 header parsing
- `src/BankStore.*`: banks, names, validation, background build
- `src/ROMGenerator.*`: manifest JSON and `build_rom.py` invocation
- `src/BankBoxView.*`, `src/MainController.*`, `src/main.m`: GUI
- `tests/selftest.m`: self-tests (`make test`)
