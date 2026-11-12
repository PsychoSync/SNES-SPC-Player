import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import bios_boot
from dual_layer_font import read_png_rgba
from lzss_codec import BLOCK_SIZE, lzss_decode_block


class BiosBootAssetsTest(unittest.TestCase):
    def test_screen_pairs_reconstruct_all_lines(self):
        font, pairs, screen, _ = bios_boot.build_bios_assets()
        self.assertEqual(len(font), 95 * 16)
        self.assertEqual(len(screen), 32 * 14)
        self.assertLessEqual(len(pairs), 512)
        rows = []
        for offset in range(0, len(screen), 32):
            chars = bytearray()
            for index in screen[offset:offset + 32]:
                chars.extend(value + 32 for value in pairs[index * 2:index * 2 + 2])
            rows.append(chars.decode("ascii"))
        self.assertEqual(rows, [line.ljust(64) for line in bios_boot.LINES])

    def test_invalid_layout_is_rejected(self):
        with patch.object(bios_boot, "LINES", ("x" * 65,) + ("",) * 13):
            with self.assertRaisesRegex(ValueError, "invalid BIOS screen line"):
                bios_boot.build_bios_assets()
        with patch.object(bios_boot, "LINES", ("\N{SNOWMAN}",) + ("",) * 13):
            with self.assertRaisesRegex(ValueError, "invalid BIOS screen line"):
                bios_boot.build_bios_assets()

    def test_animation_counts_memory_then_runs_each_check(self):
        _, pairs, screen, compressed = bios_boot.build_bios_assets()
        animation = bytearray()
        for _ in range(2):
            block, consumed = lzss_decode_block(compressed)
            animation.extend(block)
            compressed = compressed[consumed:]
        self.assertEqual(compressed, b"")
        rows = [bytearray(screen[i:i + 32]) for i in range(0, len(screen), 32)]
        updates = []
        offset = 0
        while animation[offset]:
            delay = animation[offset]
            address = int.from_bytes(animation[offset + 1:offset + 3], "little") - 0x3000
            row, col = divmod(address, 64)
            count = animation[offset + 3]
            self.assertLessEqual(col + count, 32)
            rows[row][col:col + count] = animation[offset + 4:offset + 4 + count]
            text = bytes(value + 32 for index in rows[row]
                         for value in pairs[index * 2:index * 2 + 2]).decode("ascii").rstrip()
            updates.append((row, text, delay))
            offset += 4 + count
        expected = [(4, f" Memory Test : {value:4}K", 1) for value in range(1, 129)]
        expected.append((4, " Memory Test :  128K OK", 12))
        for row, label in ((6, " Detecting SPC700 audio"),
                           (7, " Initializing music player"),
                           (8, " I am not an atomic playboy")):
            expected.append((row, label, 18))
            expected.extend((row, label.ljust(28) + "." * count, 3) for count in range(1, 11))
            expected.append((row, label.ljust(28) + "." * 10 + " OK", 3))
        self.assertEqual(updates, expected)
        finished = [text for row, text, _ in updates if row in (6, 7, 8) and text.endswith("OK")]
        self.assertEqual({text.index("OK") for text in finished}, {39})
        self.assertEqual(bios_boot.LINES[9], "")
        self.assertEqual(bios_boot.LINES[11], "")
        self.assertEqual(bios_boot.LINES[13], " SNES-CUBIC-PLAYER / 512x224")

    def test_artwork_tiles_preserve_pixels_and_positions(self):
        compressed = bios_boot.build_bios_art()
        blocks = []
        while len(blocks) < 10:
            block, consumed = lzss_decode_block(compressed)
            blocks.append(block)
            compressed = compressed[consumed:]
        self.assertEqual(compressed, b"")
        data = b"".join(blocks)
        tiles, tilemap = data[:8192], data[8192:]
        self.assertEqual(len(tilemap), 2 * 32 * 32)

        def pixel(x, y):
            entry = int.from_bytes(tilemap[((y // 8) * 32 + x // 16) * 2:
                                           ((y // 8) * 32 + x // 16) * 2 + 2], "little")
            self.assertEqual(entry & 0xFC00, 0x0400)
            tile = (entry & 0x3FF) + (x % 16) // 8
            start = tile * 32 + (y % 8) * 2
            bit = 7 - x % 8
            return ((tiles[start] >> bit) & 1) | (((tiles[start + 1] >> bit) & 1) << 1)

        colors = {(19, 19, 19): 1, (31, 31, 0): 2, (0, 31, 0): 3}
        for name, x0 in (("leftbanner.png", 0), ("EnergySC.png", 384)):
            width, height, rgba = read_png_rgba(bios_boot.ART / name)
            for y in range(height):
                for x in range(width):
                    offset = (y * width + x) * 4
                    r, g, b, alpha = rgba[offset:offset + 4]
                    rgb = (r >> 3, g >> 3, b >> 3)
                    expected = colors[rgb] if alpha and rgb != (0, 0, 0) else 0
                    self.assertEqual(pixel(x0 + x, y), expected, (name, x, y))
        for x, y in ((43, 0), (383, 0), (0, 53), (384, 79), (511, 223)):
            self.assertEqual(pixel(x, y), 0)


if __name__ == "__main__":
    unittest.main()
