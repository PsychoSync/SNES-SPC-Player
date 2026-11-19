"""Layout checks for the CUBIC scene data (tools/gfx_scene.py) that the 65816 code depends on."""

import sys
import struct
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))

import gfx_scene as gs  # noqa: E402
import ocp_ui as ui
import scene_objects as so


def decode_rle(data: bytes) -> list[int]:
    """Values per line of a run-length direct HDMA table (count with bit 7 clear, then one data byte)."""
    values: list[int] = []
    pos = 0
    while data[pos] != 0:
        count, value = data[pos], data[pos + 1]
        values.extend([value] * count)
        pos += 2
    return values


def channels(word: int) -> tuple[int, int, int]:
    """The red, green and blue 5-bit values of a BGR555 word."""
    return word & 0x1F, (word >> 5) & 0x1F, (word >> 10) & 0x1F


class CubicSceneDataTests(unittest.TestCase):
    def setUp(self):
        self.payload, self.offsets = gs.load_payload()

    def part(self, name, size):
        start = self.offsets[name]
        return self.payload[start:start + size]

    def test_committed_bank_fits_and_parts_are_aligned(self):
        self.assertLessEqual(len(self.payload), 0x10000)
        # Templates are addressed as GFX_FLOOR_TPL + index * 256, so the base must be aligned.
        self.assertEqual(self.offsets["floor_tpl"] % 256, 0)

    def test_fast_bar_tables_preserve_every_height_and_peak_cap(self):
        left, right = self.part("bar_left", 333), self.part("bar_right", 333)
        for height in range(0, 73, 2):
            for row in range(9):
                index = height // 2 * 9 + row
                state = right[index]
                self.assertEqual(left[index], state * ui.bar_states(row))
                tile = ui.bar_tile(row, state)
                for y in range(8):
                    filled = any(tile[y * 2:y * 2 + 2] + tile[16 + y * 2:18 + y * 2])
                    self.assertEqual(filled, row * 8 + y >= 72 - height)
                self.assertEqual(state == ui.CAP_STATE, row == 0 and height == 72)
        self.assertEqual(gs.with_rotation_tables(self.payload, self.offsets),
                         (self.payload, self.offsets))

    def test_matrix_tables_hold_the_matrix_of_every_line(self):
        for name, register in (("mat_a", 0), ("mat_d", 1)):
            table = self.part(name, gs.ANGLE_TABLE_BYTES)
            self.assertEqual(table[0], gs.SKY_LAST + 1)      # the sky is one held entry
            self.assertEqual(table[-1], 0)
            for line in range(gs.SKY_LAST + 1, gs.LINES):
                entry = 3 + (line - gs.SKY_LAST - 1) * 3
                self.assertEqual(table[entry], 1)
                word = int.from_bytes(table[entry + 1:entry + 3], "little")
                self.assertEqual(word, gs.matrix_line(line)[register])

    def test_matrix_values_are_8_8_and_the_checker_is_square_at_the_bottom(self):
        # The reference picture has a square about 86 screen pixels wide on its bottom line. The
        # texture square is 32 texels, so the texels per pixel A must give that width.
        a_bottom = gs.matrix_line(gs.LINES - 1)[0] / 256
        self.assertAlmostEqual(gs.SQUARE_TEXELS / a_bottom, 86, delta=3)
        for line in range(gs.SKY_LAST + 1, gs.LINES):
            for word in gs.matrix_line(line):
                signed = word - 0x10000 if word & 0x8000 else word
                self.assertLess(abs(signed), 128 * 256)

    def test_steering_preserves_neutral_projection_and_mirrors_off_diagonal_terms(self):
        for line in range(gs.SKY_LAST + 1, gs.LINES):
            a, d = gs.matrix_line(line)
            self.assertEqual(gs.rotated_matrix_line(line, 0), (a, 0, 0, d))
            left, right = (gs.rotated_matrix_line(line, angle) for angle in (-8, 8))
            self.assertEqual((left[0], left[3]), (right[0], right[3]))
            self.assertEqual(left[1], (-right[1]) & 0xFFFF)
            self.assertEqual(left[2], (-right[2]) & 0xFFFF)

    def test_steering_hdma_pairs_write_all_four_matrix_coefficients(self):
        for pair in (0, 1):
            table = gs.rotation_table(pair, 6)
            self.assertEqual(table[:5], bytes([gs.SKY_LAST + 1, 0, 0, 0, 0]))
            for line in range(gs.SKY_LAST + 1, gs.LINES):
                offset = 5 + (line - gs.SKY_LAST - 1) * 5
                values = gs.rotated_matrix_line(line, 6)[pair * 2:pair * 2 + 2]
                self.assertEqual(table[offset:offset + 5], bytes([1]) + gs.words_bytes(values))
            self.assertEqual(table[-1], 0)

    def test_colour_table_darkens_the_floor_towards_the_horizon(self):
        table = self.part("cg_blue", gs.COLOUR_TABLE_BYTES)
        floor = [int.from_bytes(table[k * 3 + 1:k * 3 + 3], "little") for k in range(64, 224)]
        self.assertNotEqual(floor[-1], 0)
        self.assertLessEqual(max(channels(floor[0])), 1)
        self.assertTrue(all(all(a <= b for a, b in zip(channels(left), channels(right)))
                            for left, right in zip(floor, floor[1:])))

    def test_text_colors_fade_only_at_viewport_edges_and_glyph_banks_select_them(self):
        for name, rgb in (("cg_blue", gs.TEXT_GREY), ("cg_grey", gs.TEXT_BLUE)):
            table = self.part(name, gs.COLOUR_TABLE_BYTES)
            colors = [channels(int.from_bytes(table[y * 3 + 1:y * 3 + 3], "little"))
                      for y in range(64)]
            self.assertEqual(colors[:8], [(0, 0, 0)] * 8)
            self.assertEqual(colors[15:57], [channels(gs.bgr555(*rgb))] * 42)
            for edge in (colors[8:16], list(reversed(colors[56:64]))):
                self.assertTrue(all(all(a <= b for a, b in zip(left, right))
                                    for left, right in zip(edge, edge[1:])))
                self.assertNotEqual(edge[0], edge[-1])
        font = self.part("text_font", 8192)
        self.assertEqual(font[:4096:2], font[4097::2])
        self.assertEqual(set(font[1:4096:2]), {0})
        self.assertEqual(set(font[4096::2]), {0})

    def test_text_band_is_clipped_and_floor_returns_at_line_64(self):
        table = self.part("hdma_mode", len(gs.mode_table()))
        values = []
        for offset in range(0, len(table) - 1, 5):
            count, mode, mosaic, bg1, bg2 = table[offset:offset + 5]
            self.assertEqual((mosaic, bg2), (0, 0))
            values.extend([(mode, bg1)] * count)
        self.assertEqual(values[:8], [(0, 0x74)] * 8)
        self.assertEqual(values[8:64], [(0, 0x78)] * 56)
        self.assertEqual(values[64:], [(7, 0x78)] * 160)
        self.assertEqual(len(values), 224)

    def test_address_table_selects_index_one_on_every_floor_line(self):
        table = self.part("cg_addr", gs.ADDRESS_TABLE_BYTES)
        self.assertEqual(table, bytes([1, 1]) * 224 + b"\x00")


    def test_tile_4bpp_uses_snes_plane_order(self):
        pixels = [[0] * 8 for _ in range(8)]
        pixels[0][0] = 1      # plane 0 of the top-left pixel
        pixels[0][1] = 8      # plane 3 of the second pixel of row 0
        tile = gs.tile_4bpp(pixels)
        self.assertEqual(tile[0], 0x80)
        self.assertEqual(tile[1], 0x00)
        self.assertEqual(tile[16], 0x00)
        self.assertEqual(tile[17], 0x40)

    def test_block_names_are_unique_and_inside_the_obj_tile_space(self):
        names = []
        for index in range(128):
            base = so.block_name(index)
            names += [base, base + 1, base + 16, base + 17]
        self.assertEqual(len(names), len(set(names)))
        self.assertLess(max(names), 512)

    def test_reflections_reuse_tiles_and_console_has_occlusion_priority(self):
        data = self.part("obj_templates", self.offsets["count_objects"] * 8)
        entries = [data[i:i + 8] for i in range(0, len(data), 8)]
        tops = {(e[4], e[2], e[3] & 1): e for e in entries if e[6]}
        for e in entries:
            if not e[3] & 0x80:
                self.assertNotEqual(e[6], 0, "unexpected static mockup caption")
                continue
            top = tops[e[4], e[2], e[3] & 1]
            self.assertEqual(e[0], top[0])
            self.assertEqual(e[3], top[3] | 0x88)
            obj = so.OBJECTS[e[4] // 2]
            self.assertEqual(e[1], 2 * obj.contact - top[1] - 16)
        console = [i for i, e in enumerate(entries) if e[6] == 1]
        red_reflection = [i for i, e in enumerate(entries) if e[5] == 2]
        self.assertLess(max(console), min(red_reflection))
        palettes = self.part("pal_obj", 256)
        self.assertEqual(palettes[:128], palettes[128:])

    def test_every_frame_stays_within_the_scanline_sprite_limits(self):
        # The SNES draws at most 32 sprites and 34 8x8 tiles per line. A 16x16 sprite covers 16
        # lines (two tiles each), and a sprite whose y is above the screen wraps onto the top lines.
        templates = self.part("obj_templates", self.offsets["count_objects"] * 8)
        frames = self.part("obj_tracks", self.offsets["count_frames"] * 16)
        self.assertLessEqual(self.offsets["count_objects"], 128)
        for frame in range(self.offsets["count_frames"]):
            entries = so.frame_entries(templates, frames[frame * 16:(frame + 1) * 16])
            for line in range(224):
                covering = [e for e in entries if ((line - e[1]) & 0xFF) < 16]
                self.assertLessEqual(len(covering), 32)
                self.assertLessEqual(2 * len(covering), 34, (frame, line))

    def test_staggered_delays_bounces_and_hidden_waiting_objects(self):
        frames = self.part("obj_tracks", self.offsets["count_frames"] * 16)
        self.assertEqual(frames, so.tracks())
        for obj in so.OBJECTS:
            tops, landed, shake = so.motion(obj)
            self.assertEqual(len(set(tops[:obj.delay + 1])), 1)
            self.assertGreater(tops[obj.delay + 3], tops[obj.delay])
            self.assertEqual(tops[-1], 0)
            first = landed.index(True)
            self.assertLess(min(tops[first:]), 0)
            self.assertEqual(shake[-1], (0, 0))
        for frame in (0, 30, 44, 89):
            active = struct.unpack_from("<H", frames, frame * 16 + 14)[0]
            for i, obj in enumerate(so.OBJECTS):
                self.assertEqual(bool(active & (1 << i)), frame > obj.delay)
        self.assertEqual(so.OBJECTS[0].delay, so.OBJECTS[1].delay)
        self.assertEqual(so.motion(so.OBJECTS[0])[1:], so.motion(so.OBJECTS[1])[1:])
        self.assertGreater(so.OBJECTS[0].shake, so.OBJECTS[2].shake)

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
