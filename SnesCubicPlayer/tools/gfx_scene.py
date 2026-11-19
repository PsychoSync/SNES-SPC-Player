"""Build the reflections-scene bank and generated GFX_* assembler offsets.

VRAM words $0000..$3FFF hold Mode 7; $4000..$5FFF hold 512 OBJ tiles.
Mode 0 uses a 2bpp font at $6000, blank map at $7400 and song-list map
at $7800. HDMA switches modes/maps at lines 8 and 64.
Two glyph banks select gray/blue CGRAM colors, faded at the text band's edges.

scene_objects builds the four objects, reflected sprite templates and
16-byte/frame motion records. OBJ palettes 4..7 duplicate 0..3 for
half-add reflections. The floor retains its rotation and CGRAM fades.

Regenerate with Pillow: python3 tools/gfx_scene.py
ROM builds load the committed binary without needing Pillow.
"""

from __future__ import annotations

import json
import math
from pathlib import Path

import scene_objects

LINES = 224
VANISH = 56
SKY_LAST = 57
TEX_CENTRE = 512
SCREEN_CENTRE_X = 128
SQUARE_TEXELS = 32
SQUARE_PX_PER_DEPTH = 0.514
CAMERA_F = 14160
LOOKAHEAD = 64
FLOOR_LINES = LINES - SKY_LAST - 1
ANGLE_TABLE_BYTES = 3 + FLOOR_LINES * 3 + 1
COLOUR_TABLE_BYTES = LINES * 3 + 1
ADDRESS_TABLE_BYTES = LINES * 2 + 1
FADE_STRENGTH = 1.0
FLOOR_ROWS = 128
FLOOR_TEMPLATES = 4
SKY_BGR = (0, 0, 0)
TEXT_GREY = (176, 176, 176)
TEXT_BLUE = (32, 96, 255)
ROTATION_DEGREES = tuple(range(-8, 9, 2))
OFFSETS_NAME = "cubic_scene.json"
PAYLOAD_NAME = "cubic_scene.bin"
ASSET_DIR = Path(__file__).resolve().parent.parent / "assets" / "graphics"


def bgr555(red: int, green: int, blue: int) -> int:
    return (red >> 3) | ((green >> 3) << 5) | ((blue >> 3) << 10)


def words_bytes(values: list[int]) -> bytes:
    return b"".join(v.to_bytes(2, "little") for v in values)


def fixed(value: float) -> int:
    """Signed 8.8 matrix word."""
    word = round(value * 256)
    if not -32768 <= word <= 32767:
        raise ValueError(f"matrix value {value} does not fit 8.8")
    return word & 0xFFFF


def matrix_line(y: int) -> tuple[int, int]:
    """A/D projection; texture depth CAMERA_F / d is divided by d + LOOKAHEAD.

    The camera is centered on screen x=128 and texture x=512. HOFS=384
    and VOFS=cameraY+8 preserve this projection as the camera scrolls.
    """
    if y <= SKY_LAST:
        return (0, 0)
    d = y - VANISH
    g = SQUARE_TEXELS / (SQUARE_PX_PER_DEPTH * d)
    z = CAMERA_F / d
    return (fixed(g), fixed(z / (d + LOOKAHEAD)))


def floor_brightness(y: int) -> float:
    if y <= SKY_LAST:
        return 1.0
    t = (y - SKY_LAST - 1) / (FLOOR_LINES - 1)
    return 1 - FADE_STRENGTH * (1 - t) ** 2


def mode_table() -> bytes:
    # Mode 4 DMA writes $2105..$2108; BG2 is disabled throughout.
    return bytes((8, 0, 0, 0x74, 0, 56, 0, 0, 0x78, 0,
                  127, 7, 0, 0x78, 0, 33, 7, 0, 0x78, 0, 0))


