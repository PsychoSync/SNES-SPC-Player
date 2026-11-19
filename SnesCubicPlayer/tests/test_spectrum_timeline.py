import re
import math
import struct
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import build_rom as br  # noqa: E402
import spc_timeline  # noqa: E402
import spc_accurate
import spc_bands


def asm_constants() -> dict[str, int]:
    """Every `NAME = $hex` definition in the assembly sources."""
    found = {}
    for path in list((ROOT / "asm").glob("*.s")) + list((ROOT / "asm").glob("*.inc")):
        for line in path.read_text(errors="ignore").splitlines():
            m = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*\$([0-9A-Fa-f]+)\b", line)
            if m:
                found.setdefault(m.group(1), int(m.group(2), 16))
    return found


class AsmLayoutTest(unittest.TestCase):
    def test_wram_variables_do_not_share_an_address(self):
        # Two names on one address silently share a byte (the spectrum timeline once overlapped GX_DY).
        names_at: dict[int, set[str]] = {}
        for name, addr in asm_constants().items():
            if 0x0200 <= addr < 0x2000:
                names_at.setdefault(addr, set()).add(name)
        clashes = {hex(a): sorted(n) for a, n in names_at.items() if len(n) > 1}
        self.assertEqual(clashes, {})

    def test_record_offsets_used_by_the_player_match_the_builder(self):
        consts = asm_constants()
        self.assertEqual(consts["REC_SPEC"], br.REC_SPEC_OFFSET)
        self.assertEqual(consts["REC_SPEC_N"], br.REC_SPEC_N_OFFSET)
        self.assertEqual(consts["REC_SPEC_KIND"], br.REC_SPEC_KIND_OFFSET)


class TimelinePackingTest(unittest.TestCase):
    def test_stereo_fft_record_keeps_large_timeline_and_correct_entry_count(self):
        timeline = bytes(i % 256 for i in range(4500 * 29))
        song = br.Song(path=Path("synthetic.spc"), regs=bytes(7), title="Synthetic".ljust(32),
                       ram_kb=1, blocks=[(br.MODE_ZERO, b"")] * 65,
                       timeline=timeline, spectrum_kind=1)
        records, blobs = br.layout([song], br.HIROM)
        rec = records[0]
        self.assertEqual(rec[br.REC_SPEC_KIND_OFFSET], 1)
        self.assertEqual(int.from_bytes(rec[br.REC_SPEC_N_OFFSET:br.REC_SPEC_N_OFFSET + 2], "little"), 4500)
        self.assertEqual(blobs[0][1], timeline)
        self.assertEqual(int.from_bytes(rec[br.REC_SPEC_OFFSET:br.REC_SPEC_OFFSET + 3], "little"),
                         br.cpu_address(blobs[0][0]))

    def test_entry_puts_even_voice_in_the_high_nibble(self):
        self.assertEqual(spc_timeline.pack_entry([1, 2, 3, 4, 5, 6, 7, 15]),
                         bytes([0x12, 0x34, 0x56, 0x7F]))


class PcmSpectrumTest(unittest.TestCase):
    def analyse(self, pcm):
        return spc_accurate.spectrum(
            pcm, spc_bands.EDGES, spc_bands.FULL_SCALE_AMP, spc_bands.RANGE_DB)

    def test_silence_and_dc_are_completely_off(self):
        for sample in (0, 10000, -10000):
            self.assertEqual(self.analyse(struct.pack("<hh", sample, sample) * 2048), bytes(29))

    def test_stereo_tones_have_independent_frequency_bands(self):
        pcm = b"".join(struct.pack("<hh", round(12000 * math.sin(2 * math.pi * 1000 * i / 32000)),
                                  round(12000 * math.sin(2 * math.pi * 8000 * i / 32000)))
                       for i in range(2048))
        packed = self.analyse(pcm)
        left, right = [v >> 4 for v in packed], [v & 15 for v in packed]
        lpeak, rpeak = max(range(29), key=left.__getitem__), max(range(29), key=right.__getitem__)
        self.assertLessEqual(spc_bands.EDGES[lpeak], 1000)
        self.assertGreaterEqual(spc_bands.EDGES[lpeak + 1], 1000)
        self.assertLessEqual(spc_bands.EDGES[rpeak], 8000)
        self.assertGreaterEqual(spc_bands.EDGES[rpeak + 1], 8000)
        self.assertNotEqual(lpeak, rpeak)
        self.assertEqual(left[rpeak], 0)
        self.assertEqual(right[lpeak], 0)

    def test_live_envelope_with_silent_brr_has_no_spectrum_and_cache_is_reusable(self):
        ram = bytearray(65536)
        ram[0x200:0x202] = b"\x2f\xfe"
        ram[:4] = b"\x00\x10\x00\x10"
        ram[0x1000] = 3                  # a looping BRR block of zeros
        dsp = bytearray(128)
        dsp[0] = dsp[1] = dsp[7] = dsp[0x0C] = dsp[0x1C] = 127
        dsp[3], dsp[0x4C], dsp[0x6C] = 0x10, 1, 0x20
        regs = b"\x00\x02\x00\x00\x00\x00\xff"
        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(spc_timeline, "CACHE", Path(directory)), \
                mock.patch("spc_accurate.ipl_rom", return_value=bytes(64)):
            with spc_accurate.Emulator(spc_accurate.file_from_parts(bytes(ram), bytes(dsp), regs)) as emu:
                for _ in range(4):
                    emu.frame()
                self.assertGreater(emu.state()[0x10108], 0)
            result = spc_timeline.build_spectrum(bytes(ram), bytes(dsp), regs, 1)
            self.assertEqual(result, bytes(29 * 15))
            with mock.patch("spc_accurate.Emulator", side_effect=AssertionError("cache not used")):
                self.assertEqual(spc_timeline.build_spectrum(bytes(ram), bytes(dsp), regs, 1), result)

    def test_invalid_spectrum_parameters_are_rejected(self):
        with self.assertRaises(ValueError):
            self.analyse(bytes(100))
        with self.assertRaises(ValueError):
            spc_accurate.spectrum(bytes(8192), spc_bands.EDGES, float("nan"), 42)


if __name__ == "__main__":
    unittest.main()
