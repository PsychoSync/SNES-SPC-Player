import importlib.util
import struct
import unittest
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("build_rom", ROOT / "tools/build_rom.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class AssetTest(unittest.TestCase):
    def test_subtile_masks_keep_every_pixel(self):
        source = Image.new("1", (18, 13))
        for x, y in ((0, 0), (17, 0), (3, 5), (8, 8), (17, 12)):
            source.putpixel((x, y), 1)
        for sy in range(8):
            for sx in range(8):
                with self.subTest(sx=sx, sy=sy):
                    data, cols, rows = builder.shifted_tiles(source, sx, sy)
                    result = Image.new("1", (cols * 8, rows * 8))
                    for ty in range(rows):
                        for tx in range(cols):
                            for y in range(8):
                                byte = data[(ty * cols + tx) * 8 + y]
                                for x in range(8):
                                    result.putpixel((tx * 8 + x, ty * 8 + y),
                                                    (byte >> (7 - x)) & 1)
                    expected = Image.new("1", result.size)
                    expected.paste(source, (sx, sy))
                    self.assertEqual(result.tobytes(), expected.tobytes())

    def test_resizing_preserves_clouds_and_horizon(self):
        sheet = Image.open(builder.SHEET)
        for name, mask in builder.make_masks(sheet).items():
            with self.subTest(asset=name):
                self.assertIsNotNone(mask.getbbox())
        ground = builder.sheet_mask(sheet, (2, 54, 602, 66), (512, 6),
                                    preserve_lines=True)
        self.assertTrue(any(all(ground.getpixel((x, y)) for x in range(512))
                            for y in range(6)), "resizing erased the horizon")

    def test_hirom_header_and_checksum(self):
        rom = (ROOT / "build/TRexRunner_HiROM.sfc").read_bytes()
        self.assertEqual(len(rom), 512 * 1024)
        self.assertEqual(rom[0xffd5], 0x21)
        self.assertEqual(rom[0xffd7], 9)
        complement, checksum = struct.unpack_from("<HH", rom, 0xffdc)
        self.assertEqual(complement ^ checksum, 0xffff)
        self.assertEqual(sum(rom) & 0xffff, checksum)
        reset, = struct.unpack_from("<H", rom, 0xfffc)
        self.assertGreaterEqual(reset, 0x8000)
        self.assertLess(reset, 0xffc0)


if __name__ == "__main__":
    unittest.main()
