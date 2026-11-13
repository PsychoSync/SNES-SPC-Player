"""Layout checks for the CUBIC scene data (tools/gfx_scene.py) that the 65816 code depends on."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))

import gfx_scene as gs  # noqa: E402


class CubicSceneDataTests(unittest.TestCase):
    def setUp(self):
        self.payload, self.offsets = gs.load_payload()

    def part(self, name, size):
        start = self.offsets[name]
        return self.payload[start:start + size]

    def test_committed_bank_fits_and_parts_are_aligned(self):
        self.assertLessEqual(len(self.payload), 0x10000)
        self.assertEqual(self.offsets["dice"], 0)
        self.assertEqual(self.offsets["logo_obj"], gs.DICE_FRAMES * gs.DICE_FRAME_BYTES)
        # Templates are addressed as GFX_FLOOR_TPL + index * 256, so the base must be aligned.
        self.assertEqual(self.offsets["floor_tpl"] % 256, 0)

    def test_vofs_table_is_direct_hdma_with_13_bit_offsets(self):
        vofs = self.part("vofs_base", gs.LINES * 3 + 1)
        for line in range(gs.LINES):
            self.assertEqual(vofs[line * 3], 1)
            offset = int.from_bytes(vofs[line * 3 + 1:line * 3 + 3], "little")
            self.assertLessEqual(offset, 0x1FFF)
        self.assertEqual(vofs[-1], 0)
        # The sky lines have no floor, so their offset is zero.
        for line in range(gs.HORIZON + 1):
            self.assertEqual(int.from_bytes(vofs[line * 3 + 1:line * 3 + 3], "little"), 0)

    def test_matrix_a_stays_within_positive_8_8_range(self):
        matrix = self.part("hdma_a", gs.LINES * 3 + 1)
        for line in range(gs.LINES):
            self.assertLessEqual(int.from_bytes(matrix[line * 3 + 1:line * 3 + 3], "little"), 0x7FFF)

    def test_fade_table_darkens_the_floor_towards_the_horizon(self):
        fade = self.part("hdma_fade", gs.LINES * 2 + 1)
        values = []
        for line in range(gs.LINES):
            self.assertEqual(fade[line * 2], 1)
            self.assertEqual(fade[line * 2 + 1] & 0xE0, 0xE0)   # all three components
            values.append(fade[line * 2 + 1] & 0x1F)
        self.assertEqual(fade[-1], 0)
        self.assertEqual(values[:gs.HORIZON + 1], [0] * (gs.HORIZON + 1))
        self.assertEqual(values[gs.HORIZON + 1], gs.FADE_DARK)
        self.assertEqual(values[-1], 0)
        self.assertEqual(values[gs.HORIZON + 1:], sorted(values[gs.HORIZON + 1:], reverse=True))

    def test_tile_4bpp_uses_snes_plane_order(self):
        pixels = [[0] * 8 for _ in range(8)]
        pixels[0][0] = 1      # plane 0 of the top-left pixel
        pixels[0][1] = 8      # plane 3 of the second pixel of row 0
        tile = gs.tile_4bpp(pixels)
        self.assertEqual(tile[0], 0x80)
        self.assertEqual(tile[1], 0x00)
        self.assertEqual(tile[16], 0x00)
        self.assertEqual(tile[17], 0x40)

    def test_logo_names_match_the_three_sprites(self):
        self.assertEqual(gs.logo_name_tile(0), (0, 0, 0))
        self.assertEqual(gs.logo_name_tile(8), (1, 0, 0))
        self.assertEqual(gs.logo_name_tile(16), (0, 0, 1))
        self.assertEqual(gs.logo_name_tile(128), (2, 0, 0))
        self.assertEqual(gs.logo_name_tile(136), (None, 0, 0))

    def test_floor_uses_two_flat_characters_and_few_templates(self):
        char_map = [[(row + column // 4) & 1 for column in range(128)] for row in range(128)]
        indices, templates = gs.floor_rows(char_map)
        self.assertLessEqual(len(templates), gs.FLOOR_TEMPLATES)
        self.assertEqual(len(indices), gs.FLOOR_ROWS)
        # Row 0 holds the characters in its high bytes: 1 for characters 0 and 2 for character 1.
        self.assertEqual(templates[indices[0]][1], 1)
        self.assertEqual(templates[indices[0]][2 * 64 + 1], 2)


if __name__ == "__main__":
    unittest.main()
