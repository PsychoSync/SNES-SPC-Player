"""Graphics data for the CUBIC scene (graphics mode 2).

The scene is a Mode 7 floor with OBJ sprites on top. Mode 7 uses the low bytes of the
first 16K VRAM words (its map) and the high bytes of the same words (its characters).
The OBJ tiles therefore live in the upper 16K words, from name base 2 (word $4000),
with 16 tiles per name row so that 64x64 sprites can share the table.

Payload layout (one 64 KB bank, see build_rom.py GFX_OFF). Offsets are written to
cubic_scene.json and passed to the assembler as GFX_* constants:

    dice        16 frames of 2048 bytes (the agent's 4bpp layout, 8 tiles per row)
    logo_obj    8192 bytes, names 0..255 with 16 tiles per name row
    floor_idx   128 bytes, row template number for each Mode 7 map row
    floor_tpl   4 x 256 bytes, row templates (interleaved low = map byte, high = character pixel)
                 aligned to a 256-byte boundary so the CPU address is base + index * 256
    vofs_base   673 bytes, direct-mode HDMA table for Mode 7 VOFS (copied to WRAM, scrolled per frame)
    hdma_a      673 bytes, direct-mode HDMA table for Mode 7 matrix A (2 writes per line)
    hdma_tm     449 bytes, direct-mode HDMA table for TM (sky lines hide the floor layer)
    pal_obj     64 bytes, CGRAM 128..159 (dice palette then logo palette)
    pal_floor   6 bytes, CGRAM 0..2 (sky, blue, grey)

Mode 7 VRAM holds the map (low bytes) and the characters (high bytes) in the same words, so
every row template is written in full. Only characters 0 and 1 are used: flat blue and grey.

Only the pure functions run without Pillow. Regenerate the committed binary with a Python that
has Pillow installed:
    python3 tools/gfx_scene.py
"""

from __future__ import annotations

import json
from pathlib import Path

LINES = 224
HORIZON = 64                    # last sky line; the floor starts on the line after it
FLOOR_DEPTH_OFFSET = 16         # depth of the first floor line; keeps the far floor from aliasing
FLOOR_SCALE = 340               # matrix A = FLOOR_SCALE / depth texels per pixel (8.8 fixed point)
# texel row = FLOOR_K / depth. Chosen so that the nearest line has the same texels per pixel
# horizontally and vertically, which keeps the checker squares square at the bottom.
FLOOR_K = FLOOR_SCALE * (LINES - HORIZON + FLOOR_DEPTH_OFFSET)
TM_SKY = 0x10                   # OBJ only: the Mode 7 layer is off above the horizon
TM_FLOOR = 0x11                 # OBJ and BG1
# Depth fade: the floor is subtracted by a fixed colour (colour math on BG1 only), which darkens it
# towards the horizon. 31 is black; the sprites are excluded from colour math, so they keep their colour.
FADE_DARK = 26
FLOOR_ROWS = 128
FLOOR_TEMPLATES = 4
DICE_FRAMES = 16
DICE_FRAME_BYTES = 2048
LOGO_TILES_W = 24               # 192 pixels
LOGO_TILES_H = 6                # 42 pixels, padded to 48
SKY_BGR = (0, 0, 0)

OFFSETS_NAME = "cubic_scene.json"
PAYLOAD_NAME = "cubic_scene.bin"
ASSET_DIR = Path(__file__).resolve().parent.parent / "assets" / "graphics"


def bgr555(red: int, green: int, blue: int) -> int:
    return (red >> 3) | ((green >> 3) << 5) | ((blue >> 3) << 10)


def words_bytes(values: list[int]) -> bytes:
    return b"".join(v.to_bytes(2, "little") for v in values)


def vofs_value(y: int) -> int:
    """13-bit Mode 7 vertical offset that puts texture row Y on line y (D = 1.0, so Y = y + VOFS)."""
    if y <= HORIZON:
        return 0
    depth = y - HORIZON + FLOOR_DEPTH_OFFSET
    texel_row = round(FLOOR_K / depth)
    offset = (texel_row - y) % 1024
    if offset >= 512:
        offset -= 1024
    return offset & 0x1FFF


