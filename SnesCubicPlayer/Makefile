MODE ?= hirom
SPC_DIR ?=
OUT ?= build/SnesCubicPlayer_$(if $(filter exhirom,$(MODE)),ExHiROM,HiROM).sfc
OCP_OUT ?= build/OCPExperimental_HiROM.sfc
OCP_FONT ?= assets/fonts/font8x8.inc.c
PYTHON ?= python3

.PHONY: test rom ocp-rom mesen clean

test:
	$(PYTHON) -m unittest tests/test_lzss_codec.py tests/test_rom_map.py tests/test_driver_hook.py tests/test_dual_layer_font.py tests/test_compression_label.py tests/test_ocp_font.py tests/test_ocp_ui.py tests/test_spc_bands.py tests/test_bios_boot.py tests/test_gfx_scene.py

# Usage: make rom SPC_DIR=/path/to/spcs [MODE=hirom|exhirom]
rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spc/folder" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode $(MODE) --fit-first --out "$(OUT)"

# Experimental OCP-style ROM. Uses the bundled OpenCubicPlayer font unless OCP_FONT points elsewhere.
# Blocks are stored raw (--codec none, about 2.6 MB): a preload only copies data, so
# the player never stalls while the next song is staged. Compressed blocks decode slowly.
ocp-rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spcs" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode hirom --fit-first --codec none --ocp-font "$(OCP_FONT)" --out "$(OCP_OUT)"

# Headless Mesen boot and playback check. Needs MESEN and ROM variables.
mesen:
	@test -n "$(MESEN)" -a -n "$(ROM)" || (echo "Set MESEN=<Mesen binary> ROM=<file.sfc>" && exit 1)
	"$(MESEN)" --testRunner tests/mesen/switch_songs.lua "$(ROM)" --timeout=300 --enableStdout --snes.disableFrameSkipping=true --doNotSaveSettings

clean:
	rm -rf build/cache build/assets.s build/OCPExperimental_HiROM.sfc tests/__pycache__ tools/__pycache__
