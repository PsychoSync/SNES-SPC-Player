"""Dual-layer 8x8 font tables for the SnesCubicPlayer text screen.

The sheet has 8 rows of 8x8 cells. Rows 0, 2, 4 and 5 hold left-layer glyphs,
drawn in the left 4 pixels of a cell. Rows 1, 3, 6 and 7 hold the matching
right-layer glyphs, drawn in the right 4 pixels. Each screen cell shows two
characters: the even one from the left layer (BG1) and the odd one from the
right layer (BG2), so both fit in one 8-pixel cell.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
import struct
import zlib

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
SHEET_FILE = "2tones4x7fonts.png"
SHEET_SIZE = (208, 64)
CELL = 8
GLYPH_WIDTH = 4
COLUMNS = 26
UPPER = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
LOWER = "abcdefghijklmnopqrstuvwxyz"
DIGITS_AND_MARKS = "0123456789.,“”`´\"'?!@_*#$%"
SYMBOLS = "()+-/:;<>[]\\=|{}"
ROW_CHARACTERS = (UPPER, UPPER, LOWER, LOWER, DIGITS_AND_MARKS, SYMBOLS, DIGITS_AND_MARKS, SYMBOLS)
LEFT_ROWS = (0, 2, 4, 5)
SUBSTITUTE = "?"
BLANK_CHAR = " "
SUPPORTED_CHARACTERS = frozenset(ch for row in ROW_CHARACTERS for ch in row if ord(ch) < 128) | {BLANK_CHAR}
MAX_TILES = 256

# Colour presets. Index 0 of each list is the default. X + Left/Right/Up in the
# player steps through these lists, so every list must have COLOR_PRESET_COUNT entries.
COLOR_PRESET_COUNT = 8
FILL_PRESETS = (
    (37, 145, 158),     # teal (default)
    (255, 255, 255),
    (255, 220, 60),
    (240, 120, 40),
    (230, 60, 60),
    (200, 70, 200),
    (60, 90, 220),
    (40, 170, 70),
)
SHADOW_PRESETS = (
    (0, 0, 0),          # black (default)
    (255, 255, 255),
    (60, 60, 60),
    (120, 40, 20),
    (20, 40, 120),
    (0, 90, 40),
    (110, 0, 110),
    (150, 30, 30),
)
BACKDROP_PRESETS = (
    (204, 204, 204),    # light grey (default)
    (0, 0, 0),
    (255, 255, 255),
    (40, 40, 90),
    (90, 40, 40),
    (40, 90, 40),
    (180, 200, 230),
    (230, 220, 180),
)
FILL_RGB = FILL_PRESETS[0]
SHADOW_RGB = SHADOW_PRESETS[0]
BACKDROP_RGB = BACKDROP_PRESETS[0]
# Each palette is (fill, shadow). Palette 0 is the default, 1 plays, 2 is the cursor.
# These are boot values only: the player rewrites CGRAM 17-34 every vblank.
PALETTE_SETS = (
    (FILL_RGB, SHADOW_RGB),
    (FILL_RGB, SHADOW_RGB),
    (FILL_RGB, SHADOW_RGB),
)


def read_png_rgba(path: Path) -> tuple[int, int, bytes]:
    """Decode an 8-bit RGBA, non-interlaced PNG without third-party libraries."""
    data = Path(path).read_bytes()
    if data[:8] != PNG_SIGNATURE:
        raise ValueError(f"{path} is not a PNG file")
    position = 8
    width = height = 0
    color_type = bit_depth = interlace = None
    compressed = []
    while position < len(data):
        length = int.from_bytes(data[position : position + 4], "big")
        kind = data[position + 4 : position + 8]
        body = data[position + 8 : position + 8 + length]
        position += 12 + length
        if kind == b"IHDR":
            width, height, bit_depth, color_type, _, _, interlace = struct.unpack(
                ">IIBBBBB", body
            )
        elif kind == b"IDAT":
            compressed.append(body)
        elif kind == b"IEND":
            break
    if bit_depth != 8 or color_type != 6 or interlace:
        raise ValueError(f"{path} must be 8-bit RGBA and non-interlaced")

    raw = zlib.decompress(b"".join(compressed))
    stride = width * 4
    output = bytearray()
    previous = bytearray(stride)
    position = 0
    for _ in range(height):
        filter_type = raw[position]
        line = raw[position + 1 : position + 1 + stride]
        position += 1 + stride
        recon = bytearray(stride)
        for i in range(stride):
            left = recon[i - 4] if i >= 4 else 0
            up = previous[i]
            upper_left = previous[i - 4] if i >= 4 else 0
            if filter_type == 0:
                prediction = 0
            elif filter_type == 1:
                prediction = left
            elif filter_type == 2:
                prediction = up
            elif filter_type == 3:
                prediction = (left + up) >> 1
            elif filter_type == 4:
                estimate = left + up - upper_left
                distance_left = abs(estimate - left)
                distance_up = abs(estimate - up)
                distance_upper_left = abs(estimate - upper_left)
                if distance_left <= distance_up and distance_left <= distance_upper_left:
                    prediction = left
                elif distance_up <= distance_upper_left:
                    prediction = up
                else:
                    prediction = upper_left
            else:
                raise ValueError(f"{path} uses unknown PNG filter {filter_type}")
            recon[i] = (line[i] + prediction) & 0xFF
        output.extend(recon)
        previous = recon
    return width, height, bytes(output)


@dataclass(frozen=True)
class Tile:
    """An 8x8 RGBA tile as a flat list of (r, g, b, alpha) tuples, row-major."""

    pixels: tuple[tuple[int, int, int, int], ...]

    def pixel(self, x: int, y: int) -> tuple[int, int, int, int]:
        return self.pixels[y * 8 + x]


def _crop(width: int, rgba: bytes, x0: int, y0: int) -> Tile:
    pixels = []
    for y in range(CELL):
        for x in range(CELL):
            offset = ((y0 + y) * width + x0 + x) * 4
            pixels.append(tuple(rgba[offset : offset + 4]))
    return Tile(tuple(pixels))


def _check_glyph(tile: Tile, layer_start: int, label: str) -> None:
    """Reject glyphs that leave their layer's half of the cell or use other colors."""
    for y in range(CELL):
        for x in range(CELL):
            _, _, _, alpha = tile.pixel(x, y)
            if alpha == 0:
                continue
            if not layer_start <= x < layer_start + GLYPH_WIDTH:
                raise ValueError(f"{label} has pixels outside its layer half")
            if alpha != 255:
                raise ValueError(f"{label} has semi-transparent pixels")
            color_index(tile.pixel(x, y)[:3])


