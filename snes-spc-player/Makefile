PYTHON ?= python3
ASSEMBLER ?= 64tass
SPC ?=

.PHONY: inspect test prepare build clean

inspect:
	@test -n "$(SPC)" || (echo "Set SPC to an SPC file path, e.g. make inspect SPC=/path/to/file.spc" >&2; exit 2)
	$(PYTHON) tools/inspect_spc.py "$(SPC)"

prepare:
	@test -n "$(SPC)" || (echo "Set SPC to an SPC file path, e.g. make prepare SPC=/path/to/file.spc" >&2; exit 2)
	$(PYTHON) tools/prepare_spc.py "$(SPC)"

build:
	$(PYTHON) tools/build_rom.py --assembler "$(ASSEMBLER)"

test:
	$(PYTHON) -m unittest discover -s tests -v

clean:
	rm -rf build
