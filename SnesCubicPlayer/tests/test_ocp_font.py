import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

from ocp_font import (  # noqa: E402
    TILE_BYTES,
    build_font_chr,
    build_hires_font,
    cp437_codepoint,
    glyph_tile,
    parse_plfont88,
    parse_plfont88_cp437,
)
from lzss_codec import lzss_decode_block


def sample_source(glyph_rows: list[int]) -> str:
    body = []
    for g in range(256):
        rows = glyph_rows if g == 1 else [0] * 8
        body.append("{" + ", ".join(f"0x{r:02x}" for r in rows) + "}")
    return "unsigned char plFont88[256][8] =\n{\n" + ",\n".join(body) + "\n};\n"


def labelled_source(rows_by_slot: dict, swap=None, unlabelled=(), addon=None) -> str:
    """plFont88 in OCP's labelled style. Entry k carries the label of CP437 code order[k]."""
    order = list(range(256))
    if swap:
        a, b = swap
        order[a], order[b] = order[b], order[a]
    body = []
    for code in order:
        rows = rows_by_slot.get(code, [0] * 8)
        label = "" if code in unlabelled else f"/* U+{cp437_codepoint(code):04X} */\n\t"
        body.append(f"\t{label}{{" + ", ".join(f"0x{r:02x}" for r in rows) + "}")
    text = "unsigned char plFont88[256][8] =\n{\n" + ",\n".join(body) + "\n};\n"
    if addon is not None:
        cp, rows = addon
        text += (
            "unsigned char plFont_8x8_latin1_addons[1][9] =\n{\n"
            f"\t{{0x{cp:04x},\n\t{{" + ", ".join(f"0x{r:02x}" for r in rows) + "}}\n};\n"
        )
    return text


class ParseFont(unittest.TestCase):
    def test_parses_glyphs_in_order(self):
        glyphs = parse_plfont88(sample_source([0x80, 0x01, 0, 0, 0, 0, 0, 0xFF]))
        self.assertEqual(len(glyphs), 256)
        self.assertEqual(glyphs[1], bytes([0x80, 0x01, 0, 0, 0, 0, 0, 0xFF]))
        self.assertEqual(glyphs[0], bytes(8))

    def test_ignores_hex_before_table(self):
        text = "/* 0x99 */\n" + sample_source([0] * 8)
        self.assertEqual(len(parse_plfont88(text)), 256)

    def test_short_table_rejected(self):
        with self.assertRaises(ValueError):
            parse_plfont88("unsigned char plFont88[256][8] = { 0x00 };")

    def test_missing_table_rejected(self):
        with self.assertRaises(ValueError):
            parse_plfont88("int x = 0x00;")


class GlyphTile(unittest.TestCase):
    def test_tile_size(self):
        self.assertEqual(len(glyph_tile(bytes(8))), TILE_BYTES)

    def test_set_pixel_is_colour_one(self):
        # Row 0 bit 7 set: colour 1 => plane0 set, plane1 clear.
        tile = glyph_tile(bytes([0x80, 0, 0, 0, 0, 0, 0, 0]))
        self.assertEqual(tile[0], 0x80)
        self.assertEqual(tile[1], 0x7F)

    def test_opaque_clear_pixel_is_colour_two(self):
        # Row 0 bit 0 clear => colour 2: plane0 clear, plane1 set.
        tile = glyph_tile(bytes([0x80, 0, 0, 0, 0, 0, 0, 0]))
        self.assertEqual(tile[0] & 0x01, 0x00)
        self.assertEqual(tile[1] & 0x01, 0x01)

    def test_transparent_clear_pixel_is_colour_zero(self):
        # Clear pixels leave both planes zero, so the backdrop shows through.
        tile = glyph_tile(bytes([0x80, 0, 0, 0, 0, 0, 0, 0]), opaque=False)
        self.assertEqual(tile[0], 0x80)
        self.assertEqual(tile[1], 0x00)

    def test_opaque_every_pixel_is_one_colour_or_the_other(self):
        tile = glyph_tile(bytes([0xA5, 0x3C, 0, 0xFF, 0x00, 0x81, 0x7E, 0x01]))
        for row in range(8):
            p0, p1 = tile[row * 2], tile[row * 2 + 1]
            self.assertEqual(p0 ^ p1, 0xFF)

    def test_planes_two_and_three_are_zero(self):
        for opaque in (True, False):
            tile = glyph_tile(bytes([0xFF] * 8), opaque=opaque)
            self.assertEqual(tile[16:], bytes(16))

    def test_bad_glyph_rejected(self):
        with self.assertRaises(ValueError):
            glyph_tile(bytes(7))