def color_index(rgb: tuple[int, int, int]) -> int:
    if rgb == FILL_RGB:
        return 1
    if rgb == SHADOW_RGB:
        return 2
    raise ValueError(f"color {rgb} is not part of the two-tone palette")


def load_font_sheet(path: Path) -> tuple[list[Tile], dict[str, int], dict[str, int]]:
    """Return (tiles, left map, right map). Each map gives a tile index per character."""
    width, height, rgba = read_png_rgba(path)
    if (width, height) != SHEET_SIZE:
        raise ValueError(f"the font sheet must be {SHEET_SIZE[0]}x{SHEET_SIZE[1]} pixels")

    tiles: list[Tile] = []
    left: dict[str, int] = {}
    right: dict[str, int] = {}
    for row, characters in enumerate(ROW_CHARACTERS):
        is_left = row in LEFT_ROWS
        mapping = left if is_left else right
        layer_start = 0 if is_left else CELL - GLYPH_WIDTH
        for column in range(COLUMNS):
            tile = _crop(width, rgba, column * CELL, row * CELL)
            if column >= len(characters):
                if any(pixel[3] for pixel in tile.pixels):
                    raise ValueError(f"row {row}, column {column} should be empty")
                continue
            label = f"glyph {characters[column]!r} in row {row}"
            if not any(pixel[3] for pixel in tile.pixels):
                raise ValueError(f"{label} is empty")
            _check_glyph(tile, layer_start, label)
            mapping[characters[column]] = len(tiles)
            tiles.append(tile)
    return tiles, left, right


