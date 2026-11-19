PYTHON ?= python3
MESEN ?= Mesen

.PHONY: rom test mesen
rom:
	$(PYTHON) tools/build_rom.py

test: rom
	$(PYTHON) -m unittest discover -s tests -p 'test_*.py'

mesen: rom
	$(PYTHON) tests/run_mesen.py --mesen "$(MESEN)"