def matrix_a(y: int) -> int:
    """Mode 7 matrix A (8.8 fixed point, texels per pixel) for line y. Sky lines are not drawn."""
    if y <= HORIZON:
        return 0
    depth = y - HORIZON + FLOOR_DEPTH_OFFSET
    return min(round(FLOOR_SCALE * 256 / depth), 0x7FFF)


def fade_value(y: int) -> int:
    """Fixed-colour intensity (0-31) that subtracts from the floor on line y: strongest at the horizon."""
    if y <= HORIZON:
        return 0
    t = (y - HORIZON - 1) / (LINES - HORIZON - 1)
    return round(FADE_DARK * (1 - t))


def fade_table() -> bytes:
    """Direct-mode HDMA table for $2132 (COLDATA), one byte per line. The top three bits select
    blue, green and red, so $E0 | n sets all three components to n."""
    table = bytearray()
    for y in range(LINES):
        table += bytes([1, 0xE0 | fade_value(y)])
    return bytes(table + b"\x00")


def hdma_tables() -> tuple[bytes, bytes, bytes]:
    """(VOFS table, matrix A HDMA table, TM HDMA table). All three are direct-mode HDMA tables:
    count 1 then the data for one line, and a zero byte ends each table.

    The VOFS table is copied to WRAM and rewritten with the floor scroll added every frame.
    """
    vofs = bytearray()
    matrix = bytearray()
    tm = bytearray()
    for y in range(LINES):
        vofs += bytes([1]) + vofs_value(y).to_bytes(2, "little")
        matrix += bytes([1]) + matrix_a(y).to_bytes(2, "little")
        tm += bytes([1, TM_SKY if y <= HORIZON else TM_FLOOR])
    return bytes(vofs + b"\x00"), bytes(matrix + b"\x00"), bytes(tm + b"\x00")


def dice_frames(raw: bytes) -> bytes:
    if len(raw) != DICE_FRAMES * DICE_FRAME_BYTES:
        raise ValueError(f"dice file must be {DICE_FRAMES * DICE_FRAME_BYTES} bytes, got {len(raw)}")
    return raw


def logo_obj(indices: list[list[int]]) -> bytes:
    """8192 bytes of 4bpp tiles for three 64x64 logo sprites.

    indices[y][x] is the palette index (0 = transparent) for a 192x48 logo. Name n of band
    0 (names 0..127) holds sprite 0 in columns 0..7 and sprite 1 in columns 8..15. Band 1
    (names 128..255) holds sprite 2 in columns 0..7.
    """
    tiles = bytearray(256 * 32)
    for name in range(256):
        sprite, column, row = logo_name_tile(name)
        if sprite is None:
            continue
        logo_column = sprite * 8 + column
        pixels = [[0] * 8 for _ in range(8)]
        if row < LOGO_TILES_H:
            for py in range(8):
                for px in range(8):
                    pixels[py][px] = indices[row * 8 + py][logo_column * 8 + px]
        tiles[name * 32:(name + 1) * 32] = tile_4bpp(pixels)
    return bytes(tiles)