def encode_tile_4bpp(tile: Tile) -> bytes:
    encoded = bytearray(32)
    for y in range(CELL):
        for x in range(CELL):
            r, g, b, alpha = tile.pixel(x, y)
            color = 0 if not alpha else color_index((r, g, b))
            for plane in range(4):
                offset = (plane // 2) * 16 + y * 2 + plane % 2
                encoded[offset] |= ((color >> plane) & 1) << (7 - x)
    return bytes(encoded)


def to_bgr555(rgb: tuple[int, int, int]) -> int:
    r, g, b = rgb
    return (r >> 3) | ((g >> 3) << 5) | ((b >> 3) << 10)


def palette_bytes() -> bytes:
    """Three 16-entry CGRAM palettes. Entry 0 is the backdrop and entries 1-2 are the glyph colors."""
    out = bytearray()
    for fill, shadow in PALETTE_SETS:
        entries = [BACKDROP_RGB, fill, shadow]
        for i in range(16):
            value = to_bgr555(entries[i]) if i < len(entries) else 0
            out += value.to_bytes(2, "little")
    return bytes(out)


def preset_table_bytes(presets: tuple[tuple[int, int, int], ...]) -> bytes:
    """BGR555 words for one colour preset list, in player index order."""
    if len(presets) != COLOR_PRESET_COUNT:
        raise ValueError(f"a preset list must have {COLOR_PRESET_COUNT} colors")
    return b"".join(to_bgr555(rgb).to_bytes(2, "little") for rgb in presets)


HAND_SIZE = (16, 16)
HAND_TILE_BYTES = 32
# A 16x16 large OBJ is made of tiles n, n+1, n+16 and n+17 (top-left, top-right, bottom-left, bottom-right).
HAND_TILE_BASE = 0
HAND_CHR_BYTES = 18 * HAND_TILE_BYTES
OBJ_PALETTE_ENTRIES = 16


@dataclass(frozen=True)
class HandAssets:
    hand_chr: bytes
    obj_cgram: bytes


def _set_pixel_4bpp(buffer: bytearray, base: int, x: int, y: int, color: int) -> None:
    for plane in range(4):
        offset = base + (plane // 2) * 16 + y * 2 + plane % 2
        buffer[offset] |= ((color >> plane) & 1) << (7 - x)


def build_hand_assets(path: Path) -> HandAssets:
    """Encode the 16x16 pointing-hand cursor as one large OBJ and its own palette.

    Colour index 0 is transparent. Each opaque colour gets the next palette index from 1.
    """
    width, height, rgba = read_png_rgba(Path(path))
    if (width, height) != HAND_SIZE:
        raise ValueError(f"{path} must be {HAND_SIZE[0]}x{HAND_SIZE[1]} pixels")

    chr_bytes = bytearray(HAND_CHR_BYTES)
    colors: dict[tuple[int, int, int], int] = {}
    for y in range(height):
        for x in range(width):
            offset = (y * width + x) * 4
            r, g, b, alpha = rgba[offset : offset + 4]
            if alpha == 0:
                continue
            if alpha != 255:
                raise ValueError(f"{path} has semi-transparent pixels")
            index = colors.setdefault((r, g, b), len(colors) + 1)
            if index >= OBJ_PALETTE_ENTRIES:
                raise ValueError(f"{path} uses more than {OBJ_PALETTE_ENTRIES - 1} opaque colors")
            tile = (y // 8) * 16 + x // 8
            base = HAND_TILE_BASE + tile * HAND_TILE_BYTES
            _set_pixel_4bpp(chr_bytes, base, x % 8, y % 8, index)

    entries = [(0, 0, 0)] * OBJ_PALETTE_ENTRIES
    for rgb, index in colors.items():
        entries[index] = rgb
    obj_cgram = b"".join(to_bgr555(rgb).to_bytes(2, "little") for rgb in entries)
    return HandAssets(hand_chr=bytes(chr_bytes), obj_cgram=obj_cgram)



@dataclass(frozen=True)
class FontAssets:
    font_chr: bytes
    left_map: bytes
    right_map: bytes
    cgram: bytes


def build_font_assets(font_dir: Path) -> FontAssets:
    """Return the 4bpp font tiles, the BG1/BG2 character maps, and the CGRAM palettes."""
    tiles, left, right = load_font_sheet(Path(font_dir) / SHEET_FILE)
    blank = len(tiles)
    tiles.append(Tile(((0, 0, 0, 0),) * 64))
    left[BLANK_CHAR] = blank
    right[BLANK_CHAR] = blank
    if len(tiles) > MAX_TILES:
        raise ValueError(f"the font uses {len(tiles)} tiles; the screen map allows {MAX_TILES}")

    def table(mapping: dict[str, int]) -> bytes:
        fallback = mapping[SUBSTITUTE]
        return bytes(mapping.get(chr(code), fallback) for code in range(128))

    return FontAssets(
        font_chr=b"".join(encode_tile_4bpp(tile) for tile in tiles),
        left_map=table(left),
        right_map=table(right),
        cgram=palette_bytes(),
    )


def sanitize_text(text: str) -> tuple[str, list[str]]:
    """Replace characters the font cannot draw with '?'.

    Returns the cleaned text and the original characters that were replaced.
    """
    cleaned = []
    replaced = []
    for character in text:
        if character in SUPPORTED_CHARACTERS:
            cleaned.append(character)
        else:
            cleaned.append(SUBSTITUTE)
            replaced.append(character)
    return "".join(cleaned), replaced
