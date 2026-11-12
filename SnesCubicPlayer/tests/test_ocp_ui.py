import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import ocp_ui as ui  # noqa: E402


class Palettes(unittest.TestCase):
    def test_styles_never_collide_in_cgram(self):
        words = ui.cgram_words()
        for style, (q, p) in enumerate(ui.STYLE_PALETTES):
            fg, bg = (ui.bgr555(c) for c in ui.STYLE_RGB[style])
            for base in (16 * q, 4 * p):
                self.assertEqual((words[base + 1], words[base + 2]), (fg, bg),
                                 f"style {style} is overwritten at {base}")

    def test_bar_gradient_is_cyan_then_green_with_a_red_cap(self):
        words = ui.cgram_words()
        base = 16 * ui.BAR_PALETTE
        self.assertEqual(words[base + 3], ui.bgr555((0, 255, 235)))
        self.assertEqual(words[base + 3 + ui.GRAD_STEPS], ui.bgr555((17, 255, 20)))
        self.assertEqual(words[base + ui.RED_INDEX], ui.bgr555((255, 0, 0)))
        self.assertEqual(ui.gradient_index(0), 3)
        self.assertEqual(ui.gradient_index(ui.BAR_LINES - 1), 3 + ui.GRAD_STEPS)


class BarTiles(unittest.TestCase):
    def test_pair_table_fits_in_the_8_kb_allocation(self):
        self.assertEqual(len(ui.build_bar_tiles()), 16384)
        last = ui.bar_pair_base(ui.BAR_ROWS - 1) + ui.bar_states(ui.BAR_ROWS - 1) ** 2
        self.assertLessEqual(last * 64, 16384)
        self.assertEqual(last, 236)

    def test_every_state_pair_has_its_own_tiles(self):
        data = ui.build_bar_tiles()
        row = 3
        n = ui.bar_states(row)
        for left in range(n):
            for right in range(n):
                pair = ui.bar_pair_base(row) + left * n + right
                self.assertEqual(data[pair * 64:pair * 64 + 32], ui.bar_tile(row, left))
                self.assertEqual(data[pair * 64 + 32:pair * 64 + 64], ui.bar_tile(row, right))

    def test_empty_and_full_tiles(self):
        self.assertEqual(ui.bar_tile(4, 0), bytes(32))
        full = ui.bar_tile(4, 4)
        for y in range(8):                                        # every line has pixels
            self.assertTrue(any(full[y * 2:y * 2 + 2] + full[16 + y * 2:16 + y * 2 + 2]))

    def test_cap_state_only_exists_in_the_top_row(self):
        self.assertEqual(ui.bar_states(0), 6)
        self.assertTrue(all(ui.bar_states(r) == 5 for r in range(1, ui.BAR_ROWS)))


class Templates(unittest.TestCase):
    def test_rows_are_64_characters_and_64_styles(self):
        data = ui.template_bytes()
        self.assertEqual(len(data), len(ui.TEMPLATE_ROWS) * 128)

    def test_header_and_labels_follow_the_mockup(self):
        header, _ = ui.template_row(1)
        self.assertEqual(header[2:17], b"Snes SPC Player")
        self.assertEqual(header[43:62], b"(C) 2026 PsychoSync")
        status, _ = ui.template_row(2)
        self.assertEqual(status[4:11], b"volume:")
        self.assertEqual(status[28:33], b"skip:")
        shuffle, _ = ui.template_row(3)
        self.assertEqual(shuffle[24:40], b"add to playlist:")

    def test_blue_labels_are_lower_case(self):
        for row in (2, 3, 4):
            chars, styles = ui.template_row(row)
            for char, style in zip(chars, styles):
                if style == ui.S_BLUE:
                    self.assertFalse(chr(char).isupper(), f"row {row}: {chr(char)}")

    def test_separators_use_cp437_dashes(self):
        chars, _ = ui.template_row(5)
        self.assertEqual(chars[19], 196)
        self.assertEqual(chars[14:19], b"SONGS")


if __name__ == "__main__":
    unittest.main()
