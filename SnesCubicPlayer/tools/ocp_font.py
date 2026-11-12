"""Converts OpenCubicPlayer's CP437 8x8 font into SNES background tiles.

Source: stuff/font8x8.inc.c from mywave82/opencubicplayer (GPL-2.0), which
defines plFont88[256][8], one byte per row, bit 7 = leftmost pixel.

The standalone converter stores the font twice. Tiles 0-255 are transparent: set pixels use colour 1
and clear pixels use colour 0, so the backdrop or the layer below shows through.
Tiles 256-511 are opaque: clear pixels use colour 2 as well, which gives the
cell's full background. The tilemap selects the opaque set with bit 8 of the
tile number.

The hi-res player instead uses build_hires_font: compressed, complementary
4bpp BG1 and 2bpp BG2 tile pairs for native-width mode 5 text.

Usage: python3 tools/ocp_font.py path/to/font8x8.inc.c -o build/ocp_font.bin
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

from lzss_codec import BLOCK_SIZE, lzss_encode_block

GLYPHS = 256
ROWS = 8
TILE_BYTES = 32
TILES = 2 * GLYPHS
TABLE_MARK = "plFont88[256][8]"
ADDON_TABLE_MARK = "plFont_8x8_latin1_addons"
HEX_BYTE = re.compile(r"0x([0-9a-fA-F]{2})")


def parse_plfont88(text: str) -> list[bytes]:
    """Returns the 256 glyphs (8 row bytes each) from the OCP C source."""
    start = text.find(TABLE_MARK)
    if start < 0:
        raise ValueError(f"{TABLE_MARK} not found")
    body = text[start + len(TABLE_MARK):]
    values = [int(m.group(1), 16) for m in HEX_BYTE.finditer(body)]
    if len(values) < GLYPHS * ROWS:
        raise ValueError(f"expected {GLYPHS * ROWS} glyph bytes, found {len(values)}")
    values = values[:GLYPHS * ROWS]
    return [bytes(values[i:i + ROWS]) for i in range(0, len(values), ROWS)]


LABEL_BLOCK = re.compile(r"(?:/\*\s*(U\+[0-9A-Fa-f]{4,6})\b[^*]*\*/\s*)?\{")
ADDON_BLOCK = re.compile(r"\{\s*0x([0-9a-fA-F]{4})\s*,\s*\{")
# CP437 shows these symbols for codes 0x01-0x1F and 0x7F instead of control characters.
CP437_DISPLAY_CONTROLS = [
    0x263A, 0x263B, 0x2665, 0x2666, 0x2663, 0x2660, 0x2022, 0x25D8,
    0x25CB, 0x25D9, 0x2642, 0x2640, 0x266A, 0x266B, 0x263C, 0x25BA,
    0x25C4, 0x2195, 0x203C, 0x00B6, 0x00A7, 0x25AC, 0x21A8, 0x2191,
    0x2193, 0x2192, 0x2190, 0x221F, 0x2194, 0x25B2, 0x25BC,
]
CP437_DISPLAY_DEL = 0x2302


def cp437_codepoint(code: int) -> int:
    if 1 <= code <= 31:
        return CP437_DISPLAY_CONTROLS[code - 1]
    if code == 0x7F:
        return CP437_DISPLAY_DEL
    return ord(bytes([code]).decode("cp437"))


def _values_after(body: str, start: int, end: int) -> bytes:
    return bytes(int(v.group(1), 16) for v in HEX_BYTE.finditer(body[start:end]))[:ROWS]


def parse_plfont88_cp437(text: str) -> list[bytes]:
    """Returns 256 glyphs indexed by CP437 code, matched by Unicode.

    The OCP source does not store plFont88 in CP437 order (entry 219 is U+256C,
    not the full block U+2588), so each CP437 code's Unicode is looked up in the
    U+ labels of plFont88 and then in plFont_8x8_latin1_addons, which holds
    codepoints such as U+007C ('|') that plFont88 omits. Unknown codes stay blank.
    """
    start = text.find(TABLE_MARK)
    if start < 0:
        raise ValueError(f"{TABLE_MARK} not found")
    body = text[start + len(TABLE_MARK):]
    matches = list(LABEL_BLOCK.finditer(body))[1:]  # first '{' opens the table
    by_codepoint: dict[int, bytes] = {}
    for i, m in enumerate(matches):
        end = matches[i + 1].start() if i + 1 < len(matches) else len(body)
        glyph = _values_after(body, m.end(), end)
        if m.group(1) is not None and len(glyph) == ROWS:
            by_codepoint.setdefault(int(m.group(1)[2:], 16), glyph)
    addons_at = body.find(ADDON_TABLE_MARK)
    if addons_at >= 0:
        addon_matches = list(ADDON_BLOCK.finditer(body, addons_at))
        for i, m in enumerate(addon_matches):
            end = addon_matches[i + 1].start() if i + 1 < len(addon_matches) else len(body)
            glyph = _values_after(body, m.end(), end)
            if len(glyph) == ROWS:
                by_codepoint.setdefault(int(m.group(1), 16), glyph)
    return [by_codepoint.get(cp437_codepoint(c), bytes(ROWS)) for c in range(GLYPHS)]


def glyph_tile(glyph: bytes, opaque: bool = True) -> bytes:
    """Encodes one glyph as a 32-byte 4bpp tile (planes 0-1 then planes 2-3).

    Set pixels are colour 1 (plane 0 only). Clear pixels are colour 2 (plane 1
    only) when opaque, or colour 0 (neither plane) when transparent. Planes 2-3
    are zero, so only palette indices 0, 1 and 2 occur.
    """
    if len(glyph) != ROWS:
        raise ValueError("glyph must be 8 rows")
    planes01 = bytearray()
    for row in glyph:
        planes01 += bytes((row, (row ^ 0xFF) if opaque else 0))
    return bytes(planes01) + bytes(16)


def build_font_chr(glyphs: list[bytes]) -> bytes:
    """Returns 512 tiles: the transparent set (0-255), then the opaque set (256-511)."""
    transparent = [glyph_tile(g, opaque=False) for g in glyphs]
    opaque = [glyph_tile(g, opaque=True) for g in glyphs]
    return b"".join(transparent + opaque)


def build_hires_font(glyphs: list[bytes], bar_tiles: bytes = bytes(16384)) -> bytes:
    """Mode 5: BG1 draws even characters, BG2 draws odd characters.

    Every 16-pixel map cell selects a glyph/transparent pair on BG1 and a
    transparent/glyph pair on BG2, yielding two independent 8-pixel characters.

    The compressed stream uploads, from VRAM word 0: the BG1 font (tiles
    0..511), ``bar_tiles`` (BG1 tiles 512..1023) and the BG2 font.
    """
    if len(glyphs) != GLYPHS:
        raise ValueError("hi-res font must contain 256 glyphs")
    if len(bar_tiles) != 16384:
        raise ValueError("bar tiles must fill BG1 tiles 512..1023")
    left = b"".join(glyph_tile(g) + bytes(32) for g in glyphs)
    right = b"".join(bytes(16) + glyph_tile(g)[:16] for g in glyphs)
    data = left + bar_tiles + right
    return b"".join(lzss_encode_block(data[i:i + BLOCK_SIZE])
                    for i in range(0, len(data), BLOCK_SIZE))


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("source", type=Path, help="path to font8x8.inc.c")
    ap.add_argument("-o", "--out", type=Path, required=True, help="output .bin path")
    args = ap.parse_args(argv)
    try:
        glyphs = parse_plfont88_cp437(args.source.read_text(encoding="utf-8", errors="replace"))
    except (OSError, ValueError) as exc:
        print(f"ocp_font: {exc}", file=sys.stderr)
        return 1
    data = build_font_chr(glyphs)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_bytes(data)
    print(f"wrote {len(data)} bytes ({TILES} tiles) to {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
