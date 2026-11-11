import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import dual_layer_font as font  # noqa: E402


class FontSheet(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.assets = font.build_font_assets(ROOT / "assets" / "fonts")

    def test_tile_count_fits_screen_map(self):
        self.assertEqual(len(self.assets.font_chr) % 32, 0)
        self.assertLessEqual(len(self.assets.font_chr) // 32, font.MAX_TILES)

    def test_lower_and_upper_case_map_to_different_tiles(self):
        self.assertNotEqual(self.assets.left_map[ord("a")], self.assets.left_map[ord("A")])
        self.assertNotEqual(self.assets.right_map[ord("z")], self.assets.right_map[ord("Z")])

    def test_punctuation_row_positions(self):
        # Row 4 (digits and marks) starts at tile 104 in the left layer; row 5 starts at 130.
        self.assertEqual(self.assets.left_map[ord("0")], 104)
        self.assertEqual(self.assets.left_map[ord("(")], 130)
        self.assertEqual(self.assets.left_map[ord("{")], 144)

    def test_space_is_blank_tile_in_both_layers(self):
        blank = len(self.assets.font_chr) // 32 - 1
        self.assertEqual(self.assets.left_map[ord(" ")], blank)
        self.assertEqual(self.assets.right_map[ord(" ")], blank)

    def test_palette_backdrop_is_light_grey(self):
        backdrop = int.from_bytes(self.assets.cgram[0:2], "little")
        r, g, b = backdrop & 31, (backdrop >> 5) & 31, (backdrop >> 10) & 31
        self.assertEqual((r, g, b), (25, 25, 25))
        self.assertGreater(r, 20)

    def test_sanitize_keeps_case_and_replaces_unsupported(self):
        cleaned, replaced = font.sanitize_text("Ab1&~")
        self.assertEqual(cleaned, "Ab1??")
        self.assertEqual(replaced, ["&", "~"])


class EncodeTile(unittest.TestCase):
    def test_fill_and_shadow_use_palette_indices_one_and_two(self):
        pixels = [(0, 0, 0, 0)] * 64
        pixels[0] = (*font.FILL_RGB, 255)
        pixels[1] = (*font.SHADOW_RGB, 255)
        encoded = font.encode_tile_4bpp(font.Tile(tuple(pixels)))
        # Pixel (0,0) is index 1 (bitplane 0); pixel (1,0) is index 2 (bitplane 1).
        self.assertEqual(encoded[0] & 0x80, 0x80)
        self.assertEqual(encoded[1] & 0x80, 0x00)
        self.assertEqual(encoded[0] & 0x40, 0x00)
        self.assertEqual(encoded[1] & 0x40, 0x40)


class ColourPresets(unittest.TestCase):
    def test_each_list_has_the_preset_count(self):
        for presets in (font.FILL_PRESETS, font.SHADOW_PRESETS, font.BACKDROP_PRESETS):
            self.assertEqual(len(presets), font.COLOR_PRESET_COUNT)

    def test_first_preset_is_the_default_colour(self):
        self.assertEqual(font.FILL_PRESETS[0], font.FILL_RGB)
        self.assertEqual(font.SHADOW_PRESETS[0], font.SHADOW_RGB)
        self.assertEqual(font.BACKDROP_PRESETS[0], font.BACKDROP_RGB)

    def test_preset_tables_are_bgr555_words(self):
        for presets in (font.FILL_PRESETS, font.SHADOW_PRESETS, font.BACKDROP_PRESETS):
            table = font.preset_table_bytes(presets)
            self.assertEqual(len(table), 2 * font.COLOR_PRESET_COUNT)
            for i in range(0, len(table), 2):
                self.assertLessEqual(table[i + 1] & 0x80, 0)

    def test_defaults_obey_the_colour_rule(self):
        backdrop = font.to_bgr555(font.BACKDROP_RGB)
        self.assertNotEqual(backdrop, font.to_bgr555(font.FILL_RGB))
        self.assertNotEqual(backdrop, font.to_bgr555(font.SHADOW_RGB))
        for fill, _ in font.PALETTE_SETS[1:]:
            self.assertNotEqual(backdrop, font.to_bgr555(fill))

    def test_every_backdrop_has_a_legal_cursor_preset(self):
        # The cursor cycle uses one index for fill and shadow, so each backdrop needs an index clear of both.
        for backdrop in font.BACKDROP_PRESETS:
            bgr = font.to_bgr555(backdrop)
            self.assertTrue(
                any(
                    font.to_bgr555(f) != bgr and font.to_bgr555(s) != bgr
                    for f, s in zip(font.FILL_PRESETS, font.SHADOW_PRESETS)
                )
            )

    def test_every_backdrop_has_a_legal_fill_and_shadow(self):
        # The step routines only advance while a candidate clashes, so each backdrop needs a non-clashing choice.
        for backdrop in font.BACKDROP_PRESETS:
            bgr = font.to_bgr555(backdrop)
            self.assertTrue(any(font.to_bgr555(f) != bgr for f in font.FILL_PRESETS))
            self.assertTrue(any(font.to_bgr555(s) != bgr for s in font.SHADOW_PRESETS))

    def test_every_fill_and_shadow_pair_leaves_a_legal_backdrop(self):
        for fill in font.FILL_PRESETS:
            for shadow in font.SHADOW_PRESETS:
                banned = {font.to_bgr555(fill), font.to_bgr555(shadow)}
                self.assertTrue(any(font.to_bgr555(b) not in banned for b in font.BACKDROP_PRESETS))


class HandCursor(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.hand = font.build_hand_assets(ROOT / "assets" / "HandCursor.png")

    @staticmethod
    def _pixel(chr_bytes, tile, x, y):
        base = tile * 32
        value = 0
        for plane in range(4):
            offset = base + (plane // 2) * 16 + y * 2 + plane % 2
            value |= ((chr_bytes[offset] >> (7 - x)) & 1) << plane
        return value

    def test_four_8x8_tiles_are_stored(self):
        self.assertEqual(len(self.hand.hand_chr), font.HAND_CHR_BYTES)
        self.assertEqual(len(self.hand.obj_cgram), 2 * font.OBJ_PALETTE_ENTRIES)

    def test_palette_entry_zero_is_transparent(self):
        self.assertEqual(self.hand.obj_cgram[0:2], b"\x00\x00")

    def test_fingertip_pixel_is_opaque(self):
        # Sprite pixel (15, 4) is tile 1 (top right) at local (7, 4).
        self.assertNotEqual(self._pixel(self.hand.hand_chr, 1, 7, 4), 0)


if __name__ == "__main__":
    unittest.main()
