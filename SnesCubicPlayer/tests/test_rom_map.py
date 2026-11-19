import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import build_rom as br  # noqa: E402


class CpuAddress(unittest.TestCase):
    def test_low_region_maps_to_upper_banks(self):
        self.assertEqual(br.cpu_address(0x10000), 0xC10000)
        self.assertEqual(br.cpu_address(0x3FFFFF), 0xFFFFFF)

    def test_second_region_maps_to_banks_41_to_7d(self):
        self.assertEqual(br.cpu_address(0x410000), 0x410000)
        self.assertEqual(br.cpu_address(0x7DFFFF), 0x7DFFFF)


class Placement(unittest.TestCase):
    def test_large_bank_local_payload_is_rejected_instead_of_hanging(self):
        with self.assertRaises(br.RomOverflow):
            br._place(0x10000, 0x10001, br.HIROM.free)

    def test_linear_timeline_crosses_banks_but_not_reserved_ranges(self):
        self.assertEqual(br._place(0x1FFF0, 130500, br.HIROM.free, bank_local=False), 0x1FFF0)
        ranges = ((0x10000, 0x20000), (0x30000, 0x40000))
        self.assertEqual(br._place(0x1FFF0, 32, ranges, bank_local=False), 0x30000)
        with self.assertRaises(br.RomOverflow):
            br._place(0x1FFF0, 0x10001, ranges, bank_local=False)

    def test_skips_bank_crossing(self):
        self.assertEqual(br._place(0x1FFF0, 32, br.HIROM.free), 0x20000)

    def test_exhirom_jumps_past_code_bank_to_second_region(self):
        self.assertEqual(br._place(0x3FFFF0, 32, br.EXHIROM.free), 0x410000)

    def test_overflow_when_no_space_left(self):
        with self.assertRaises(br.RomOverflow):
            br._place(0x7DFFF0, 32, br.EXHIROM.free)


class MapDefinitions(unittest.TestCase):
    def test_free_ranges_avoid_code_header_and_wram_banks(self):
        for m in br.MAPS.values():
            code_end = m.code_base + br.CODE_SIZE
            for lo, hi in m.free:
                self.assertLess(lo, hi)
                self.assertFalse(lo < code_end and m.code_base < hi, m.name)
                self.assertLessEqual(hi, m.rom_size)
                for bank in {lo >> 16, (hi - 1) >> 16}:
                    self.assertNotIn(bank, (0x40, 0x7E, 0x7F), m.name)

    def test_capacity_excludes_code_region(self):
        self.assertEqual(sum(hi - lo for lo, hi in br.HIROM.free), 0x3F0000)
        self.assertEqual(sum(hi - lo for lo, hi in br.EXHIROM.free), 0x7C0000)


class HeaderPatch(unittest.TestCase):
    def test_exhirom_header_bytes(self):
        m = br.EXHIROM
        rom = br.compose_rom(bytes(br.CODE_SIZE), [], [], m)
        self.assertEqual(len(rom), m.rom_size)
        base = m.code_base - 0x8000
        self.assertEqual(rom[base + 0xFFD5], 0x25)
        self.assertEqual(rom[base + 0xFFD7], 0x0D)

    def test_hirom_header_bytes(self):
        m = br.HIROM
        rom = br.compose_rom(bytes(br.CODE_SIZE), [], [], m)
        self.assertEqual(len(rom), m.rom_size)
        self.assertEqual(rom[0xFFD5], 0x21)
        self.assertEqual(rom[0xFFD7], 0x0C)


if __name__ == "__main__":
    unittest.main()