def logo_name_tile(name: int) -> tuple[int | None, int, int]:
    """(sprite, tile column inside the sprite, tile row) for an OBJ name in the logo area."""
    band, rest = divmod(name, 128)
    row, column = divmod(rest, 16)
    if band == 0:
        return (column // 8, column % 8, row)
    if column < 8:
        return (2, column, row)
    return (None, 0, row)


def tile_4bpp(pixels: list[list[int]]) -> bytes:
    """One 8x8 tile in SNES 4bpp planar form: bitplanes 0 and 1 for each row, then 2 and 3."""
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
    """Row templates for the Mode 7 map. Returns (template number per row, unique templates).

    char_map[row][column] is the character (0 or 1) of each 8x8 texel cell of the 1024x1024
    texture. Character 0 is drawn in palette slot 1 and character 1 in slot 2. Row 0 of
    the VRAM map shares its words with the character data, so its high bytes carry the
    palette slot of the characters that live there (words 0..63 and 64..127).
    """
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


def build_payload(dice: bytes, logo: bytes, char_map: list[list[int]],
                  sky: tuple[int, int, int], blue: tuple[int, int, int], grey: tuple[int, int, int],
                  dice_pal: bytes, logo_pal: bytes) -> tuple[bytes, dict[str, int]]:
    """The whole graphics bank and the offset of each part (offsets are from the bank start)."""
    indices, templates = floor_rows(char_map)
    vofs, matrix, tm = hdma_tables()
    payload = bytearray()
    offsets: dict[str, int] = {}

    def place(name: str, data: bytes, align: int = 1) -> None:
        while len(payload) % align:
            payload.append(0)
        offsets[name] = len(payload)
        payload.extend(data)

    place("dice", dice)
    place("logo_obj", logo)
    place("floor_idx", bytes(indices))
    place("floor_tpl", b"".join(templates).ljust(FLOOR_TEMPLATES * 256, b"\x00"), align=256)
    place("vofs_base", vofs)
    place("hdma_a", matrix)
    place("hdma_tm", tm)
    place("hdma_fade", fade_table())
    place("pal_obj", dice_pal + logo_pal)
    place("pal_floor", words_bytes([bgr555(*sky), bgr555(*blue), bgr555(*grey)]))
    if len(payload) > 0x10000:
        raise ValueError(f"graphics bank overflows: {len(payload)} bytes")
    return bytes(payload), offsets



def load_payload(directory: Path = ASSET_DIR) -> tuple[bytes, dict[str, int]]:
    """The committed payload and its offsets (no Pillow needed)."""
    payload = (directory / PAYLOAD_NAME).read_bytes()
    offsets = json.loads((directory / OFFSETS_NAME).read_text())
    return payload, offsets


def assembler_defines(base: int, offsets: dict[str, int]) -> dict[str, int]:
    """GFX_* constants for the assembler: CPU addresses of each part."""
    return {f"GFX_{name.upper()}": base + offset for name, offset in offsets.items()}


def main() -> int:
    # Pillow is only needed to convert the source images.
    from PIL import Image

    logo_img = Image.open(ASSET_DIR / "cubic_logo_192.png").convert("RGBA")
    if logo_img.size != (LOGO_TILES_W * 8, 42):
        raise SystemExit(f"logo must be 192x42, got {logo_img.size}")
    rgb = logo_img.convert("RGB")
    quant = rgb.quantize(colors=15)
    palette = quant.getpalette()[:45]
    logo_pal_words = [0] + [bgr555(palette[i * 3], palette[i * 3 + 1], palette[i * 3 + 2]) for i in range(15)]
    logo_pal = words_bytes(logo_pal_words)
    indices = [[0] * (LOGO_TILES_W * 8) for _ in range(LOGO_TILES_H * 8)]
    for y in range(42):
        for x in range(LOGO_TILES_W * 8):
            if logo_img.getpixel((x, y))[3] >= 128:
                indices[y][x] = quant.getpixel((x, y)) + 1

    floor_img = Image.open(ASSET_DIR / "cubic_floor_1024.png").convert("RGB")
    colours = floor_img.getcolors(maxcolors=4)
    colours = sorted(colours, reverse=True)[:2]
    if len(colours) != 2:
        raise SystemExit("the floor texture must have exactly two colours")
    blue = next(rgb_value for _, rgb_value in colours if rgb_value[2] > rgb_value[0])
    grey = next(rgb_value for _, rgb_value in colours if rgb_value != blue)
    char_map = []
    for row in range(128):
        line = []
        for column in range(128):
            x = (column * 8 + 4) * floor_img.size[0] // 1024
            y = (row * 8 + 4) * floor_img.size[1] // 1024
            pixel = floor_img.getpixel((x, y))
            line.append(0 if pixel == blue else 1)
        char_map.append(line)

    dice = dice_frames((ASSET_DIR / "dice_spin" / "dice_spin_4bpp.bin").read_bytes())
    dice_pal = (ASSET_DIR / "dice_spin" / "dice_spin_4bpp.pal").read_bytes()
    if len(dice_pal) != 32:
        raise SystemExit("the dice palette must be 32 bytes")

    payload, offsets = build_payload(dice, logo_obj(indices), char_map, SKY_BGR, blue, grey,
                                     dice_pal, logo_pal)
    (ASSET_DIR / PAYLOAD_NAME).write_bytes(payload)
    (ASSET_DIR / OFFSETS_NAME).write_text(json.dumps(offsets, indent=2) + "\n")
    print(f"wrote {len(payload)} bytes to {ASSET_DIR / PAYLOAD_NAME}")
    print(f"floor templates: {len(set(floor_rows(char_map)[0]))} rows, {len(floor_rows(char_map)[1])} unique")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