class Cp437Mapping(unittest.TestCase):
    def test_full_block_found_despite_index_order(self):
        # Swap the full block (CP437 219) with U+221E (CP437 236) in the source order.
        text = labelled_source({219: [0xFF] * 8}, swap=(219, 236))
        glyphs = parse_plfont88_cp437(text)
        self.assertEqual(glyphs[219], bytes([0xFF] * 8))
        self.assertEqual(glyphs[236], bytes(8))

    def test_control_codes_use_display_symbols(self):
        # CP437 1 is the smiley U+263A, not the control character U+0001.
        rows = [0x7E, 0x81, 0xA5, 0x81, 0xBD, 0x99, 0x81, 0x7E]
        glyphs = parse_plfont88_cp437(labelled_source({1: rows}))
        self.assertEqual(glyphs[1], bytes(rows))

    def test_addon_table_fills_unlabelled_slot(self):
        # CP437 124 is '|' (U+007C); plFont88 omits it, so the addon table supplies it.
        rows = [0x18] * 8
        text = labelled_source({124: rows}, unlabelled=(124,), addon=(0x007C, rows))
        self.assertEqual(parse_plfont88_cp437(text)[124], bytes(rows))


class FontChr(unittest.TestCase):
    def test_size_is_512_tiles(self):
        self.assertEqual(len(build_font_chr([bytes(8)] * 256)), 512 * TILE_BYTES)

    def test_opaque_set_follows_transparent_set(self):
        glyphs = [bytes([0xFF] * 8)] + [bytes(8)] * 255
        data = build_font_chr(glyphs)
        self.assertEqual(data[:TILE_BYTES], glyph_tile(glyphs[0], opaque=False))
        self.assertEqual(data[256 * TILE_BYTES:257 * TILE_BYTES], glyph_tile(glyphs[0], opaque=True))


class HiresFont(unittest.TestCase):
    def test_complementary_layers_keep_adjacent_characters_eight_pixels_wide(self):
        even = bytes([0x80, 0x40, 0x20, 0x10, 8, 4, 2, 1])
        odd = bytes([0xFF, 0x81, 0xBD, 0xA5, 0xA5, 0xBD, 0x81, 0xFF])
        glyphs = [bytes(8)] * 256
        glyphs[65], glyphs[66] = even, odd
        stream = build_hires_font(glyphs)
        blocks = []
        for _ in range(40):
            block, consumed = lzss_decode_block(stream)
            blocks.append(block)
            stream = stream[consumed:]
        self.assertEqual(stream, b"")
        data = b"".join(blocks)
        left, bars, right = data[:16384], data[16384:32768], data[32768:]
        self.assertEqual(len(right), 8192)
        self.assertEqual(bars, bytes(16384))
        for row in range(8):
            pixels = []
            for x in range(16):
                bg1_tile = 65 * 2 + x // 8
                bg2_tile = 66 * 2 + x // 8
                bit = 7 - x % 8
                l = bg1_tile * 32 + row * 2
                r = bg2_tile * 16 + row * 2
                a = ((left[l] >> bit) & 1) | (((left[l + 1] >> bit) & 1) << 1)
                b = ((right[r] >> bit) & 1) | (((right[r + 1] >> bit) & 1) << 1)
                self.assertEqual(a == 0, x >= 8)
                self.assertEqual(b == 0, x < 8)
                pixels.append(a or b)
            expected = [1 if mask & (0x80 >> x) else 2 for mask in (even[row], odd[row])
                        for x in range(8)]
            self.assertEqual(pixels, expected)


if __name__ == "__main__":
    unittest.main()
