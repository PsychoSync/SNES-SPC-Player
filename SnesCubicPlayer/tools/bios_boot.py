"""Assets for the experimental player's simulated BIOS screen."""

from pathlib import Path

from dual_layer_font import read_png_rgba
from lzss_codec import BLOCK_SIZE, lzss_encode_block

FONT = Path(__file__).resolve().parent.parent / "assets" / "fonts" / "bios_font.1bpp"
ART = Path(__file__).resolve().parent.parent / "assets" / "bios"
WIDTH = 64
ROWS = 14
LINES = (
    "      SNES CUBIC PLAYER BIOS  v1.0",
    "      SNES SPC PLAYER PROJECT",
    "      65C816 CPU @ 3.58MHz",
    "",
    " Memory Test :    0K",
    "",
    "",
    "",
    "",
    "",
    " Simulated power-on self test",
    "",
    " Press any button to continue",
    " SNES-CUBIC-PLAYER / 512x224",
)


def build_bios_assets() -> tuple[bytes, bytes, bytes, bytes]:
    font = FONT.read_bytes()
    if len(font) != 95 * 16:
        raise ValueError(f"{FONT}: expected 95 8x16 glyphs")
    if len(LINES) != ROWS:
        raise ValueError("BIOS screen must have 14 rows")
    pairs: dict[tuple[int, int], int] = {}
    screen = bytearray()
    def encode(line: str) -> bytes:
        if len(line) > WIDTH or any(not 32 <= ord(ch) <= 126 for ch in line):
            raise ValueError(f"invalid BIOS screen line: {line!r}")
        encoded = line.ljust(WIDTH).encode("ascii")
        result = bytearray()
        for col in range(0, WIDTH, 2):
            pair = (encoded[col] - 32, encoded[col + 1] - 32)
            if pair not in pairs:
                if len(pairs) == 256:
                    raise ValueError("BIOS screen exceeds the 1024-tile SNES limit")
                pairs[pair] = len(pairs)
            result.append(pairs[pair])
        return bytes(result)

    for line in LINES:
        screen.extend(encode(line))
    current = [bytes(screen[row * 32:row * 32 + 32]) for row in range(ROWS)]
    animation = bytearray()

    def update(row: int, text: str, delay: int) -> None:
        encoded = encode(text)
        changed = [i for i in range(32) if encoded[i] != current[row][i]]
        if not changed:
            return
        start, end = changed[0], changed[-1] + 1
        animation.append(delay)
        animation.extend((0x3000 + row * 64 + start).to_bytes(2, "little"))
        animation.append(end - start)
        animation.extend(encoded[start:end])
        current[row] = encoded

    for value in range(1, 129):
        update(4, f" Memory Test : {value:4}K", 1)
    update(4, " Memory Test :  128K OK", 12)
    for row, label in (
        (6, " Detecting SPC700 audio "),
        (7, " Initializing music player "),
        (8, " I am not an atomic playboy "),
    ):
        label = label.ljust(28)
        update(row, label, 18)
        for count in range(1, 11):
            update(row, label + "." * count, 3)
        update(row, label + "." * 10 + " OK", 3)
    animation.extend(b"\x00")
    if len(animation) > 2048:
        raise ValueError("BIOS animation exceeds its 2 KB allocation")
    data = bytes(animation).ljust(2048, b"\0")
    compressed = b"".join(lzss_encode_block(data[i:i + BLOCK_SIZE])
                          for i in range(0, len(data), BLOCK_SIZE))
    return font, bytes(value for pair in pairs for value in pair), bytes(screen), compressed


def build_bios_art() -> bytes:
    """Encode the supplied images as mode 5 BG1 tiles and a 32x32 map."""
    canvas = bytearray(512 * 80)
    colors = {(19, 19, 19): 1, (31, 31, 0): 2, (0, 31, 0): 3}
    for name, x0, expected in (
        ("leftbanner.png", 0, (43, 53)),
        ("EnergySC.png", 384, (128, 79)),
    ):
        width, height, rgba = read_png_rgba(ART / name)
        if (width, height) != expected:
            raise ValueError(f"{name}: expected {expected}, got {(width, height)}")
        for y in range(height):
            for x in range(width):
                offset = (y * width + x) * 4
                r, g, b, alpha = rgba[offset:offset + 4]
                if alpha not in (0, 255):
                    raise ValueError(f"{name}: partially transparent pixel at {x},{y}")
                rgb = (r >> 3, g >> 3, b >> 3)
                if alpha and rgb != (0, 0, 0):
                    if rgb not in colors:
                        raise ValueError(f"{name}: unsupported color at {x},{y}: {rgb}")
                    canvas[y * 512 + x0 + x] = colors[rgb]

    blank = bytes(128)
    pairs = {blank: 0}
    tilemap = bytearray()
    for y in range(32):
        for x in range(32):
            if y < 10:
                pair = b"".join(
                    canvas[(y * 8 + row) * 512 + x * 16:
                           (y * 8 + row) * 512 + x * 16 + 16]
                    for row in range(8)
                )
            else:
                pair = blank
            if pair not in pairs:
                pairs[pair] = len(pairs)
            tilemap += (0x0400 | pairs[pair] * 2).to_bytes(2, "little")

    tiles = bytearray()
    for pair in pairs:
        for half in range(2):
            for row in range(8):
                pixels = pair[row * 16 + half * 8:row * 16 + half * 8 + 8]
                for plane in range(2):
                    tiles.append(sum(((pixel >> plane) & 1) << (7 - x)
                                     for x, pixel in enumerate(pixels)))
            tiles.extend(bytes(16))
    if len(tiles) > 8192:
        raise ValueError("BIOS artwork exceeds its 8 KB tile allocation")
    data = bytes(tiles).ljust(8192, b"\0") + bytes(tilemap)
    return b"".join(lzss_encode_block(data[i:i + BLOCK_SIZE])
                    for i in range(0, len(data), BLOCK_SIZE))