def matrix_table(register: int) -> bytes:
    table = bytearray([SKY_LAST + 1]) + bytes(2)
    for y in range(SKY_LAST + 1, LINES):
        table += bytes([1]) + matrix_line(y)[register].to_bytes(2, "little")
    table += b"\x00"
    assert len(table) == ANGLE_TABLE_BYTES
    return bytes(table)


def rotated_matrix_line(y: int, degrees: int) -> tuple[int, int, int, int]:
    a, d = (word - 65536 if word & 0x8000 else word for word in matrix_line(y))
    angle = math.radians(degrees)
    return (fixed(a / 256 * math.cos(angle)), fixed(-d / 256 * math.sin(angle)),
            fixed(a / 256 * math.sin(angle)), fixed(d / 256 * math.cos(angle)))


def rotation_table(pair: int, degrees: int) -> bytes:
    """Mode 3 HDMA writes adjacent matrix registers as two little-endian words."""
    table = bytearray([SKY_LAST + 1]) + bytes(4)
    for y in range(SKY_LAST + 1, LINES):
        values = rotated_matrix_line(y, degrees)
        table += bytes([1]) + words_bytes(values[pair * 2:pair * 2 + 2])
    return bytes(table + b"\x00")


def with_rotation_tables(payload: bytes, offsets: dict[str, int]) -> tuple[bytes, dict[str, int]]:
    data, result = bytearray(payload), dict(offsets)
    if "rot_ab" not in result:
        for pair, name in enumerate(("rot_ab", "rot_cd")):
            result[name] = len(data)
            for degrees in ROTATION_DEGREES:
                data += rotation_table(pair, degrees)
    result["count_rotation_table"] = len(rotation_table(0, 0))
    for left, name in ((True, "bar_left"), (False, "bar_right")):
        if name not in result:
            result[name] = len(data)
            for height in range(0, 73, 2):
                for row in range(9):
                    state = min(4, max(0, (height - (64 - row * 8)) // 2))
                    if height == 72 and row == 0:
                        state = 5
                    data.append(state * (6 if row == 0 else 5) if left else state)
    if len(data) > 0x10000:
        raise ValueError(f"graphics bank overflows: {len(data)} bytes")
    return bytes(data), result


def text_brightness(y: int) -> float:
    return max(0.0, min(1.0, (y - 7) / 8, (64 - y) / 8))


def colour_table(rgb: tuple[int, int, int], text_rgb: tuple[int, int, int]) -> bytes:
    table = bytearray()
    for y in range(LINES):
        source, brightness = (text_rgb, text_brightness(y)) if y < 64 else (rgb, floor_brightness(y))
        scaled = tuple(round(c * brightness) for c in source)
        table += bytes([1]) + words_bytes([bgr555(*scaled)])
    table += b"\x00"
    assert len(table) == COLOUR_TABLE_BYTES
    return bytes(table)


def address_table() -> bytes:
    """Reset CGRAM to index 1 for text colors above, floor colors below."""
    return bytes([1, 1]) * LINES + b"\x00"


def tile_4bpp(pixels: list[list[int]]) -> bytes:
    out = bytearray(32)
    for row in range(8):
        for plane_pair, base in ((0, 0), (2, 16)):
            low = high = 0
            for col in range(8):
                value = pixels[row][col]
                bit = 0x80 >> col
                if value & (1 << plane_pair):
                    low |= bit
                if value & (1 << (plane_pair + 1)):
                    high |= bit
            out[base + row * 2] = low
            out[base + row * 2 + 1] = high
    return bytes(out)


def floor_rows(char_map: list[list[int]]) -> tuple[list[int], list[bytes]]:
    """Interleave the map's low bytes with flat character pixels in the high bytes."""
    templates: list[bytes] = []
    indices: list[int] = []
    for row in range(FLOOR_ROWS):
        data = bytearray(256)
        for column in range(128):
            data[column * 2] = char_map[row][column]
            if row == 0:
                data[column * 2 + 1] = 1 + column // 64
        template = bytes(data)
        if template not in templates:
            templates.append(template)
        indices.append(templates.index(template))
    if len(templates) > FLOOR_TEMPLATES:
        raise ValueError(f"floor needs {len(templates)} row templates, at most {FLOOR_TEMPLATES} fit")
    return indices, templates


def build_payload(art: dict[str, bytes], char_map: list[list[int]],
                  sky: tuple[int, int, int], blue: tuple[int, int, int], grey: tuple[int, int, int],
                  text_font: bytes) -> tuple[bytes, dict[str, int]]:
    indices, templates = floor_rows(char_map)
    payload = bytearray()
    offsets: dict[str, int] = {}

    def place(name: str, data: bytes, align: int = 1) -> None:
        while len(payload) % align:
            payload.append(0)
        offsets[name] = len(payload)
        payload.extend(data)

    for name, data in art.items():
        place(name, data)
    place("text_font", text_font)
    place("floor_idx", bytes(indices))
    place("floor_tpl", b"".join(templates).ljust(FLOOR_TEMPLATES * 256, b"\x00"), align=256)
    place("mat_a", matrix_table(0))
    place("mat_d", matrix_table(1))
    place("cg_addr", address_table())
    place("cg_blue", colour_table(blue, TEXT_GREY))
    place("cg_grey", colour_table(grey, TEXT_BLUE))
    place("hdma_mode", mode_table())
    place("pal_floor", words_bytes([bgr555(*sky), bgr555(*blue), bgr555(*grey),
                                   bgr555(32, 96, 255)]))
    offsets["count_frames"] = len(art["obj_tracks"]) // 16
    offsets["count_objects"] = len(art["obj_templates"]) // 8
    return with_rotation_tables(bytes(payload), offsets)


def load_payload(directory: Path = ASSET_DIR) -> tuple[bytes, dict[str, int]]:
    payload = (directory / PAYLOAD_NAME).read_bytes()
    offsets = json.loads((directory / OFFSETS_NAME).read_text())
    return with_rotation_tables(payload, offsets)


def assembler_defines(base: int, offsets: dict[str, int]) -> dict[str, int]:
    return {f"GFX_{name.upper()}": (offset if name.startswith("count_") else base + offset)
            for name, offset in offsets.items()}


def main() -> int:
    from PIL import Image
    from ocp_font import parse_plfont88_cp437

    glyphs = parse_plfont88_cp437((ASSET_DIR.parent / "fonts" / "font8x8.inc.c").read_text())
    art = scene_objects.build_art(ASSET_DIR, tile_4bpp,
                                  lambda rgb: words_bytes([bgr555(*rgb)]))
    # Separate glyph banks select CGRAM 1 (gray) or 2 (blue) without another HDMA channel.
    text_font = b"".join(bytes(value for bits in glyph for value in
                              ((bits, 0) if bank == 0 else (0, bits)))
                         for bank in range(2) for glyph in glyphs)
    floor_img = Image.open(ASSET_DIR / "cubic_floor_1024.png").convert("RGB")
    colours = floor_img.getcolors(maxcolors=4)
    if colours is None or len(colours) != 2:
        raise SystemExit("the floor texture must have exactly two colours")
    blue = next(rgb for _, rgb in colours if rgb[2] > rgb[0])
    grey = next(rgb for _, rgb in colours if rgb != blue)
    char_map = []
    for row in range(128):
        line = []
        for column in range(128):
            x = (column * 8 + 4) * floor_img.size[0] // 1024
            y = (row * 8 + 4) * floor_img.size[1] // 1024
            line.append(0 if floor_img.getpixel((x, y)) == blue else 1)
        char_map.append(line)
    payload, offsets = build_payload(art, char_map, SKY_BGR, blue, grey, text_font)
    (ASSET_DIR / PAYLOAD_NAME).write_bytes(payload)
    (ASSET_DIR / OFFSETS_NAME).write_text(json.dumps(offsets, indent=2) + "\n")
    print(f"wrote {len(payload)} bytes to {ASSET_DIR / PAYLOAD_NAME}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
