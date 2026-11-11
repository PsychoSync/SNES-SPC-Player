MODE ?= hirom
SPC_DIR ?=
OUT ?= build/SnesCubicPlayer_$(if $(filter exhirom,$(MODE)),ExHiROM,HiROM).sfc
PYTHON ?= python3

.PHONY: test rom mesen clean

test:
	$(PYTHON) -m unittest tests/test_lzss_codec.py tests/test_rom_map.py tests/test_driver_hook.py tests/test_dual_layer_font.py tests/test_compression_label.py

# Usage: make rom SPC_DIR=/path/to/spcs [MODE=hirom|exhirom]
rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spc/folder" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode $(MODE) --fit-first --out "$(OUT)"

# Headless Mesen boot and playback check. Needs MESEN and ROM variables.
mesen:
	@test -n "$(MESEN)" -a -n "$(ROM)" || (echo "Set MESEN=<Mesen binary> ROM=<file.sfc>" && exit 1)
	"$(MESEN)" --testRunner tests/mesen/switch_songs.lua "$(ROM)" --timeout=300 --enableStdout --snes.disableFrameSkipping=true --doNotSaveSettings

clean:
	rm -rf build/cache build/assets.s tests/__pycache__ tools/__pycache__
