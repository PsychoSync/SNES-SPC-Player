MODE ?= hirom
CODEC ?= lzss
SPC_DIR ?=
OUT ?= build/SnesCubicPlayer_$(if $(filter exhirom,$(MODE)),ExHiROM,HiROM).sfc
OCP_OUT ?= build/OCPExperimental_$(if $(filter exhirom,$(MODE)),ExHiROM,HiROM).sfc
OCP_EXP_OUT ?= build/OCP_Experimental_$(if $(filter exhirom,$(MODE)),ExHiROM,HiROM).sfc
OCP_ADAPT_OUT ?= build/OCP_Adaptive_$(if $(filter exhirom,$(MODE)),ExHiROM,HiROM).sfc
OCP_CONTROLLED_OUT ?= build/OCP_Adaptive_Controlled_$(if $(filter exhirom,$(MODE)),ExHiROM,HiROM).sfc
OCP_NATIVE_OUT ?= build/OCP_Native_Reset_Experimental_$(if $(filter exhirom,$(MODE)),ExHiROM,HiROM).sfc
OCP_FF4_OUT ?= build/OCP_FF4_Service_Experimental_$(if $(filter exhirom,$(MODE)),ExHiROM,HiROM).sfc
OCP_FONT ?= assets/fonts/font8x8.inc.c
PYTHON ?= python3

.PHONY: test rom ocp-rom ocp-exp-rom ocp-adaptive-rom ocp-controlled-rom ocp-native-rom ocp-ff4-rom mesen clean

test:
	$(PYTHON) -m unittest tests/test_lzss_codec.py tests/test_rom_map.py tests/test_driver_hook.py tests/test_hook_audio.py tests/test_spectrum_timeline.py tests/test_spc_replay.py tests/test_dual_layer_font.py tests/test_compression_label.py tests/test_ocp_font.py tests/test_ocp_ui.py tests/test_spc_bands.py tests/test_bios_boot.py tests/test_gfx_scene.py
	$(PYTHON) -m unittest tests/test_spc_families.py tests/test_spc_native.py tests/test_spc_services.py tests/test_spc_sequence.py tests/test_spc_capture.py tests/test_spc_archive.py tests/test_spc_experiments.py tests/test_spc_inspect.py

# Usage: make rom SPC_DIR=/path/to/spcs [MODE=hirom|exhirom]
rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spc/folder" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode $(MODE) --fit-first --out "$(OUT)"

# Current player ROM. Uses the bundled OpenCubicPlayer font unless OCP_FONT points elsewhere.
# LZSS by default; CODEC=none keeps raw staging, CODEC=exomizer selects Exomizer.
# HiROM by default; --fit-first excludes trailing songs that do not fit.
ocp-rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spcs" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode $(MODE) --fit-first --codec $(CODEC) --hook-policy release --ocp-font "$(OCP_FONT)" --out "$(OCP_OUT)"

# Experimental build: same ROM, but driver hooks use the audio gate (tools/hook_audio.py) and
# tools/hook_sites_audio.json. Each song is checked for about 30 s of audio per candidate, so the
# build takes several minutes. HiROM may fit fewer songs than the full collection.
ocp-exp-rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spcs" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode $(MODE) --fit-first --codec $(CODEC) --hook-policy audio --ocp-font "$(OCP_FONT)" --out "$(OCP_EXP_OUT)"

# Opt-in compatibility pipeline; neither the safe nor the previous experimental ROM is replaced.
ocp-adaptive-rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spcs" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode $(MODE) --fit-first --codec $(CODEC) --hook-policy adaptive --ocp-font "$(OCP_FONT)" --out "$(OCP_ADAPT_OUT)"

# Exclude unsupported originals so the selectable collection has no known control dead ends.
ocp-controlled-rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spcs" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode $(MODE) --fit-first --codec $(CODEC) --hook-policy adaptive --require-controls --ocp-font "$(OCP_FONT)" --out "$(OCP_CONTROLLED_OUT)"

# Reset-only Kart/Fox native uploaders; separate from all existing policy outputs.
ocp-native-rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spcs" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode $(MODE) --fit-first --codec $(CODEC) --hook-policy native-experimental --require-controls --ocp-font "$(OCP_FONT)" --out "$(OCP_NATIVE_OUT)"

ocp-ff4-rom:
	@test -n "$(SPC_DIR)" || (echo "Set SPC_DIR=/path/to/spcs" && exit 1)
	mkdir -p build
	$(PYTHON) tools/build_rom.py "$(SPC_DIR)" --mode $(MODE) --fit-first --codec $(CODEC) --hook-policy ff4-experimental --require-controls --ocp-font "$(OCP_FONT)" --out "$(OCP_FF4_OUT)"

# Headless Mesen boot and playback check. Needs MESEN and ROM variables.
mesen:
	@test -n "$(MESEN)" -a -n "$(ROM)" || (echo "Set MESEN=<Mesen binary> ROM=<file.sfc>" && exit 1)
	"$(MESEN)" --testRunner tests/mesen/switch_songs.lua "$(ROM)" --timeout=300 --enableStdout --snes.disableFrameSkipping=true --doNotSaveSettings

clean:
	rm -rf build/cache build/assets.s build/OCPExperimental_ExHiROM.sfc tests/__pycache__ tools/__pycache__
