#!/usr/bin/env python3
"""Generate the Mode 5 interlace demo assets and assemble the HiROM image with the embedded SPC snapshots."""

from __future__ import annotations

import argparse
import colorsys
import json
from dataclasses import dataclass
import math
import struct
import subprocess
import sys
import zlib
from collections import Counter
from itertools import groupby
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"
PLAYER = ROOT.parent / "snes-spc-player"
PLAYER_ASSETS = PLAYER / "assets"
ASSETS = ROOT / "assets"
DEFAULT_WALLPAPER = ASSETS / "wallpaper.png"
DEFAULT_WALLPAPER_224 = ASSETS / "wallpaper224.png"
LOGO_PATH = ASSETS / "spc-logo.png"
LOGO_WIDTH = 128
LOGO_HEIGHT = 16
FONT_SOURCE = PLAYER / "tools"
FONT_CHARS = set(" %+-./0123456789:>ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")

MAP_COLUMNS = 32
MAP_ROWS = 64
# Panel geometry, in 16x8 hi-res map cells (a cell is 8 field pixels by 4 field lines).
PANEL_LEFT, PANEL_RIGHT = 2, 29
PANEL_TOP, PANEL_BOTTOM = 9, 42
# Two half-width stat boxes under the story box, with a two-cell gap.
STAT_TOP, STAT_BOTTOM = 45, 53
STAT_BOXES = ((2, 14), (17, 29))
TEXT_LEFT, TEXT_RIGHT = 3, 28
TEXT_FIRST_ROW, TEXT_LAST_ROW = 11, 39
LINE_STEP = 2
OUTLINE = 2
WINDOW_CHARS = (TEXT_RIGHT - TEXT_LEFT + 1) * 2  # characters visible in the scrolling line
# The scroll reads up to this many characters past the end of a loop.
RIBBON_MARGIN = 56
# The scrolling line borrows the last 26 character pairs of BG2's 512.
DEDICATED_PAIR = 512 - 26
# Stat boxes: four 16 px text rows, left box lists tracks, right box shows state and controls.
STAT_ROWS = (46, 48, 50, 52)
STAT_TEXT_LEFT, STAT_TEXT_RIGHT = 3, 13
STAT_RIGHT_FIRST = 18
# Power-of-two strides so the ROM indexes these tables with shifts only.
STATUS_SLOTS = 32  # per state: LOADING, PLAYING, PAUSED, ERROR, NOT PLAYING (19 tracks + room)
STATUS_STRIDE = 32  # bytes per status entry (11 map words used)
BANK_STRIDE = 128  # bytes per bank cursor variant (88 used)
BANK_NAME_CHARS = 18  # fits after the "  > " cursor in the bank list
CONTROL_LINES = ("START  PLAY/PAUSE", "L/R  PREV/NEXT", "Y:BANK / X+SEL:VOICES")
SHADOW_X, SHADOW_Y = 12, 12
BANNER_SX, BANNER_SY, BANNER_TOP, BANNER_OUTLINE = 5, 4, 20, 3


def snes_color(red: int, green: int, blue: int) -> int:
    return (blue >> 3) << 10 | (green >> 3) << 5 | (red >> 3)


def snes_color_nearest(red: int, green: int, blue: int) -> int:
    """Nearest 15-bit SNES color; 8-bit values that came from a 5-bit grid map back exactly."""
    return ((blue * 31 + 127) // 255) << 10 | ((green * 31 + 127) // 255) << 5 | ((red * 31 + 127) // 255)


def make_palette(wallpaper_colors: list[int]) -> bytes:
    colors = [0] * 64
    colors[1] = snes_color(8, 16, 48)
    colors[2] = snes_color(215, 245, 255)
    colors[3] = snes_color(0, 0, 0)
    for index in range(1, 16):
        red, green, blue = colorsys.hsv_to_rgb((index - 1) / 15, 0.85, 0.95)
        colors[16 + index] = snes_color(int(red * 255), int(green * 255), int(blue * 255))
    # Palette 2 holds the wallpaper; its index 0 is transparent, so the backdrop shows that color.
    colors[0] = wallpaper_colors[0]
    for index, color in enumerate(wallpaper_colors):
        colors[32 + index] = color
    return b"".join(color.to_bytes(2, "little") for color in colors)


def encode_4bpp(rows: list[list[int]]) -> bytes:
    data = bytearray()
    for plane_pair in range(2):
        for row in rows:
            for plane in (plane_pair * 2, plane_pair * 2 + 1):
                value = 0
                for column, color in enumerate(row):
                    value |= ((color >> plane) & 1) << (7 - column)
                data.append(value)
    return bytes(data)


CELL_WIDTH = 16
CELL_HEIGHT = 8
SCREEN_WIDTH = 512
SCREEN_HEIGHT = 448
MAX_CHARS = 1024  # 10-bit character names address 1024 characters
MAX_CELLS = 512  # hi-res cells: two characters each


@dataclass(frozen=True)
class Screen:
    """Frame geometry. Hi-res is 512x448 with 16x8 cells; low-res is 256x224 with 8x8 cells."""

    width: int
    height: int
    cell_width: int
    map_rows: int  # tilemap rows in VRAM: two screens for hi-res, one for low-res

    @property
    def cols(self) -> int:
        return self.width // self.cell_width

    @property
    def rows(self) -> int:
        return self.height // CELL_HEIGHT

    @property
    def chars_per_cell(self) -> int:
        return self.cell_width // 8

    @property
    def max_cells(self) -> int:
        return MAX_CHARS // self.chars_per_cell

    @property
    def pixel_aspect(self) -> float:
        """Display width of a pixel over its height (4:3 display)."""
        return (4 / self.width) / (3 / self.height)


HIRES = Screen(SCREEN_WIDTH, SCREEN_HEIGHT, CELL_WIDTH, 64)
LORES = Screen(256, 224, 8, 32)
TUNNEL_COLORS = 4
PHASES = 64


def tunnel_rings(screen: Screen, twist: float) -> list[list[int]]:
    """Per-pixel count of nested squares containing the pixel.

    Each square is the previous one scaled and rotated so that its corners
    land exactly on the previous square's edges.
    """
    scale = math.hypot(1 - twist, twist)
    turn = math.atan2(twist, 1 - twist)
    center_x = screen.width / 2 - 0.5
    center_y = screen.height / 2 - 0.5
    squares = []
    size = screen.height / 2 * 1.95
    k = 0
    while size * scale**k >= 1.5:
        angle = math.pi / 4 + k * turn
        radius = size * scale**k
        squares.append(
            [
                (radius * math.cos(angle + i * math.pi / 2), radius * math.sin(angle + i * math.pi / 2))
                for i in range(4)
            ]
        )
        k += 1

    def inside(x: float, y: float, poly) -> bool:
        for i in range(4):
            ax, ay = poly[i]
            bx, by = poly[(i + 1) % 4]
            if (bx - ax) * (y - ay) - (by - ay) * (x - ax) < 0:
                return False
        return True

    image = []
    for py in range(screen.height):
        row = []
        y = py - center_y
        for px in range(screen.width):
            x = (px - center_x) * screen.pixel_aspect
            low, high = 0, len(squares)
            while low < high:
                mid = (low + high) // 2
                if inside(x, y, squares[mid]):
                    low = mid + 1
                else:
                    high = mid
            row.append(low)
        image.append(row)
    return image


def make_bg1(screen: Screen = HIRES) -> tuple[bytes, bytes]:
    """Return BG1 4bpp characters and a map of the screen's cells (one name per 8x8 character)."""
    for twist in (0.16, 0.18, 0.2, 0.22, 0.24, 0.26, 0.28, 0.3, 0.32):
        rings = tunnel_rings(screen, twist)
        cells: dict[tuple, int] = {}
        grid = []
        for cell_y in range(screen.rows):
            row = []
            for cell_x in range(screen.cols):
                key = tuple(
                    tuple(
                        rings[cell_y * CELL_HEIGHT + y][cell_x * screen.cell_width + x] % TUNNEL_COLORS + 1
                        for x in range(screen.cell_width)
                    )
                    for y in range(CELL_HEIGHT)
                )
                row.append(cells.setdefault(key, len(cells)))
            grid.append(row)
        print(f"twist {twist}: {len(cells)} unique cells")
        if len(cells) <= screen.max_cells:
            break
    else:
        raise ValueError("tunnel does not fit in VRAM")

    tiles = bytearray()
    for key in cells:
        for half in range(screen.chars_per_cell):
            tiles.extend(encode_4bpp([list(row[half * 8 : half * 8 + 8]) for row in key]))

    entries = [0] * (MAP_COLUMNS * screen.map_rows)
    for cell_y, row in enumerate(grid):
        for cell_x, index in enumerate(row):
            entries[cell_y * MAP_COLUMNS + cell_x] = screen.chars_per_cell * index | 1 << 10
    return bytes(tiles), b"".join(entry.to_bytes(2, "little") for entry in entries)


def read_png(path: Path, keep_alpha: bool = False) -> tuple[int, int, list[list[int | None]]]:
    """Decode a non-interlaced 8-bit PNG (or palette PNG at 1/2/4/8 bits) to SNES colors.

    Alpha is composited over white. With keep_alpha, fully transparent pixels are None instead.
    Returns width, height and rows of 15-bit SNES colors.
    """
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path} is not a PNG file")
    pos = 8
    header = palette = transparency = None
    compressed = []
    while pos + 8 <= len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        kind = data[pos + 4 : pos + 8]
        body = data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"PLTE":
            palette = [tuple(body[i : i + 3]) for i in range(0, len(body), 3)]
        elif kind == b"tRNS":
            transparency = body
        elif kind == b"IDAT":
            compressed.append(body)
        elif kind == b"IEND":
            break
    if header is None:
        raise ValueError(f"{path} has no PNG header")
    width, height, depth, color_type, _, _, interlace = header
    if interlace:
        raise ValueError("interlaced PNG files are not supported; save the image without interlacing")
    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}.get(color_type)
    if channels is None:
        raise ValueError(f"unsupported PNG color type {color_type}")
    if color_type == 3 and palette is None:
        raise ValueError("palette PNG has no palette")
    if depth != 8 and not (color_type == 3 or (color_type == 0 and depth in (1, 2, 4, 8))):
        raise ValueError(f"unsupported PNG bit depth {depth} for color type {color_type}")

    bits_per_pixel = channels * depth
    bytes_per_pixel = max(1, bits_per_pixel // 8)
    stride = (width * bits_per_pixel + 7) // 8
    raw = zlib.decompress(b"".join(compressed))
    previous = bytearray(stride)
    lines = []
    pos = 0
    for _ in range(height):
        filter_type = raw[pos]
        line = bytearray(raw[pos + 1 : pos + 1 + stride])
        pos += 1 + stride
        for i in range(stride):
            left = line[i - bytes_per_pixel] if i >= bytes_per_pixel else 0
            up = previous[i]
            upper_left = previous[i - bytes_per_pixel] if i >= bytes_per_pixel else 0
            if filter_type == 1:
                line[i] = (line[i] + left) & 0xFF
            elif filter_type == 2:
                line[i] = (line[i] + up) & 0xFF
            elif filter_type == 3:
                line[i] = (line[i] + (left + up) // 2) & 0xFF
            elif filter_type == 4:
                estimate = left + up - upper_left
                pa, pb, pc = abs(estimate - left), abs(estimate - up), abs(estimate - upper_left)
                predictor = left if pa <= pb and pa <= pc else up if pb <= pc else upper_left
                line[i] = (line[i] + predictor) & 0xFF
            elif filter_type != 0:
                raise ValueError(f"unknown PNG filter {filter_type}")
        lines.append(line)
        previous = line

    def sample(line: bytearray, index: int) -> int:
        if depth == 8:
            return line[index]
        per_byte = 8 // depth
        shift = 8 - depth * (index % per_byte + 1)
        return (line[index // per_byte] >> shift) & ((1 << depth) - 1)

    rows = []
    for line in lines:
        row = []
        for x in range(width):
            if color_type == 3:
                index = sample(line, x)
                red, green, blue = palette[index]
                alpha = transparency[index] if transparency and index < len(transparency) else 255
            elif color_type == 0:
                value = sample(line, x)
                red = green = blue = value * 255 // ((1 << depth) - 1)
                alpha = 255
            else:
                base = x * channels
                if color_type == 4:
                    red = green = blue = line[base]
                    alpha = line[base + 1]
                else:
                    red, green, blue = line[base], line[base + 1], line[base + 2]
                    alpha = line[base + 3] if color_type == 6 else 255
            if keep_alpha and alpha == 0:
                row.append(None)
                continue
            red, green, blue = (
                (c * alpha + 255 * (255 - alpha)) // 255 for c in (red, green, blue)
            )
            row.append(snes_color_nearest(red, green, blue))
        rows.append(row)
    return width, height, rows


def reduce_to_snes_colors(rows: list[list[int]], limit: int = 16) -> tuple[list[list[int]], list[int]]:
    """Map every pixel to one of at most `limit` exact SNES colors (15-bit values).

    Colors already on the SNES grid are kept as they are when there are few enough of them.
    Otherwise the colors are clustered in 5-bit RGB space (weighted by pixel count) and every
    cluster center is itself a valid SNES color.
    """
    counts = Counter(color for row in rows for color in row)
    if len(counts) <= limit:
        return rows, [color for color, _ in counts.most_common()]

    def split(color: int) -> tuple[int, int, int]:
        return color & 31, (color >> 5) & 31, (color >> 10) & 31

    def distance(a: tuple[int, int, int], b: tuple[int, int, int]) -> int:
        return sum((x - y) ** 2 for x, y in zip(a, b))

    points = [(split(color), count) for color, count in counts.items()]
    centers = [max(points, key=lambda point: point[1])[0]]
    while len(centers) < limit:
        centers.append(max(points, key=lambda point: min(distance(point[0], c) for c in centers))[0])

    for _ in range(100):
        sums = [[0, 0, 0, 0] for _ in centers]
        for point, count in points:
            nearest = min(range(len(centers)), key=lambda i: distance(point, centers[i]))
            for channel in range(3):
                sums[nearest][channel] += point[channel] * count
            sums[nearest][3] += count
        updated = [
            tuple(round(total[channel] / total[3]) for channel in range(3)) if total[3] else centers[i]
            for i, total in enumerate(sums)
        ]
        if updated == centers:
            break
        centers = updated

    def pack(center: tuple[int, int, int]) -> int:
        return center[2] << 10 | center[1] << 5 | center[0]

    mapping = {
        color: pack(min(centers, key=lambda c: distance(split(color), c)))
        for color in counts
    }
    reduced = [[mapping[color] for color in row] for row in rows]
    return reduced, [color for color, _ in Counter(c for row in reduced for c in row).most_common()]


def limit_cells(screen: Screen, rows: list[list[int]]) -> list[list[int]]:
    """Keep at most screen.max_cells distinct cells by redirecting rare cells to similar common ones.

    The most common cells are kept as they are. Every other cell is replaced by the kept cell
    that is closest in RGB, so all colors still come from the reduced palette.
    """
    grid = [
        (cell_x, cell_y)
        for cell_y in range(screen.rows)
        for cell_x in range(screen.cols)
    ]

    def cell_key(cell_x: int, cell_y: int) -> tuple[int, ...]:
        return tuple(
            rows[cell_y * CELL_HEIGHT + y][cell_x * screen.cell_width + x]
            for y in range(CELL_HEIGHT)
            for x in range(screen.cell_width)
        )

    keys = {cell: cell_key(*cell) for cell in grid}
    counts = Counter(keys.values())
    if len(counts) <= screen.max_cells:
        return rows

    def channels(key: tuple[int, ...]) -> tuple[int, ...]:
        return tuple(color >> shift & 31 for color in key for shift in (0, 5, 10))

    def mean(channel_values: tuple[int, ...]) -> tuple[float, float, float]:
        return tuple(sum(channel_values[c::3]) / (len(channel_values) // 3) for c in range(3))

    kept = [key for key, _ in counts.most_common(screen.max_cells)]
    kept_set = set(kept)
    kept_channels = [channels(key) for key in kept]
    kept_means = [mean(values) for values in kept_channels]
    replacement: dict[tuple[int, ...], tuple[int, ...]] = {}
    for key in counts:
        if key in kept_set:
            continue
        pixels = channels(key)
        pixel_mean = mean(pixels)
        candidates = sorted(
            range(len(kept)),
            key=lambda i: sum((a - b) ** 2 for a, b in zip(pixel_mean, kept_means[i])),
        )[:16]
        nearest = min(
            candidates,
            key=lambda i: sum((a - b) ** 2 for a, b in zip(pixels, kept_channels[i])),
        )
        replacement[key] = kept[nearest]

    result = [row[:] for row in rows]
    for cell in grid:
        key = keys[cell]
        if key not in replacement:
            continue
        cell_x, cell_y = cell
        source = replacement[key]
        for y in range(CELL_HEIGHT):
            for x in range(screen.cell_width):
                result[cell_y * CELL_HEIGHT + y][cell_x * screen.cell_width + x] = source[y * screen.cell_width + x]
    return result


def load_wallpaper(screen: Screen, path: Path) -> tuple[list[list[int]], list[int]]:
    """Load a wallpaper of exactly screen size, reduced to at most 16 exact SNES colors and screen.max_cells cells."""
    width, height, rows = read_png(path)
    if (width, height) != (screen.width, screen.height):
        raise ValueError(f"wallpaper must be {screen.width}x{screen.height} pixels, got {width}x{height}")
    rows, _ = reduce_to_snes_colors(rows, 16)
    rows = limit_cells(screen, rows)
    counts = Counter(color for row in rows for color in row)
    return rows, [color for color, _ in counts.most_common()]


def make_wallpaper(screen: Screen, rows: list[list[int]], colors: list[int]) -> tuple[bytes, bytes]:
    """Encode the wallpaper like the tunnel: cells on palette 2, index 0 transparent.

    Index 0 is the most common color, so it is the backdrop and needs no tile data.
    """
    index_of = {color: i for i, color in enumerate(colors)}
    cells: dict[tuple, int] = {}
    grid = []
    for cell_y in range(screen.rows):
        grid_row = []
        for cell_x in range(screen.cols):
            key = tuple(
                tuple(
                    index_of[rows[cell_y * CELL_HEIGHT + y][cell_x * screen.cell_width + x]]
                    for x in range(screen.cell_width)
                )
                for y in range(CELL_HEIGHT)
            )
            grid_row.append(cells.setdefault(key, len(cells)))
        grid.append(grid_row)
    if len(cells) > screen.max_cells:
        raise ValueError(
            f"wallpaper has {len(cells)} distinct {screen.cell_width}x{CELL_HEIGHT} cells; "
            f"at most {screen.max_cells} fit. Use a simpler image with fewer edges or areas of fine detail."
        )
    tiles = bytearray()
    for key in cells:
        for half in range(screen.chars_per_cell):
            tiles.extend(encode_4bpp([list(row[half * 8 : half * 8 + 8]) for row in key]))
    entries = [0] * (MAP_COLUMNS * screen.map_rows)
    for cell_y, grid_row in enumerate(grid):
        for cell_x, index in enumerate(grid_row):
            entries[cell_y * MAP_COLUMNS + cell_x] = screen.chars_per_cell * index | 2 << 10
    return bytes(tiles), b"".join(entry.to_bytes(2, "little") for entry in entries)


def load_logo(screen: Screen, path: Path) -> tuple[list[list[int]], list[int]]:
    """Load the 128x16 logo and tile it over the whole screen, reduced like a picture."""
    width, height, rows = read_png(path)
    if (width, height) != (LOGO_WIDTH, LOGO_HEIGHT):
        raise ValueError(f"logo must be {LOGO_WIDTH}x{LOGO_HEIGHT} pixels, got {width}x{height}")
    rows, _ = reduce_to_snes_colors(rows, 16)
    tiled = [
        [rows[y % LOGO_HEIGHT][x % LOGO_WIDTH] for x in range(screen.width)]
        for y in range(screen.height)
    ]
    tiled = limit_cells(screen, tiled)
    counts = Counter(color for row in tiled for color in row)
    return tiled, [color for color, _ in counts.most_common()]
def make_cycle() -> bytes:
    """Four CGRAM colors per phase; stepping phases makes the rings travel."""
    data = bytearray()
    for phase in range(PHASES):
        for i in range(TUNNEL_COLORS):
            hue = (phase / PHASES - i / TUNNEL_COLORS) % 1.0
            red, green, blue = colorsys.hsv_to_rgb(hue, 0.9, 0.95)
            data.extend(snes_color(int(red * 255), int(green * 255), int(blue * 255)).to_bytes(2, "little"))
    return bytes(data)


def make_bwcycle() -> bytes:
    """White/grey/black/grey rings; each phase shifts them by one ring."""
    colors = [0x7FFF, 0x294A, 0x0000, 0x294A]  # white, grey, black, grey
    data = bytearray()
    for phase in range(4):
        for i in range(TUNNEL_COLORS):
            data.extend(colors[(i + phase) % TUNNEL_COLORS].to_bytes(2, "little"))
    return bytes(data)


def load_font() -> bytes:
    sys.path.insert(0, str(FONT_SOURCE))
    from build_rom import make_font

    return make_font()


def glyph_tile(font: bytes, character: str) -> bytes:
    offset = (ord(character) - 0x20) * 16
    tile = bytearray()
    for row in range(8):
        plane0 = font[offset + row * 2]
        tile.extend((plane0, 0))
    return bytes(tile)


def bank_names(names: list[str] | None) -> list[str]:
    """Return the three bank names, falling back to "BANK N" for blank entries."""
    defaults = [f"BANK {number}" for number in range(1, BANKS + 1)]
    if names is None:
        return defaults
    if len(names) != BANKS:
        raise ValueError(f"the manifest needs {BANKS} bank names, got {len(names)}")
    result = []
    for name, default in zip(names, defaults):
        name = name.strip()
        if not name:
            result.append(default)
            continue
        if len(name) > BANK_NAME_CHARS:
            raise ValueError(f"bank name {name!r} is longer than {BANK_NAME_CHARS} characters")
        unsupported = sorted(set(name) - FONT_CHARS)
        if unsupported:
            raise ValueError(f"bank name {name!r} contains unsupported characters: {''.join(unsupported)}")
        result.append(name)
    return result


def clean_text(text: str) -> str:
    """Keep only characters the font can draw."""
    text = text.replace("(", "- ").replace(")", "")
    return "".join(c for c in text if c in FONT_CHARS)


def read_track(path: Path) -> dict:
    """One SPC snapshot with its ID666 tags."""
    sys.path.insert(0, str(PLAYER / "tools"))
    from build_rom import supports_control_hooks
    from inspect_spc import parse_spc

    data = path.read_bytes()
    image = parse_spc(data)
    title = clean_text(image.song_title or path.stem)
    # Length is stored in seconds; the timer and the 99:59 display limit cap it.
    length = min(image.length_seconds or 0, MAX_LENGTH_SECONDS)
    fields = (
        title,
        clean_text(image.game_title or ""),
        clean_text(image.artist or ""),
        clean_text(image.dumper or ""),
        clean_text(image.comment or ""),
        clean_text(image.date or ""),
        f"{length // 60:02d}:{length % 60:02d}" if length else "",
    )
    return {
        "data": data,
        "title": title,
        "game": fields[1],
        "info": " - ".join(field for field in fields if field),
        "length": length,
        "hooks": supports_control_hooks(data) and supports_voice_mute(image),
    }


def load_tracks() -> list[dict]:
    """SPC files in the same order the player ROM uses, with their ID666 tags."""
    paths = sorted(PLAYER_ASSETS.glob("*.spc")) + sorted((PLAYER_ASSETS / "tracks").glob("*.spc"))
    return [read_track(path) for path in paths]


def supports_voice_mute(image) -> bool:
    """The voice-mute patch needs the driver's shadow-register flush loop and free RAM at $FB00."""
    ram = image.ram
    echo_end = (image.dsp[0x6D] << 8) + (image.dsp[0x7D] & 0x0F) * 0x800
    return (
        ram[0x028A:0x0290] == bytes.fromhex("5de6c4f3fef2")
        and ram[0x158C] == 0x4C
        and ram[0x158D] == 0x5C
        and all(value in (0x00, 0xFF) for value in ram[0xFB00:0xFB20])
        and echo_end <= 0xFB00
    )


MAX_BANK_TRACKS = 19  # the story box shows 14 at a time and scrolls through the rest
MAX_LENGTH_SECONDS = 99 * 60 + 59  # the timer displays MM:SS


def tag_lines(tracks: list[dict], capacity: int = (TEXT_RIGHT - TEXT_LEFT + 1) * 2, truncate: bool = False) -> list[str]:
    """Rows for the scrolling story box: a fixed heading, then one numbered row per track.

    Low-res rows are shorter, so long titles are cut to fit instead of raising an error.
    """
    width = max((len(f"{i + 1:02d}  {t['title']}") for i, t in enumerate(tracks)), default=0)
    lines = ["TRACK LISTING"]
    lines += [f"{i + 1:02d}  {t['title']}".ljust(width) for i, t in enumerate(tracks)]
    if truncate:
        lines = [line[:capacity] for line in lines]
    if len(lines) > MAX_BANK_TRACKS + 1 or any(len(line) > capacity for line in lines):
        raise ValueError(f"tags need {len(lines)} lines but only {MAX_BANK_TRACKS + 1} fit")
    return lines


TREE_NAME_BYTES = 28
TREE_ENTRY_BYTES = 2 + TREE_NAME_BYTES
UNTAGGED_GAME = "UNTAGGED"


def make_tree_blob(tracks: list[dict]) -> bytes:
    """Game groups for the Mode 7 tree, in play order.

    Layout: one byte with the group count, then per group one byte for the first
    track (0-based play index), one byte for the track count, and 28 bytes of
    space-padded name. Only neighbouring tracks join a group, so play order never changes.
    """
    groups: list[list] = []
    for index, track in enumerate(tracks):
        game = " ".join(track["game"].split()) or UNTAGGED_GAME
        if groups and groups[-1][0].lower() == game.lower():
            groups[-1][2] += 1
        else:
            groups.append([game, index, 1])
    if len(groups) > 255:
        raise ValueError(f"tree needs {len(groups)} groups; the format holds 255")
    blob = bytearray([len(groups)])
    for game, first, count in groups:
        name = game[:TREE_NAME_BYTES].ljust(TREE_NAME_BYTES)
        blob += bytes([first, count]) + name.encode("ascii")
    return bytes(blob)


def scroll_text(number: int, track: dict, window: int = WINDOW_CHARS) -> str:
    """The text one track scrolls: its number and every ID666 field.

    Short text is centered in the window. Longer text is followed by a gap before it
    repeats, so the scroll wraps without a seam.
    """
    text = f"{number:02d}  {track['info']}"
    if len(text) <= window:
        return text.center(window)
    return text + "   "


def ribbon_stride(banks: list[list[dict]], window: int = WINDOW_CHARS) -> int:
    """Characters per track ribbon, shared by every track so the ROM uses one stride."""
    widths = [len(scroll_text(i + 1, track, window)) for tracks in banks for i, track in enumerate(tracks)]
    return max([window] + widths) + RIBBON_MARGIN


def make_window_table() -> bytes:
    """HDMA table for WH0-WH3: window 1 is the story box then the left stat box,
    window 2 the right stat box. Each entry is count, WH0, WH1, WH2, WH3."""
    off = (255, 0)
    bands = [
        (PANEL_TOP * 4, off + off),
        ((PANEL_BOTTOM - PANEL_TOP + 1) * 4, (PANEL_LEFT * 8, (PANEL_RIGHT + 1) * 8 - 1) + off),
        ((STAT_TOP - PANEL_BOTTOM - 1) * 4, off + off),
        ((STAT_BOTTOM - STAT_TOP + 1) * 4,
         (STAT_BOXES[0][0] * 8, (STAT_BOXES[0][1] + 1) * 8 - 1, STAT_BOXES[1][0] * 8, (STAT_BOXES[1][1] + 1) * 8 - 1)),
        (224 - (STAT_BOTTOM + 1) * 4, off + off),
    ]
    out = bytearray()
    for count, regs in bands:
        while count:
            step = min(count, 127)
            out.extend((step, *regs))
            count -= step
    out.append(0)
    return bytes(out)


BLEND_SEE_THROUGH_LINES = (0, 2)  # of every 5 scanlines
BLEND_LINES = 224  # visible scanlines covered by the panel HDMA, same span as the window table


def make_panel_tables() -> tuple[bytes, bytes]:
    """HDMA tables for the panel window, one entry per scanline (count 1, value).

    Returns (table for $2130, table for $2131). On see-through lines colour math blends the
    SPC pattern 50/50 with the fixed colour. On the other lines the main screen is forced black
    inside the window and the fixed colour is added, so the panel shows the fixed colour alone.
    Two of every five lines are see-through, which gives about 20% see-through overall.
    """
    clip = bytearray()
    blend = bytearray()
    for line in range(BLEND_LINES):
        if line % 5 in BLEND_SEE_THROUGH_LINES:
            clip.extend((1, 0x10))
            blend.extend((1, 0x61))
        else:
            clip.extend((1, 0x90))
            blend.extend((1, 0x21))
    clip.append(0)
    blend.append(0)
    return bytes(clip), bytes(blend)


def make_window_table_lores() -> bytes:
    """HDMA table for WH0-WH3 at 256x224: window 1 frames the track list and the lower box.

    Each map row is 8 lines, so every band is a multiple of 8 lines. Window 2 is unused.
    """
    off = (255, 0)
    box = (LORES_STORY[0] * 8, (LORES_STORY[1] + 1) * 8 - 1) + off
    lower = (LORES_LOWER[0] * 8, (LORES_LOWER[1] + 1) * 8 - 1) + off
    bands = [
        (LORES_STORY[2] * 8, off + off),
        ((LORES_STORY[3] - LORES_STORY[2] + 1) * 8, box),
        ((LORES_LOWER[2] - LORES_STORY[3] - 1) * 8, off + off),
        ((LORES_LOWER[3] - LORES_LOWER[2] + 1) * 8, lower),
        (224 - (LORES_LOWER[3] + 1) * 8, off + off),
    ]
    out = bytearray()
    for count, regs in bands:
        while count:
            step = min(count, 127)
            out.extend((step, *regs))
            count -= step
    out.append(0)
    return bytes(out)


def encode_2bpp(rows: list[list[int]]) -> bytes:
    data = bytearray()
    for row in rows:
        for plane in (0, 1):
            value = 0
            for column, color in enumerate(row):
                value |= ((color >> plane) & 1) << (7 - column)
            data.append(value)
    return bytes(data)


def make_bg2(tracks: list[dict], stride: int, names: list[str]) -> tuple[bytes, bytes, dict]:
    """Return BG2 2bpp characters and map: outlines, dithered shadows and text.

    Color 1 is the text, color 3 the outline and shadow. The overlay is drawn
    as one 512x448 bitmap and cut into 16x8 cells so edges land on exact pixels.
    Cells for the runtime-updated stat text (track list, state) are added to
    the same character set.
    """
    font = load_font()
    width, height = SCREEN_WIDTH, SCREEN_HEIGHT
    bitmap = [bytearray(width) for _ in range(height)]
    boxes = [(PANEL_LEFT, PANEL_RIGHT, PANEL_TOP, PANEL_BOTTOM)]
    boxes += [(l, r, STAT_TOP, STAT_BOTTOM) for l, r in STAT_BOXES]
    boxes = [(l * 16, (r + 1) * 16, t * 8, (b + 1) * 8) for l, r, t, b in boxes]

    for left, right, top, bottom in boxes:
        for y in range(top + SHADOW_Y, bottom + SHADOW_Y):
            for x in range(left + SHADOW_X, right + SHADOW_X):
                # The pattern follows the field line (y // 2), so both fields draw
                # the same dots and the shadow does not flicker.
                if (x + y // 2) % 2 == 0:
                    bitmap[y][x] = 3
    for left, right, top, bottom in boxes:
        for y in range(top, bottom):
            for x in range(left, right):
                bitmap[y][x] = 3 if (
                    x < left + OUTLINE or x >= right - OUTLINE
                    or y < top + OUTLINE or y >= bottom - OUTLINE
                ) else 0

    def draw_text(row: int, first_cell: int, text: str) -> None:
        for position, character in enumerate(text):
            offset = (ord(character) - 0x20) * 16
            for glyph_row in range(8):
                bits = font[offset + glyph_row * 2]
                for bit in range(8):
                    if bits >> (7 - bit) & 1:
                        bitmap[row * 8 + glyph_row][(first_cell * 2 + position) * 8 + bit] = 1

    lines = tag_lines(tracks)
    text_width = (TEXT_RIGHT - TEXT_LEFT + 1) * 2
    # Only the heading is baked in. Track rows are written by the ROM as the window scrolls.
    draw_text(TEXT_FIRST_ROW, TEXT_LEFT, lines[0].center(text_width))

    # Controls, fixed text in the right stat box (the state line above them is dynamic).
    stat_text_width = (STAT_TEXT_RIGHT - STAT_TEXT_LEFT + 1) * 2
    for index, text in enumerate(CONTROL_LINES):
        draw_text(STAT_ROWS[index + 1], STAT_RIGHT_FIRST, text.ljust(stat_text_width))

    # Banner: "SPC Player" in big blocky letters (each font pixel becomes a
    # BANNER_SX x BANNER_SY block, thickened by one pixel), with a black outline.
    title = "SPC Player"
    banner_width = len(title) * 8 * BANNER_SX
    banner_left = (SCREEN_WIDTH - banner_width) // 2
    ink: set[tuple[int, int]] = set()
    for position, character in enumerate(title):
        offset = (ord(character) - 0x20) * 16
        for glyph_row in range(8):
            bits = font[offset + glyph_row * 2]
            for bit in range(8):
                if bits >> (7 - bit) & 1:
                    for dy in range(BANNER_SY):
                        for dx in range(BANNER_SX + 1):
                            ink.add((
                                BANNER_TOP + glyph_row * BANNER_SY + dy,
                                banner_left + (position * 8 + bit) * BANNER_SX + dx,
                            ))
    for y, x in ink:
        for oy in range(-BANNER_OUTLINE, BANNER_OUTLINE + 1):
            for ox in range(-BANNER_OUTLINE, BANNER_OUTLINE + 1):
                if (y + oy, x + ox) not in ink:
                    bitmap[y + oy][x + ox] = 3
    for y, x in ink:
        bitmap[y][x] = 2

    cells: dict[bytes, int] = {}
    tiles = bytearray(32)
    cells[bytes(32)] = 0
    entries = [0] * (MAP_COLUMNS * MAP_ROWS)

    def intern(block: list[list[int]]) -> int:
        data = encode_2bpp([r[:8] for r in block]) + encode_2bpp([r[8:] for r in block])
        if data not in cells:
            cells[data] = len(cells)
            tiles.extend(data)
        return cells[data]

    for cell_y in range(height // 8):
        for cell_x in range(width // 16):
            block = [list(bitmap[cell_y * 8 + y][cell_x * 16 : cell_x * 16 + 16]) for y in range(8)]
            entries[cell_y * MAP_COLUMNS + cell_x] = 2 * intern(block) | 1 << 13

    def text_entries(text: str) -> bytes:
        """Map entries for text laid out in 2-character cells."""
        if len(text) % 2:
            text += " "
        out = bytearray()
        for i in range(0, len(text), 2):
            block = [[0] * 16 for _ in range(8)]
            for k, character in enumerate(text[i : i + 2]):
                offset = (ord(character) - 0x20) * 16
                for glyph_row in range(8):
                    bits = font[offset + glyph_row * 2]
                    for bit in range(8):
                        block[glyph_row][k * 8 + bit] = bits >> (7 - bit) & 1
            out.extend((2 * intern(block) | 1 << 13).to_bytes(2, "little"))
        return bytes(out)

    list_cells = STAT_TEXT_RIGHT - STAT_TEXT_LEFT + 1
    list_width = list_cells * 2
    # Status table: slot = state * STATUS_SLOTS + track, each entry padded to STATUS_STRIDE
    # bytes so the ROM can index it with shifts. NOT PLAYING is state 4, slot 0.
    # Every slot has text, so a track that plays from another bank still shows its number.
    if len(tracks) > MAX_BANK_TRACKS:
        raise ValueError(f"at most {MAX_BANK_TRACKS} tracks per bank are supported")
    status_slots = [[""] * STATUS_SLOTS for _ in range(5)]
    for index in range(STATUS_SLOTS):
        for state_index in range(4):
            if state_index == 1:
                # The last five characters are the running time, patched in by the ROM.
                text = f"PLAYING T{index + 1:02d} 00:00"
            elif state_index == 2:
                text = f"STATUS: PAUSED T{index + 1:02d}"
            elif state_index == 3:
                text = "STATUS: ERROR"
            else:
                text = "STATUS: LOADING"
            status_slots[state_index][index] = text
    status_slots[4][0] = "STATUS: NOT PLAYING"
    state_words = bytearray()
    for slots in status_slots:
        for text in slots:
            entry = text_entries(text.ljust(list_width)) if text else b""
            state_words.extend(entry.ljust(STATUS_STRIDE, b"\0"))
    state_words = bytes(state_words)
    bank_screens = b"".join(
        b"".join(
            text_entries(text)
            for text in (
                "BANK SWITCHING".center(list_width),
                *(("  > " if row == cursor else "    ") + names[row].ljust(list_width - 4) for row in range(3)),
            )
        ).ljust(BANK_STRIDE, b"\0")
        for cursor in range(3)
    )
    # Voice box cells: index = voice * 2 + side (character in the left or right half of the
    # cell), and state * 2 + side for the O / X marks.
    voice_digits = b"".join(text_entries(f"{v + 1} " if side == 0 else f" {v + 1}") for v in range(8) for side in (0, 1))
    voice_marks = b"".join(text_entries(f"{m} " if side == 0 else f" {m}") for m in "OX" for side in (0, 1))

    # Running time, one 2-character cell per entry: minutes, ":" + tens, ones + space.
    timer_min = b"".join(text_entries(f"{m:02d}") for m in range(100))
    timer_tens = b"".join(text_entries(f":{t}") for t in range(6))
    timer_ones = b"".join(text_entries(f"{o} ") for o in range(10))

    # Marquee data: per line, the static map row to restore and a 105-character
    # ribbon (the centered line twice) of plane-0 glyph rows.
    static_rows = bytearray()
    ribbons = bytearray()
    scroll_bytes = []
    for index, text in enumerate(lines[1:]):
        static_rows.extend(text_entries(text.center(text_width)))
        loop = scroll_text(index + 1, tracks[index])
        scroll_bytes.append(len(loop) * 8)
        ribbon = (loop * (stride // len(loop) + 1))[:stride]
        for character in ribbon:
            offset = (ord(character) - 0x20) * 16
            ribbons.extend(font[offset + glyph_row * 2] for glyph_row in range(8))
    print(f"BG2: {len(cells)} unique cells")
    if len(cells) > DEDICATED_PAIR:
        raise ValueError("BG2 static characters collide with the scrolling line region")

    # Cell j of the scrolling line uses characters 2 * DEDICATED_PAIR + 2j and the next one.
    dedicated = b"".join(
        (2 * (DEDICATED_PAIR + cell) | 1 << 13).to_bytes(2, "little")
        for cell in range(TEXT_RIGHT - TEXT_LEFT + 1)
    )
    marquee = {
        "static_rows": bytes(static_rows),
        "blank_row": bytes(52),
        "ribbons": bytes(ribbons),
        "dedicated_row": dedicated,
        "state_words": state_words,
        "bank_screens": bank_screens,
        "voice_digits": voice_digits,
        "voice_marks": voice_marks,
        "timer_min": timer_min,
        "timer_tens": timer_tens,
        "timer_ones": timer_ones,
        "scroll_bytes": scroll_bytes,
    }
    return (
        bytes(tiles),
        b"".join(entry.to_bytes(2, "little") for entry in entries),
        marquee,
    )


# Low-res (256x224) overlay: one 8x8 character per cell, so the map is 32 columns wide.
# Boxes are (left, right, top, bottom) in cells, inclusive.
LORES_STORY = (2, 29, 3, 20)  # track list: heading row, then track rows
LORES_LOWER = (2, 29, 22, 27)  # state line and bank rows (or voice rows)
LORES_HEADING_ROW = 4
LORES_STATE_ROW = 23
LORES_BANK_ROWS = (24, 25, 26)
LORES_VOICE_FIRST_ROW = 4  # voice page: 8 voice rows at the top of the box
LORES_VOICE_BACK_ROW = 26  # bottom-left hint on the voice page
LORES_TITLE_ROW = 24  # voice page: the playing track's scrolling line, in the empty row under the status row
LORES_TRACK_FIRST_ROW = 5  # first map row of the scrolling track list (heading is row 4)
LORES_TEXT_LEFT = 3
LORES_TEXT_CHARS = 26
LORES_SHADOW = 6  # half of the 512-line shadow offset
LORES_OUTLINE = 2
LORES_BANNER_SCALE = 2
LORES_BANNER_TOP = 3
# Characters 998..1023 are blank in the overlay. The scrolling line uses them at runtime.
LORES_STATIC_CHARS = 998
LORES_DEDICATED_FIRST = LORES_STATIC_CHARS
LORES_TIMER_COL = 19  # "MM:SS" starts here in the state line, so the ROM patches fixed cells
LORES_BANK_STRIDE = 256  # bytes per bank cursor variant (3 rows of 52 used)
LORES_STATUS_STRIDE = 64  # bytes per status entry (26 map words used)
LORES_MAP_ROWS = 32


def make_bg2_lores(tracks: list[dict], stride: int, names: list[str]) -> tuple[bytes, bytes, dict]:
    """Return BG2 2bpp characters and a 32x32 map for the 256x224 screen.

    The same look as make_bg2 at half the size: a banner, two boxes with dithered
    shadows, and text in one character per cell. Track rows and the scrolling line are
    filled in by the ROM, as in the hi-res build.
    """
    font = load_font()
    width, height = LORES.width, LORES.height
    bitmap = [bytearray(width) for _ in range(height)]

    def boxes_px() -> list[tuple[int, int, int, int]]:
        out = []
        for left, right, top, bottom in (LORES_STORY, LORES_LOWER):
            out.append((left * 8, (right + 1) * 8, top * 8, (bottom + 1) * 8))
        return out

    boxes = boxes_px()
    for left, right, top, bottom in boxes:
        for y in range(top + LORES_SHADOW, min(bottom + LORES_SHADOW, height)):
            for x in range(left + LORES_SHADOW, min(right + LORES_SHADOW, width)):
                if (x + y // 2) % 2 == 0:
                    bitmap[y][x] = 3
    for left, right, top, bottom in boxes:
        for y in range(top, bottom):
            for x in range(left, right):
                bitmap[y][x] = 3 if (
                    x < left + LORES_OUTLINE or x >= right - LORES_OUTLINE
                    or y < top + LORES_OUTLINE or y >= bottom - LORES_OUTLINE
                ) else 0

    # Banner: "SPC Player" scaled by LORES_BANNER_SCALE with a black outline, as in make_bg2.
    title = "SPC Player"
    banner_width = len(title) * 8 * LORES_BANNER_SCALE
    banner_left = (width - banner_width) // 2
    ink: set[tuple[int, int]] = set()
    for position, character in enumerate(title):
        offset = (ord(character) - 0x20) * 16
        for glyph_row in range(8):
            bits = font[offset + glyph_row * 2]
            for bit in range(8):
                if bits >> (7 - bit) & 1:
                    for dy in range(LORES_BANNER_SCALE):
                        for dx in range(LORES_BANNER_SCALE + 1):
                            ink.add((
                                LORES_BANNER_TOP + glyph_row * LORES_BANNER_SCALE + dy,
                                banner_left + (position * 8 + bit) * LORES_BANNER_SCALE + dx,
                            ))
    for y, x in ink:
        for oy in range(-LORES_OUTLINE, LORES_OUTLINE + 1):
            for ox in range(-LORES_OUTLINE, LORES_OUTLINE + 1):
                if (y + oy, x + ox) not in ink:
                    bitmap[y + oy][x + ox] = 3
    for y, x in ink:
        bitmap[y][x] = 2

    cells: dict[bytes, int] = {bytes(16): 0}
    tiles = bytearray(16)

    def intern(block: list[list[int]]) -> int:
        data = encode_2bpp(block)
        if data not in cells:
            cells[data] = len(cells)
            tiles.extend(data)
        return cells[data]

    def glyph(character: str) -> list[list[int]]:
        offset = (ord(character) - 0x20) * 16
        return [[font[offset + row * 2] >> (7 - bit) & 1 for bit in range(8)] for row in range(8)]

    def text_words(text: str) -> list[int]:
        """One map word per character, with the text color on palette 0 at priority 1."""
        return [intern(glyph(c)) | 1 << 13 for c in text]

    def text_entries(text: str) -> bytes:
        return b"".join(word.to_bytes(2, "little") for word in text_words(text))

    # Interned before any other text so the voice-page tiles get the same numbers in every bank.
    voice_words = {c: intern(glyph(c)) | 1 << 13 for c in "ON MUTED>SGF%0123456789"}

    text_width = LORES_TEXT_CHARS
    lines = tag_lines(tracks, capacity=text_width, truncate=True)
    if len(tracks) > MAX_BANK_TRACKS:
        raise ValueError(f"at most {MAX_BANK_TRACKS} tracks per bank are supported")

    # Map words that the bitmap must not overwrite: heading, state line and bank rows.
    overrides: dict[int, int] = {}

    def place(row: int, text: str, into: dict[int, int] = overrides) -> None:
        if len(text) != text_width:
            raise ValueError(f"low-res text row must be {text_width} characters: {text!r}")
        for i, word in enumerate(text_words(text)):
            into[row * MAP_COLUMNS + LORES_TEXT_LEFT + i] = word

    place(LORES_HEADING_ROW, lines[0].center(text_width))

    # Voice page: a second map at VRAM $6C00 with the same frame. The ROM rewrites the voice
    # rows and the ON / MUTED column; columns 23-27 of those rows stay blank here.
    voice_overrides: dict[int, int] = {}
    for voice in range(8):
        place(LORES_VOICE_FIRST_ROW + voice, f"  VOICE {voice + 1}".ljust(text_width), voice_overrides)
    place(LORES_VOICE_BACK_ROW, "<-- X+SEL:BACK".ljust(text_width), voice_overrides)
    # The ROM fills these cells with the playing track's scroll (dedicated characters) or blanks them.
    for cell in range(text_width):
        voice_overrides[LORES_TITLE_ROW * MAP_COLUMNS + LORES_TEXT_LEFT + cell] = (LORES_DEDICATED_FIRST + cell) | 1 << 13

    # Status table: slot = state * STATUS_SLOTS + track, each entry padded to LORES_STATUS_STRIDE.
    # Every slot has text, so a track playing from another bank still shows its number. The
    # running time sits at LORES_TIMER_COL..+4 and is patched by the ROM.
    status_slots = [[""] * STATUS_SLOTS for _ in range(5)]
    for index in range(STATUS_SLOTS):
        status_slots[1][index] = f"PLAYING T{index + 1:02d}".ljust(LORES_TIMER_COL) + "00:00"
        status_slots[2][index] = f"STATUS: PAUSED T{index + 1:02d}"
        status_slots[3][index] = "STATUS: ERROR"
        status_slots[0][index] = "STATUS: LOADING"
    status_slots[4][0] = "STATUS: NOT PLAYING"
    state_words = bytearray()
    for slots in status_slots:
        for text in slots:
            entry = text_entries(text.ljust(text_width)) if text else b""
            state_words.extend(entry.ljust(LORES_STATUS_STRIDE, b"\0"))
    state_words = bytes(state_words)

    bank_screens = bytearray()
    for cursor in range(3):
        block = bytearray()
        for row in range(3):
            prefix = "  > " if row == cursor else "    "
            name = names[row]
            if len(name) > text_width - len(prefix):
                raise ValueError(f"bank name too long for the low-res screen: {name!r}")
            block.extend(text_entries(prefix + name.ljust(text_width - len(prefix))))
        bank_screens.extend(bytes(block).ljust(LORES_BANK_STRIDE, b"\0"))
    bank_screens = bytes(bank_screens)

    # Voice numbers and O / X marks: one character per voice, patched into a fixed column.
    voice_digits = b"".join(text_entries(str(v + 1)) for v in range(8))
    voice_marks = text_entries("O") + text_entries("X")

    # Running time digits: one character each, patched into the state line.
    timer_min_tens = b"".join(text_entries(str(d)) for d in range(10))
    timer_min_ones = b"".join(text_entries(str(d)) for d in range(10))
    timer_sec_tens = b"".join(text_entries(str(d)) for d in range(6))
    timer_sec_ones = b"".join(text_entries(str(d)) for d in range(10))

    # The scroll line: heading text in the static rows, then one ribbon per track.
    static_rows = bytearray()
    ribbons = bytearray()
    scroll_bytes = []
    for index, text in enumerate(lines[1:]):
        static_rows.extend(text_entries(text.center(text_width)))
        loop = scroll_text(index + 1, tracks[index], text_width)
        scroll_bytes.append(len(loop) * 8)
        ribbon = (loop * (stride // len(loop) + 1))[:stride]
        for character in ribbon:
            offset = (ord(character) - 0x20) * 16
            ribbons.extend(font[offset + row * 2] for row in range(8))

    # Dedicated characters for the scrolling line: one character per map cell.
    dedicated = b"".join(
        (LORES_DEDICATED_FIRST + cell | 1 << 13).to_bytes(2, "little") for cell in range(text_width)
    )

    def compose(extra: dict[int, int]) -> list[int]:
        """A 32x32 map: bitmap cells, then the text words in extra on top."""
        entries = [0] * (MAP_COLUMNS * LORES_MAP_ROWS)
        for cell_y in range(height // 8):
            for cell_x in range(width // 8):
                index = cell_y * MAP_COLUMNS + cell_x
                if index in extra:
                    continue
                block = [list(bitmap[cell_y * 8 + y][cell_x * 8 : cell_x * 8 + 8]) for y in range(8)]
                entries[index] = intern(block) | 1 << 13
        for index, word in extra.items():
            entries[index] = word
        return entries

    # Page 1 at VRAM $6800 and page 2 at $6C00: the 4096-byte map DMA fills both.
    map_words = compose(overrides) + compose(voice_overrides)

    print(f"BG2 (256x224): {len(cells)} unique characters")
    if len(cells) > LORES_STATIC_CHARS:
        raise ValueError(
            f"low-res overlay needs {len(cells)} characters, at most {LORES_STATIC_CHARS} fit"
        )

    marquee = {
        "static_rows": bytes(static_rows),
        "blank_row": bytes(text_width * 2),
        "ribbons": bytes(ribbons),
        "dedicated_row": dedicated,
        "state_words": state_words,
        "bank_screens": bank_screens,
        "voice_digits": voice_digits,
        "voice_marks": voice_marks,
        "timer_min_tens": timer_min_tens,
        "timer_min_ones": timer_min_ones,
        "timer_sec_tens": timer_sec_tens,
        "timer_sec_ones": timer_sec_ones,
        "scroll_bytes": scroll_bytes,
        "voice_words": voice_words,
    }
    return (
        bytes(tiles),
        b"".join(entry.to_bytes(2, "little") for entry in map_words),
        marquee,
    )


ENGINE_REGIONS = (
    # (first label, line that ends the region)
    ("ramp_dsp_master_volume:", "upload_portal_map:"),
    ("send_apu_command:", "init_splash_video:"),
    ("copy_selected_track:", '.include "../build/tracks.inc"'),
    ("dispatch_hook_code:", "cursor_mark:"),
)


def make_engine() -> str:
    """The SPC snapshot loader and APU control hooks, taken from the player source."""
    lines = (PLAYER / "asm" / "player.s").read_text().splitlines()

    def index_of(prefix: str, start: int = 0) -> int:
        return next(i for i in range(start, len(lines)) if lines[i].startswith(prefix))

    out = [".as", ".xs"]
    out += lines[index_of("APUIO0 ") : index_of("PORTAL_PATTERN_COUNT")]
    out.append("spc_engine:")
    for first, last in ENGINE_REGIONS:
        start = index_of(first)
        out += [".as", ".xl"] + lines[start : index_of(last, start)]
    return "\n".join(out) + "\n"


# Each bank's data fills one 64 KiB ROM bank. These are CPU offsets inside that bank.
BLOB_CHARS = 0x0000  # BG2 characters, padded to the cells below the scrolling line
BLOB_MAP = 0x4000  # BG2 map, 4096 bytes
BLOB_STATIC = 0x5000  # track rows, one 52-byte row per track (MAX_BANK_TRACKS rows)
BLOB_STATE = 0x5400  # status text, 5 states x STATUS_SLOTS x STATUS_STRIDE bytes
BLOB_SCREEN = 0x6800  # BANK SWITCHING screens, 3 x 128 bytes
BLOB_VDIGITS = 0x6980  # voice numbers, 16 x 2 bytes
BLOB_VMARKS = 0x69A0  # O / X marks, 4 x 2 bytes
BLOB_TIMER_MIN = 0x69B0  # running time minutes, 100 x 2 bytes
BLOB_TIMER_TENS = 0x6A80  # ":" and tens of seconds, 6 x 2 bytes
BLOB_TIMER_ONES = 0x6A90  # ones of seconds, 10 x 2 bytes
BLOB_RIBBON = 0x6AB0  # scrolling ribbons, RIBBON_BYTES per track (set per build)
BLOB_LIMITS = {
    "chars": (BLOB_MAP - BLOB_CHARS, DEDICATED_PAIR * 32),
    "static": (BLOB_STATE - BLOB_STATIC, MAX_BANK_TRACKS * 52),
    "state": (BLOB_SCREEN - BLOB_STATE, 5 * STATUS_SLOTS * STATUS_STRIDE),
    "screen": (BLOB_VDIGITS - BLOB_SCREEN, 3 * BANK_STRIDE),
    "timer_min": (BLOB_TIMER_TENS - BLOB_TIMER_MIN, 100 * 2),
    "timer_tens": (BLOB_TIMER_ONES - BLOB_TIMER_TENS, 6 * 2),
    "timer_ones": (BLOB_RIBBON - BLOB_TIMER_ONES, 10 * 2),
}
BANKS = 3
WALL_MAP_OFFSET = 0x8000  # wallpaper map inside its bank; tiles start at offset 0
WALL_PAL_OFFSET = 0x9000  # palette 2 (16 colors) inside a wallpaper bank
WALL_BACKDROP_OFFSET = 0x9020  # backdrop color word, right after palette 2

HIROM_SIZE = 0x400000
EXHIROM_SIZE = 0x800000
BG1_BANK = 0xC0  # bg1 tiles at offset 0 of this bank; the code shares the bank's upper half
WALL_FIRST_BANK = 0xC1  # picture banks: the SPC Player logo, then the voice-screen picture
WALL_COUNT = 2
BLOB_FIRST_BANK = 0xC3  # one data bank per playable bank
FIRST_SONG_BANK = 0xC6  # songs start after the picture and data banks
WALL_TILE_BYTES = MAX_CHARS * 32  # every character slot, 4bpp at 32 bytes each


MAP_DIR = BUILD / "world"  # written by tools/build_world.py
GRID = 512  # cells per side of the 4096 picture


def map_first_bank(exhirom: bool) -> int:
    """First bank of the map. Songs fill everything below it. In HiROM the map, perspective tables and Mode 7
    bank ($FF) fill the last ten banks, so the map starts at $F6 and the last song pair is $F4-$F5."""
    return 0x75 if exhirom else 0xF6


def song_pair_banks(exhirom: bool) -> list[int]:
    """CPU bank where each song starts. A song spans that bank and the next one, so pairs stay in one half."""
    first_free = map_first_bank(exhirom)
    if exhirom:
        pairs = list(range(FIRST_SONG_BANK, 0xFF, 2))  # $C7..$FD: 28 pairs in the first 4 MiB
        pairs += list(range(0x41, first_free, 2))  # $41..$73: 26 pairs in the second 4 MiB
    else:
        pairs = list(range(FIRST_SONG_BANK, first_free, 2))  # $C6..$F4: 24 pairs
    return pairs


def load_sky(path: Path) -> dict[str, bytes]:
    """The horizon's BG2 picture: the top 64 rows of the 256x80 sky, as unique 4bpp tiles (up to 256).

    Transparent pixels are colour 0, so the backdrop shows through. The picture is exactly as wide as the 256-pixel
    BG2 map, so HOFS wraps it into an endless loop.
    """
    width, height, rows = read_png(path, keep_alpha=True)
    if (width, height) != (SKY_WIDTH, SKY_HEIGHT):
        raise ValueError(f"{path} is {width}x{height}, expected {SKY_WIDTH}x{SKY_HEIGHT}")
    picture = rows[SKY_TOP_ROW : SKY_TOP_ROW + SKY_VISIBLE_ROWS]
    if len(picture) != SKY_VISIBLE_ROWS:
        raise ValueError(f"{path} needs at least {SKY_TOP_ROW + SKY_VISIBLE_ROWS} rows")
    opaque = Counter(color for row in picture for color in row if color is not None)
    colours = [color for color, _ in opaque.most_common()]
    if len(colours) > SKY_COLOURS:
        raise ValueError(f"{path} has {len(colours)} opaque colours, the sky palette allows {SKY_COLOURS}")
    index = {colour: i + 1 for i, colour in enumerate(colours)}
    tile_cols = width // 8
    tile_ids: dict[tuple[tuple[int, ...], ...], int] = {}
    chars = bytearray()
    grid = []
    for tr in range(SKY_VISIBLE_ROWS // 8):
        line = []
        for tc in range(tile_cols):
            block = tuple(
                tuple(index.get(picture[tr * 8 + y][tc * 8 + x], 0) for x in range(8)) for y in range(8)
            )
            if block not in tile_ids:
                tile_ids[block] = len(tile_ids)
                chars += encode_4bpp([list(r) for r in block])
            line.append(tile_ids[block])
        grid.append(line)
    if len(tile_ids) > SKY_MAX_CHARS:
        raise ValueError(f"{path} needs {len(tile_ids)} unique tiles, the sky allows {SKY_MAX_CHARS}")
    chars += bytes(SKY_CHAR_BYTES - len(chars))
    tilemap = bytearray()
    for row in range(SKY_VISIBLE_ROWS // 8):
        for col in range(32):
            tile = grid[row][col]
            # Palette 6 sits in bits 10-12 of the tilemap word, so the high byte is $18 plus the tile's high bit.
            tilemap += bytes((tile & 0xFF, 0x18 | (tile >> 8)))
    palette = bytearray(32)
    for i, colour in enumerate(colours):
        palette[2 * (i + 1) : 2 * (i + 2)] = colour.to_bytes(2, "little")
    return {"chars": bytes(chars), "tilemap": bytes(tilemap), "palette": bytes(palette)}


def _give_sky_colours(palette: bytes, tiles: bytes, sky_palette: bytes) -> tuple[bytes, bytes]:
    """Frees CGRAM 96-111 for the sky. Map pixels that used those colours move to the nearest map colour
    outside them (1-95 or 112-127), then the sky's colours replace the palette entries."""
    sky_end = SKY_FIRST_COLOUR + 16

    def rgb(i: int) -> tuple[int, int, int]:
        value = int.from_bytes(palette[2 * i : 2 * i + 2], "little")
        return value & 31, (value >> 5) & 31, (value >> 10) & 31

    keep = [i for i in range(1, 128) if not SKY_FIRST_COLOUR <= i < sky_end]
    table = list(range(256))
    for i in range(SKY_FIRST_COLOUR, sky_end):
        target = rgb(i)
        table[i] = min(keep, key=lambda k: sum((a - b) ** 2 for a, b in zip(rgb(k), target)))
    merged = bytearray(palette)
    merged[2 * SKY_FIRST_COLOUR : 2 * sky_end] = sky_palette
    return bytes(merged), tiles.translate(bytes(table))


def load_map(sky: dict[str, bytes] | None) -> dict[str, bytes]:
    """Map data from tools/build_world.py, checked against the sizes the SNES side expects."""
    sizes = {
        "palette.bin": 512,
        "tiles.bin": 255 * 64,
        "cells.bin": GRID * GRID,
    }
    data = {}
    for name, size in sizes.items():
        path = MAP_DIR / name
        if not path.exists():
            raise ValueError(f"{path} is missing; run tools/build_world.py on the 4096 picture first")
        data[name] = path.read_bytes()
        if len(data[name]) != size:
            raise ValueError(f"{path} is {len(data[name])} bytes, expected {size}")
    if sky is not None:
        data["palette.bin"], data["tiles.bin"] = _give_sky_colours(data["palette.bin"], data["tiles.bin"], sky["palette"])
    return data


def rle_line(values: bytes) -> bytes:
    """One map line as (count, value) pairs. Runs stop at 255 so a count is never 0."""
    out = bytearray()
    for value, group in groupby(values):
        count = sum(1 for _ in group)
        while count:
            run = min(count, 255)
            out += bytes((run, value))
            count -= run
    return bytes(out)


def pack_map_lines(lines: list[bytes], first_bank: int) -> tuple[list[bytearray], list[int]]:
    """Fill each stream bank in order. A line never straddles a bank. Returns the banks and each line's CPU address."""
    banks: list[bytearray] = []
    addresses: list[int] = []
    for line in lines:
        if len(line) > 0x10000:
            raise ValueError("one encoded map line does not fit in a bank")
        if not banks or len(banks[-1]) + len(line) > 0x10000:
            banks.append(bytearray())
        addresses.append(((first_bank + len(banks) - 1) << 16) | len(banks[-1]))
        banks[-1] += line
    return banks, addresses


def make_map_banks(
    data: dict[str, bytes], first_bank: int, sky: dict[str, bytes] | None
) -> tuple[list[bytes], int, int]:
    """Meta bank (palette, tiles, two line tables), then the RLE stream banks. Returns the banks in order
    and the CPU addresses of the column and row tables."""
    cells = data["cells.bin"]
    lines = [rle_line(cells[col::GRID]) for col in range(GRID)]  # column cx runs down cy
    lines += [rle_line(cells[row * GRID : (row + 1) * GRID]) for row in range(GRID)]  # row cy runs across cx
    streams, addresses = pack_map_lines(lines, first_bank + 1)
    meta = bytearray(0x10000)
    meta[0:512] = data["palette.bin"]
    meta[MAP_TILE_OFFSET : MAP_TILE_OFFSET + len(data["tiles.bin"])] = data["tiles.bin"]
    for index, address in enumerate(addresses):
        table = MAP_META_TABLE_COL if index < GRID else MAP_META_TABLE_ROW
        position = table + 3 * (index % GRID)
        meta[position : position + 3] = address.to_bytes(3, "little")
    if sky is not None:
        meta[SKY_CHAR_OFF : SKY_CHAR_OFF + len(sky["chars"])] = sky["chars"]
        meta[SKY_MAP_OFF : SKY_MAP_OFF + len(sky["tilemap"])] = sky["tilemap"]
    mode = _sky_mode()
    meta[SKY_MODE_OFF : SKY_MODE_OFF + len(mode)] = mode
    banks = [bytes(meta)] + [bytes(stream).ljust(0x10000, b"\0") for stream in streams]
    return banks, (first_bank << 16) | MAP_META_TABLE_COL, (first_bank << 16) | MAP_META_TABLE_ROW


def bank_offset(bank: int) -> int:
    """File offset of a CPU bank. ExHiROM banks $40-$7D are the second 4 MiB."""
    if bank >= 0xC0:
        return (bank - 0xC0) * 0x10000
    if not 0x40 <= bank <= 0x7D:
        raise ValueError(f"bank ${bank:02x} is not used for ROM data")
    return 0x400000 + (bank - 0x40) * 0x10000


def make_wall_bank(tiles: bytes, wall_map: bytes, colors: list[int]) -> bytes:
    """One wallpaper bank: tiles, map, palette 2 and backdrop, at the WALL_* offsets."""
    bank = bytearray(0x10000)
    bank[: len(tiles)] = tiles
    bank[WALL_MAP_OFFSET : WALL_MAP_OFFSET + len(wall_map)] = wall_map
    palette = (colors + [0] * 16)[:16]
    bank[WALL_PAL_OFFSET : WALL_PAL_OFFSET + 32] = b"".join(c.to_bytes(2, "little") for c in palette)
    bank[WALL_BACKDROP_OFFSET : WALL_BACKDROP_OFFSET + 2] = colors[0].to_bytes(2, "little")
    return bytes(bank)


# Mode 7 visualizer data, all in bank $FF (unused by song pairs in either layout).
M7_BANK = 0xFF
MAP_TILE_OFFSET = 0x0200  # map tiles inside the map's first bank, after the 512-byte palette
MAP_META_TABLE_COL = 0x4200  # 512 24-bit addresses of the column streams, 1536 bytes
MAP_META_TABLE_ROW = 0x4800  # 512 24-bit addresses of the row streams, after the column table
M7_PAL = 0x8000  # 256 colours, 512 bytes
M7_CYC = 0x8200  # 14 palette frames of 28 bytes
M7_TA = 0x8400  # HDMA table for M7A
M7_ZERO = 0x8700  # HDMA table of zeros for M7B and M7C
M7_TD = 0x8A00  # HDMA table for M7D
M7_SKY = 0x8D00  # HDMA table for $212C: sky lines are sprites only, floor lines also show BG1
M7_FONT = 0x9000  # 95 sprite glyphs, 4bpp, 32 bytes each
M7_TREE = 0x9C00  # header: game count, song count
M7_TREE_GAMES = 0x9C10  # 16-byte records: name[12], first song record, song count, 2 spare
M7_TREE_SONGS = 0xAD00  # 16-byte records: title[12], global index, playlist bank, local index, game
M7_LINES = 224
M7_HORIZON = 64
# Depth of the first floor line. Nearer values sample farther than the 1024 px VRAM window, so the
# hardware wraps the map and repeats it.
M7_NEAR = 24
M7_HUES = 14
M7_TABLE_BYTES = 3 * M7_LINES + 1
# Perspective banks: 256 headings (one full turn of M7ANG). Each heading has an A table (the cos*lateral
# column) and a D table (cos*forward row), 512 bytes apart. A table is 484 bytes: 64 sky lines held at zero,
# one entry per floor line, then the terminator. Four 64 KB banks hold them: the A tables (headings 0-127,
# then 128-255) and the D tables in the same order.
PERSP_HEADINGS = 256
PERSP_STRIDE = 512
PERSP_BANKS = 4
SKY_COLOURS = 15  # BG2 palette 6 (CGRAM 96-111) minus its transparent colour 0
SKY_FIRST_COLOUR = 96
SKY_PATH = ASSETS / "sky.png"
SKY_WIDTH = 256
SKY_HEIGHT = 80
SKY_TOP_ROW = 0  # the picture's top 64 rows are shown from line 0 down to the horizon at line 64
SKY_VISIBLE_ROWS = 64
# The horizon picture lives in the map's meta bank, after the palette, tiles and line tables (which end at $4E00).
SKY_CHAR_OFF = 0x5000  # up to 256 tiles, 4bpp; in VRAM this fills word $5000-$5FFF, below the OBJ font at $6000
SKY_MAX_CHARS = 256
SKY_CHAR_BYTES = SKY_MAX_CHARS * 32  # 256 tiles of 32 bytes (4bpp)
SKY_MAP_OFF = 0x7000  # BG2 tilemap
SKY_MODE_OFF = 0x7200  # $2105 HDMA table
SKY_MAP_BYTES = 32 * 8 * 2  # 32 columns by 8 rows, two bytes each
# Horizon view only. A nearer first floor line tilts the floor more steeply. A zoom above 1 scales the
# matrix up, so each screen pixel covers more map and more landscape is visible.
PERSP_NEAR = 18
PERSP_ZOOM = 1.25
# Camera-to-horizon distance in map pixels. Forward scale is PERSP_K / (256 * depth) map pixels.
PERSP_VIEW = 256
PERSP_K = 256 * PERSP_NEAR * PERSP_VIEW
M7_SKY_COLOUR = (0.72, 0.84, 0.96)
M7_FONT_BYTES = 95 * 32
M7_CLOUD = 0xF000  # 6 sprite tiles (24x16 cloud), 4bpp, after the font in OBJ VRAM
M7_CLOUD_TILES = 6
M7_CLOUD_BYTES = M7_CLOUD_TILES * 32
M7_NAME_CHARS = 12  # game names
M7_SONG_CHARS = 16  # song titles: the horizon list has room for 16 characters
M7_TREE_TITLES = 0xBD00  # 64-byte scroll entries, one per song record (see _tree_title)
M7_TITLE_BYTES = 64
M7_TITLE_CHARS = 32
M7_TITLE_GAP = 4
M7_GAME_MAX = (M7_TREE_SONGS - M7_TREE_GAMES) // 16
M7_SONG_MAX = (M7_TREE_TITLES - M7_TREE_SONGS) // 16  # song records stop where the title table starts
# Palettes 5 and 6 colour the horizon's song list: navy for songs, crimson for the playing song.
M7_SPRITE_COLOURS = [
    (1.0, 1.0, 1.0),
    (0.45, 1.0, 1.0),
    (1.0, 0.9, 0.25),
    (0.45, 1.0, 0.45),
    (0.93, 0.96, 1.0),
    (0.02, 0.05, 0.22),
    (0.6, 0.0, 0.12),
]


def _rgb15(r: float, g: float, b: float) -> int:
    return round(r * 31) | (round(g * 31) << 5) | (round(b * 31) << 10)


def _m7_chars() -> bytearray:
    """256 characters of 8x8 texels forming a seamless 128x128 water texture, colours 1-14."""
    chars = bytearray(256 * 64)
    for char in range(256):
        tx, ty = char % 16, char // 16
        for row in range(8):
            for col in range(8):
                u = tx * 8 + col
                v = ty * 8 + row
                wave = (
                    math.sin(2 * math.pi * (3 * u + 2 * v) / 128)
                    + math.sin(2 * math.pi * (5 * v - 2 * u) / 128 + 1.3)
                    + 0.5 * math.sin(2 * math.pi * (7 * u - v) / 128 + 2.1)
                )
                level = (wave / 2.5 + 1) / 2
                chars[char * 64 + row * 8 + col] = 1 + min(M7_HUES - 1, int(level * M7_HUES))
    return chars


def _m7_map() -> bytearray:
    """128x128 tile map repeating the 16x16-character texture every 16 tiles."""
    tiles = bytearray(128 * 128)
    for my in range(128):
        for mx in range(128):
            tiles[my * 128 + mx] = (my % 16) * 16 + (mx % 16)
    return tiles


def _m7_hdma(words: list[int]) -> bytes:
    """Mode 2 HDMA table: one line per entry (count 1, two data bytes), then the terminator."""
    out = bytearray()
    for word in words:
        out.append(0x01)
        out += (word & 0xFFFF).to_bytes(2, "little")
    out.append(0x00)
    return bytes(out)


def _m7_sky() -> bytes:
    """Mode 0 HDMA table for $212C: sky lines use BG2 (the sky picture) and sprites, floor lines add BG1.
    Non-repeat entries (count, value) hold each value for count lines."""
    sky_lines = M7_HORIZON
    floor_lines = M7_LINES - sky_lines
    out = bytearray()
    out += bytes([sky_lines, 0x12])
    while floor_lines > 0:
        count = min(127, floor_lines)
        out += bytes([count, 0x11])
        floor_lines -= count
    out.append(0x00)
    return bytes(out)


def _sky_mode() -> bytes:
    """Mode table for $2105 (channel 7): the sky lines run Mode 1 so BG2 shows, the floor lines run Mode 7."""
    out = bytearray([M7_HORIZON, 0x01])
    floor_lines = M7_LINES - M7_HORIZON
    while floor_lines > 0:
        count = min(127, floor_lines)
        out += bytes([count, 0x07])
        floor_lines -= count
    out.append(0x00)
    return bytes(out)


def _persp_table(values: list[float]) -> bytes:
    """Mode 2 HDMA table for one matrix register: 64 sky lines held at zero, then one entry per floor line."""
    out = bytearray([0x40, 0x00, 0x00])
    for value in values:
        out.append(0x01)
        out += (round(value) & 0xFFFF).to_bytes(2, "little")
    out.append(0x00)
    return bytes(out)


def make_persp_bank() -> bytes:
    """A and D tables for every heading h (a full turn is PERSP_HEADINGS steps). The matrix for a heading is
    A = cos*a, B = sin*d, C = -sin*a, D = cos*d, so C = A[h + 64] and B = D[h - 64] (a quarter turn is 64 steps).
    Table h sits at (h >> 7) * 64 KB + (h & 127) * PERSP_STRIDE within its A or D half."""
    bank = bytearray(PERSP_BANKS * 0x10000)
    depth = [(y - M7_HORIZON) + PERSP_NEAR for y in range(M7_HORIZON, M7_LINES)]
    lateral = [PERSP_ZOOM * 16384 / t for t in depth]
    forward = [-PERSP_ZOOM * PERSP_K / (t * t) for t in depth]
    d_half = 2 * 0x10000
    for h in range(PERSP_HEADINGS):
        c = math.cos(2 * math.pi * h / PERSP_HEADINGS)
        ta = _persp_table([c * a for a in lateral])
        td = _persp_table([c * d for d in forward])
        a_off = (h >> 7) * 0x10000 + (h & 127) * PERSP_STRIDE
        d_off = d_half + a_off
        bank[a_off : a_off + len(ta)] = ta
        bank[d_off : d_off + len(td)] = td
    return bytes(bank)


def _tile_code(ch: str) -> int:
    """Sprite tile number: ASCII minus $20; space and unknown characters are blank."""
    code = ord(ch)
    return code - 0x20 if 0x20 <= code <= 0x7E else 0


def _tree_name(text: str) -> bytes:
    tiles = bytearray(M7_NAME_CHARS)
    for i, ch in enumerate(text.upper()[:M7_NAME_CHARS]):
        tiles[i] = _tile_code(ch)
    return bytes(tiles)


def _tree_title(text: str) -> bytes:
    """Scroll entry for a song title: byte p holds loop[p mod L], for p in 0..62, and byte 63 holds L.
    The 16-character window starts at any offset 0..L-1 and reads at most byte 62. The first 16 bytes
    always hold the title's start, so songs read their name from here. Titles that fit the window get
    L = 0, so they never scroll."""
    entry = bytearray(M7_TITLE_BYTES)
    codes = bytes(_tile_code(ch) for ch in text.upper()[:M7_TITLE_CHARS])
    if len(codes) <= M7_SONG_CHARS:
        entry[: len(codes)] = codes
        return bytes(entry)
    loop = codes + bytes(M7_TITLE_GAP)
    for p in range(M7_TITLE_BYTES - 1):
        entry[p] = loop[p % len(loop)]
    entry[M7_TITLE_BYTES - 1] = len(loop)
    return bytes(entry)


def make_m7_font(font: bytes) -> bytes:
    """Sprite glyphs (4bpp): the 2bpp glyph in planes 0-1, planes 2-3 blank."""
    out = bytearray()
    for code in range(0x20, 0x7F):
        out += glyph_tile(font, chr(code)) + bytes(16)
    return bytes(out)


def make_m7_cloud() -> bytes:
    """Six 4bpp sprite tiles (3 across, 2 down) drawing one fluffy cloud in palette colour 1."""
    ellipses = [(8.5, 10.5, 5.5), (15.5, 7.5, 6.5), (19.5, 11.0, 4.5)]
    mask = [[any((x + 0.5 - cx) ** 2 + (y + 0.5 - cy) ** 2 <= r * r for cx, cy, r in ellipses)
              or (3 <= x <= 21 and 10 <= y <= 13)
              for x in range(24)] for y in range(16)]
    out = bytearray()
    for tile_row in range(2):
        for tile_col in range(3):
            for y in range(8):
                row = mask[tile_row * 8 + y][tile_col * 8 : tile_col * 8 + 8]
                plane0 = sum(1 << (7 - x) for x, on in enumerate(row) if on)
                out += bytes([plane0, 0])
            out += bytes(16)
    return bytes(out)


def make_m7_tree(
    slots: list[dict], bank_tracks: list[list[dict]], bank_base: list[int]
) -> tuple[bytes, bytes, bytes, int, int]:
    """Game and song records, grouped by game in first-appearance order. Titles follow the song records."""
    groups: dict[str, list[int]] = {}
    for index, track in enumerate(slots):
        groups.setdefault(track["game"].strip() or "UNKNOWN GAME", []).append(index)
    if len(groups) > M7_GAME_MAX or len(groups) > 255:
        raise ValueError(f"the game tree holds at most {min(M7_GAME_MAX, 255)} games ({len(groups)} given)")
    if len(slots) > M7_SONG_MAX or len(slots) > 255:
        raise ValueError(f"the game tree holds at most {min(M7_SONG_MAX, 255)} songs ({len(slots)} given)")
    playable = [k for k, tracks in enumerate(bank_tracks) if tracks]
    games_out = bytearray()
    songs_out = bytearray()
    titles_out = bytearray()
    first = 0
    for gi, (name, members) in enumerate(groups.items()):
        games_out += _tree_name(name) + bytes([first, len(members), 0, 0])
        for index in members:
            bank = max(k for k in playable if bank_base[k] <= index)
            title = slots[index]["title"]
            songs_out += _tree_name(title) + bytes([index, bank, index - bank_base[bank], gi])
            titles_out += _tree_title(title)
        first += len(members)
    return bytes(games_out), bytes(songs_out), bytes(titles_out), len(groups), len(slots)


def make_m7_bank(
    slots: list[dict], bank_tracks: list[list[dict]], bank_base: list[int], font: bytes
) -> bytes:
    """Mode 7 bank: VRAM image, palettes, colour cycle, perspective and sky tables, sprite font, tree."""
    bank = bytearray(0x10000)
    tiles = _m7_map()
    chars = _m7_chars()
    vram = bytearray(0x8000)
    for n in range(16384):
        vram[2 * n] = tiles[n]
        vram[2 * n + 1] = chars[n]
    bank[0 : len(vram)] = vram

    water = [
        _rgb15(0.05 + 0.1 * t, 0.2 + 0.6 * t, 0.45 + 0.5 * t)
        for t in ((i) / (M7_HUES - 1) for i in range(M7_HUES))
    ]
    palette = bytearray(512)
    palette[0:2] = _rgb15(*M7_SKY_COLOUR).to_bytes(2, "little")
    for i, colour in enumerate(water):
        palette[2 * (i + 1) : 2 * (i + 2)] = colour.to_bytes(2, "little")
    for p, colour in enumerate(M7_SPRITE_COLOURS):
        index = 128 + 16 * p + 1
        palette[2 * index : 2 * index + 2] = _rgb15(*colour).to_bytes(2, "little")
    bank[M7_PAL : M7_PAL + len(palette)] = palette

    cycle = bytearray()
    for frame in range(M7_HUES):
        for i in range(M7_HUES):
            cycle += water[(i + frame) % M7_HUES].to_bytes(2, "little")
    bank[M7_CYC : M7_CYC + len(cycle)] = cycle

    a_words = []
    d_words = []
    for y in range(M7_LINES):
        if y < M7_HORIZON:
            a_words.append(0)
            d_words.append(0)
            continue
        depth = (y - M7_HORIZON) + M7_NEAR
        a_words.append(min(round(16384 / depth), 0x7FFF))
        d_words.append(min(round(4096000 / (depth * (y + 200))), 0x7FFF))
    zero = _m7_hdma([0] * M7_LINES)
    sky = _m7_sky()
    for start, data in (
        (M7_TA, _m7_hdma(a_words)),
        (M7_ZERO, zero),
        (M7_TD, _m7_hdma(d_words)),
        (M7_SKY, sky),
        (M7_FONT, make_m7_font(font)),
        (M7_CLOUD, make_m7_cloud()),
    ):
        bank[start : start + len(data)] = data

    games, songs, titles, game_count, song_count = make_m7_tree(slots, bank_tracks, bank_base)
    bank[M7_TREE] = game_count
    bank[M7_TREE + 1] = song_count
    bank[M7_TREE_GAMES : M7_TREE_GAMES + len(games)] = games
    bank[M7_TREE_SONGS : M7_TREE_SONGS + len(songs)] = songs
    bank[M7_TREE_TITLES : M7_TREE_TITLES + len(titles)] = titles
    return bytes(bank)


def _word_table(label: str, values: list[int]) -> list[str]:
    lines = [f"{label}:"]
    for i in range(0, len(values), 16):
        chunk = ", ".join(f"${v & 0xFFFF:04x}" for v in values[i : i + 16])
        lines.append(f"    .word {chunk}")
    return lines


def make_map_inc(map_banks: list[int], col_table: int, row_table: int, persp_bank: int) -> str:
    """Bank numbers and offsets of the Mode 7 map data, as the SNES code addresses them."""
    return "\n".join(
        [
            f"MAP_META_BANK = ${map_banks[0]:02x}",
            "MAP_PAL = $0000",
            f"MAP_TILE_OFF = ${MAP_TILE_OFFSET:04x}",
            f"MAP_TILE_BYTES = {255 * 64}",
            f"MAP_COL_TBL = ${col_table:06x}",
            f"MAP_ROW_TBL = ${row_table:06x}",
            f"PERSP_BANK = ${persp_bank:02x}",
            f"PERSP_TD_BANK = ${persp_bank + 2:02x}",
            f"SKY_BANK = ${map_banks[0]:02x}",
            f"SKY_CHAR_OFF = ${SKY_CHAR_OFF:04x}",
            f"SKY_CHAR_BYTES = {SKY_CHAR_BYTES}",
            f"SKY_MAP_BYTES = {SKY_MAP_BYTES}",
            f"SKY_MAP_OFF = ${SKY_MAP_OFF:04x}",
            f"SKY_MODE_OFF = ${SKY_MODE_OFF:04x}",
            "",
        ]
    )


def make_m7_inc() -> str:
    return "\n".join(
        [
            f"M7_BANK = ${M7_BANK:02x}",
            f"M7_PAL = ${M7_PAL:04x}",
            f"M7_CYC = ${M7_CYC:04x}",
            f"M7_CYC_END = ${M7_CYC + 28 * M7_HUES:04x}",
            f"M7_TA = ${M7_TA:04x}",
            f"M7_ZERO = ${M7_ZERO:04x}",
            f"M7_TD = ${M7_TD:04x}",
            f"M7_SKY = ${M7_SKY:04x}",
            f"M7_FONT = ${M7_FONT:04x}",
            f"M7_FONT_BYTES = {M7_FONT_BYTES}",
            f"M7_CLOUD = ${M7_CLOUD:04x}",
            f"M7_CLOUD_BYTES = {M7_CLOUD_BYTES}",
            f"M7_TREE = ${M7_TREE:04x}",
            f"M7_TREE_GAMES = ${M7_TREE_GAMES:04x}",
            f"M7_TREE_SONGS = ${M7_TREE_SONGS:04x}",
            f"M7_NAME_CHARS = {M7_NAME_CHARS}",
            f"M7_SONG_CHARS = {M7_SONG_CHARS}",
            f"M7_TREE_TITLES = ${M7_TREE_TITLES:04x}",
            f"M7_TITLE_BYTES = {M7_TITLE_BYTES}",
            f"M7_TABLE_BYTES = {M7_TABLE_BYTES}",
            "",
        ]
    )


def make_m7_tables_inc() -> str:
    sway = [round(16 * math.sin(2 * math.pi * i / 256)) & 0x3FF for i in range(256)]
    sine = [round(128 * math.sin(2 * math.pi * i / 256)) for i in range(256)]
    return "\n".join([*_word_table("m7_sway", sway), *_word_table("m7_sine", sine), ""])


def make_bank_blob(tracks: list[dict], stride: int, names: list[str]) -> tuple[bytes, dict]:
    """One bank's data, laid out at the BLOB_* offsets. Returns the blob and its table sizes."""
    bg2_tiles, bg2_map, marquee = make_bg2(tracks, stride, names)
    ribbon_bytes = stride * 8
    blob = bytearray(0x10000)
    parts = {
        "chars": (BLOB_CHARS, bg2_tiles),
        "map": (BLOB_MAP, bg2_map),
        "static": (BLOB_STATIC, marquee["static_rows"].ljust(MAX_BANK_TRACKS * 52, b"\0")),
        "state": (BLOB_STATE, marquee["state_words"]),
        "screen": (BLOB_SCREEN, marquee["bank_screens"]),
        "vdigits": (BLOB_VDIGITS, marquee["voice_digits"]),
        "vmarks": (BLOB_VMARKS, marquee["voice_marks"]),
        "timer_min": (BLOB_TIMER_MIN, marquee["timer_min"]),
        "timer_tens": (BLOB_TIMER_TENS, marquee["timer_tens"]),
        "timer_ones": (BLOB_TIMER_ONES, marquee["timer_ones"]),
        "ribbon": (BLOB_RIBBON, marquee["ribbons"].ljust(MAX_BANK_TRACKS * ribbon_bytes, b"\0")),
    }
    for name, (offset, data) in parts.items():
        limit = BLOB_LIMITS.get(name, (len(data), len(data)))[1]
        if len(data) > limit:
            raise ValueError(f"bank data '{name}' is {len(data)} bytes, room for {limit}")
        if offset + len(data) > 0x10000:
            raise ValueError(f"bank data '{name}' runs past the end of its 64 KiB bank")
        blob[offset : offset + len(data)] = data
    if len(bg2_map) != 0x1000:
        raise ValueError("BG2 map must be 4096 bytes")
    return bytes(blob), marquee


# Low-res bank data, laid out at LORES_BLOB_* offsets inside the same 64 KiB bank.
LORES_BLOB = {
    "chars": 0x0000,  # 1024 characters (998 used, the rest blank for the scrolling line)
    "map": 0x4000,  # 32x32 map, 2048 bytes, padded to the 4096-byte DMA
    "static": 0x5000,  # track rows, MAX_BANK_TRACKS x 52 bytes
    "state": 0x5400,  # 5 x STATUS_SLOTS x LORES_STATUS_STRIDE bytes
    "screen": 0x7C00,  # bank rows, 3 x LORES_BANK_STRIDE bytes
    "vdigits": 0x7F00,  # voice numbers, 8 x 2 bytes
    "vmarks": 0x7F10,  # O / X, 2 x 2 bytes
    "timer_min_tens": 0x7F14,  # 10 x 2 bytes
    "timer_min_ones": 0x7F28,  # 10 x 2 bytes
    "timer_sec_tens": 0x7F3C,  # 6 x 2 bytes
    "timer_sec_ones": 0x7F48,  # 10 x 2 bytes
    "ribbon": 0x7F5C,  # MAX_BANK_TRACKS ribbons, stride * 8 bytes each
}
LORES_BLOB_LIMITS = {
    "chars": (LORES_BLOB["map"] - LORES_BLOB["chars"], 1024 * 16),
    "static": (LORES_BLOB["state"] - LORES_BLOB["static"], MAX_BANK_TRACKS * 52),
    "state": (LORES_BLOB["screen"] - LORES_BLOB["state"], 5 * STATUS_SLOTS * LORES_STATUS_STRIDE),
    "screen": (LORES_BLOB["vdigits"] - LORES_BLOB["screen"], 3 * LORES_BANK_STRIDE),
}


def make_bank_blob_lores(tracks: list[dict], stride: int, names: list[str]) -> tuple[bytes, dict]:
    """One bank's 256x224 data at the LORES_BLOB offsets, like make_bank_blob."""
    bg2_tiles, bg2_map, marquee = make_bg2_lores(tracks, stride, names)
    if len(bg2_map) != 0x1000:
        raise ValueError(f"low-res map is {len(bg2_map)} bytes, expected 4096 (two screens)")
    ribbon_bytes = stride * 8
    blob = bytearray(0x10000)
    chars = bg2_tiles.ljust(1024 * 16, b"\0")
    parts = {
        "chars": (LORES_BLOB["chars"], chars),
        "map": (LORES_BLOB["map"], bg2_map),
        "static": (LORES_BLOB["static"], marquee["static_rows"].ljust(MAX_BANK_TRACKS * 52, b"\0")),
        "state": (LORES_BLOB["state"], marquee["state_words"]),
        "screen": (LORES_BLOB["screen"], marquee["bank_screens"]),
        "vdigits": (LORES_BLOB["vdigits"], marquee["voice_digits"]),
        "vmarks": (LORES_BLOB["vmarks"], marquee["voice_marks"]),
        "timer_min_tens": (LORES_BLOB["timer_min_tens"], marquee["timer_min_tens"]),
        "timer_min_ones": (LORES_BLOB["timer_min_ones"], marquee["timer_min_ones"]),
        "timer_sec_tens": (LORES_BLOB["timer_sec_tens"], marquee["timer_sec_tens"]),
        "timer_sec_ones": (LORES_BLOB["timer_sec_ones"], marquee["timer_sec_ones"]),
        "ribbon": (LORES_BLOB["ribbon"], marquee["ribbons"].ljust(MAX_BANK_TRACKS * ribbon_bytes, b"\0")),
    }
    for name, (offset, data) in parts.items():
        limit = LORES_BLOB_LIMITS.get(name, (len(data), len(data)))[1]
        if len(data) > limit:
            raise ValueError(f"low-res bank data '{name}' is {len(data)} bytes, room for {limit}")
        if offset + len(data) > 0x10000:
            raise ValueError(
                f"low-res bank data '{name}' runs past the end of its 64 KiB bank "
                f"({offset + len(data)} bytes); shorten the longest track info text"
            )
        blob[offset : offset + len(data)] = data
    return bytes(blob), marquee


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--manifest",
        type=Path,
        help="JSON with 'banks': three lists of SPC paths (bank 1 is playable), optional 'names' "
        "(three bank names)",
    )
    parser.add_argument("--output", type=Path, default=BUILD / "mode5-interlace.sfc")
    parser.add_argument(
        "--resolution",
        type=int,
        choices=(448, 224),
        default=448,
        help="448: 512x448 hi-res (default). 224: 256x224 low-res, the voice picture is a 256x224 PNG",
    )
    parser.add_argument(
        "--hirom",
        action="store_true",
        help="build a 4 MB HiROM ROM with up to 24 songs (default: 8 MB ExHiROM with up to 54)",
    )
    args = parser.parse_args(argv)

    BUILD.mkdir(exist_ok=True)
    manifest = json.loads(args.manifest.read_text()) if args.manifest else {}
    if args.manifest:
        banks = manifest["banks"]
        if len(banks) != BANKS or not banks[0]:
            raise ValueError("the manifest needs three banks, and bank 1 must contain at least one song")
        bank_tracks = [[read_track(Path(path)) for path in bank] for bank in banks]
    else:
        bank_tracks = [load_tracks(), [], []]
    for number, tracks in enumerate(bank_tracks, 1):
        if len(tracks) > MAX_BANK_TRACKS:
            raise ValueError(f"bank {number} supports at most {MAX_BANK_TRACKS} tracks ({len(tracks)} given)")
    slots = [track for tracks in bank_tracks for track in tracks]
    exhirom = not args.hirom
    pairs = song_pair_banks(exhirom)
    if len(slots) > len(pairs):
        mode_name = "ExHiROM" if exhirom else "HiROM"
        raise ValueError(f"a {mode_name} ROM holds at most {len(pairs)} songs ({len(slots)} given)")
    bank_base = [sum(len(t) for t in bank_tracks[:k]) for k in range(BANKS)]
    names = bank_names(manifest.get("names"))

    screen = LORES if args.resolution == 224 else HIRES
    lores = screen is LORES
    voice_path = DEFAULT_WALLPAPER_224 if lores else DEFAULT_WALLPAPER

    def encode_picture(rows: list[list[int]], colors: list[int]) -> tuple[bytes, bytes, list[int]]:
        tiles, wall_map = make_wallpaper(screen, rows, colors)
        return tiles, wall_map, colors

    # Picture banks: the SPC Player logo (tiled over the screen, shown on the track list), then the voice-screen picture.
    walls = [
        encode_picture(*load_logo(screen, LOGO_PATH)),
        encode_picture(*load_wallpaper(screen, voice_path)),
    ]
    if len(walls) != WALL_COUNT:
        raise ValueError("the ROM needs exactly one picture per picture bank")
    palette_colors = walls[0][2]

    bg1_tiles, bg1_map = make_bg1(screen)
    if len(bg1_tiles) > 0x8000:
        raise ValueError("bg1 character data exceeds the lower half of bank $C0")
    stride = ribbon_stride(bank_tracks, LORES_TEXT_CHARS if lores else WINDOW_CHARS)
    make_blob = make_bank_blob_lores if lores else make_bank_blob
    blobs = [make_blob(tracks, stride, names) for tracks in bank_tracks]
    scroll_bytes = [n for _, marquee in blobs for n in marquee["scroll_bytes"]]

    # Layout (file offsets via bank_offset): $C0 holds bg1 tiles at offset 0 and the code in its
    # upper half. $C1-$C2 are the picture banks (logo, voice screen), $C3-$C5 the bank data, songs start at $C6.
    # ExHiROM adds songs in $41-$7C, the second 4 MiB; the code then sits at $40:8000.
    code_base = bank_offset(0x40) + 0x8000 if exhirom else 0x8000
    wall_banks = [WALL_FIRST_BANK + k for k in range(WALL_COUNT)]
    blob_banks = [BLOB_FIRST_BANK + k for k in range(BANKS)]
    sky = load_sky(SKY_PATH)
    map_data = load_map(sky)
    map_layout, map_col_table, map_row_table = make_map_banks(map_data, map_first_bank(exhirom), sky)
    map_banks = [map_first_bank(exhirom) + k for k in range(len(map_layout))]
    last_map_bank = map_banks[-1]
    if last_map_bank > (0x7D if exhirom else 0xFE):
        raise ValueError(f"map needs {len(map_banks)} banks and runs past bank ${last_map_bank:02x}")
    persp_bank = last_map_bank + 1
    if persp_bank + PERSP_BANKS - 1 > (0x7D if exhirom else 0xFE):
        raise ValueError(f"perspective banks ${persp_bank:02x} run past the ROM's last bank")
    song_banks = pairs[: len(slots)]
    end = max(
        [bank_offset(BG1_BANK) + 0x10000]
        + [bank_offset(bank) + 0x10000 for bank in wall_banks + blob_banks]
        + [bank_offset(M7_BANK) + 0x10000]
        + [bank_offset(bank) + 0x10000 for bank in map_banks]
        + [bank_offset(persp_bank) + PERSP_BANKS * 0x10000]
        + [bank_offset(bank) + 0x20000 for bank in song_banks]
    )
    if exhirom:
        rom_size = EXHIROM_SIZE
    else:
        rom_size = 1 << (end - 1).bit_length()
        if rom_size > HIROM_SIZE:
            raise ValueError("HiROM layout does not fit in 4 MB")
    mapmode = 0x25 if exhirom else 0x21
    checksum_offset = code_base + 0x7FDC

    if lores:
        voice_words = blobs[0][1]["voice_words"]
        if any(marquee["voice_words"] != voice_words for _, marquee in blobs):
            raise ValueError("voice-page tile numbers differ between banks")
        blob_lines = [
            f"BLOB_CHARS = ${LORES_BLOB['chars']:04x}",
            f"BLOB_MAP = ${LORES_BLOB['map']:04x}",
            f"BLOB_STATIC = ${LORES_BLOB['static']:04x}",
            f"BLOB_STATE = ${LORES_BLOB['state']:04x}",
            f"BLOB_SCREEN = ${LORES_BLOB['screen']:04x}",
            f"BLOB_VDIGITS = ${LORES_BLOB['vdigits']:04x}",
            f"BLOB_VMARKS = ${LORES_BLOB['vmarks']:04x}",
            f"BLOB_RIBBON = ${LORES_BLOB['ribbon']:04x}",
            f"BLOB_TIMER_MIN_TENS = ${LORES_BLOB['timer_min_tens']:04x}",
            f"BLOB_TIMER_MIN_ONES = ${LORES_BLOB['timer_min_ones']:04x}",
            f"BLOB_TIMER_SEC_TENS = ${LORES_BLOB['timer_sec_tens']:04x}",
            f"BLOB_TIMER_SEC_ONES = ${LORES_BLOB['timer_sec_ones']:04x}",
            f"BG2_CHARS_SIZE = {LORES_BLOB_LIMITS['chars'][1]}",
            *[f"VW_{name} = ${voice_words[char]:04x}" for name, char in (
                ("O", "O"), ("N", "N"), ("M", "M"), ("U", "U"), ("T", "T"),
                ("E", "E"), ("D", "D"), ("GT", ">"), ("SP", " "),
                ("S", "S"), ("G", "G"), ("F", "F"), ("PCT", "%"),
            )],
            *[f"VW_D{d} = ${voice_words[str(d)]:04x}" for d in range(10)],
        ]
    else:
        blob_lines = [
            f"BLOB_CHARS = ${BLOB_CHARS:04x}",
            f"BLOB_MAP = ${BLOB_MAP:04x}",
            f"BLOB_STATIC = ${BLOB_STATIC:04x}",
            f"BLOB_STATE = ${BLOB_STATE:04x}",
            f"BLOB_SCREEN = ${BLOB_SCREEN:04x}",
            f"BLOB_VDIGITS = ${BLOB_VDIGITS:04x}",
            f"BLOB_VMARKS = ${BLOB_VMARKS:04x}",
            f"BLOB_RIBBON = ${BLOB_RIBBON:04x}",
            f"BLOB_TIMER_MIN = ${BLOB_TIMER_MIN:04x}",
            f"BLOB_TIMER_TENS = ${BLOB_TIMER_TENS:04x}",
            f"BLOB_TIMER_ONES = ${BLOB_TIMER_ONES:04x}",
            f"BG2_CHARS_SIZE = {BLOB_LIMITS['chars'][1]}",
        ]

    tracks_inc = [
        f"track_count = {len(slots)}",
        f"bank_count = {len(bank_tracks)}",
        "bank_tracks:\n    .byte " + ", ".join(f"${len(t):02x}" for t in bank_tracks),
        "bank_base:\n    .byte " + ", ".join(f"${v:02x}" for v in bank_base),
        "bank_blob:\n    .byte " + ", ".join(f"${v:02x}" for v in blob_banks),
        f"WALL_FIRST_BANK = ${WALL_FIRST_BANK:02x}",
        "track_banks:\n    .byte " + ", ".join(f"${bank:02x}" for bank in song_banks),
        "track_control_hooks:\n    .byte " + ", ".join("$01" if t["hooks"] else "$00" for t in slots),
        f"RIBBON_BYTES = {stride * 8}",
        f"WALL_TILES_SIZE = {WALL_TILE_BYTES}",
        f"WALL_MAP_OFFSET = ${WALL_MAP_OFFSET:04x}",
        f"WALL_PAL_OFFSET = ${WALL_PAL_OFFSET:04x}",
        f"WALL_BACKDROP_OFFSET = ${WALL_BACKDROP_OFFSET:04x}",
        "track_scroll:\n    .word " + ", ".join(f"${n:04x}" for n in scroll_bytes),
        "track_len_min:\n    .byte " + ", ".join(f"${t['length'] // 60:02x}" for t in slots),
        "track_len_sec:\n    .byte " + ", ".join(f"${t['length'] % 60:02x}" for t in slots),
        *blob_lines,
    ]
    (BUILD / "tracks.inc").write_text("\n".join(tracks_inc) + "\n")
    (BUILD / "spc_engine.s").write_text(make_engine())
    (BUILD / "m7.inc").write_text(make_m7_inc())
    (BUILD / "map.inc").write_text(make_map_inc(map_banks, map_col_table, map_row_table, persp_bank))
    (BUILD / "m7_tables.inc").write_text(make_m7_tables_inc())
    panel_clip_table, panel_blend_table = make_panel_tables()
    for name, data in (
        ("palette", make_palette(palette_colors)),
        ("bg1_tiles", bg1_tiles),
        ("bg1_map", bg1_map),
        ("cycle", make_cycle()),
        ("bwcycle", make_bwcycle()),
        ("window", make_window_table_lores() if lores else make_window_table()),
        ("clip", panel_clip_table),
        ("blend", panel_blend_table),
        ("blank_row", blobs[0][1]["blank_row"]),
        ("dedicated_row", blobs[0][1]["dedicated_row"]),
    ):
        (BUILD / f"{name}.bin").write_bytes(data)

    image = BUILD / "main.bin"
    if lores:
        layout_placeholders = {
            "MAPADR0_PLACEHOLDER": str(0x6800 + LORES_TRACK_FIRST_ROW * 32 + LORES_TEXT_LEFT),
            "DEDICATED_VRAM_PLACEHOLDER": f"${0x4000 + LORES_STATIC_CHARS * 8:04x}",
            "LISTROW0_PLACEHOLDER": str(0x6800 + LORES_BANK_ROWS[0] * 32 + LORES_TEXT_LEFT),
            "STATEROW_PLACEHOLDER": str(0x6800 + LORES_STATE_ROW * 32 + LORES_TEXT_LEFT),
            "TITLE_VRAM_PLACEHOLDER": str(0x6C00 + LORES_TITLE_ROW * 32 + LORES_TEXT_LEFT),
        }
    else:
        layout_placeholders = {
            "MAPADR0_PLACEHOLDER": str(0x6800 + (TEXT_FIRST_ROW + LINE_STEP) * 32 + TEXT_LEFT),
            "DEDICATED_VRAM_PLACEHOLDER": f"${0x4000 + 2 * DEDICATED_PAIR * 8:04x}",
            "LISTROW0_PLACEHOLDER": str(0x6800 + STAT_ROWS[0] * 32 + STAT_TEXT_LEFT),
            "STATEROW_PLACEHOLDER": str(0x6800 + STAT_ROWS[0] * 32 + STAT_RIGHT_FIRST),
            "TITLE_VRAM_PLACEHOLDER": "0",
        }
    replacements = {
        "SIZE_PLACEHOLDER": str(len(bg1_tiles)),
        "BG1_BANK_PLACEHOLDER": f"${BG1_BANK:02x}",
        "MAPMODE_PLACEHOLDER": f"${mapmode:02x}",
        "ROMSZ_PLACEHOLDER": str(rom_size.bit_length() - 11),
        "LOWRES_PLACEHOLDER": "1" if lores else "0",
        **layout_placeholders,
    }
    source = (ROOT / "asm" / "main.s").read_text()
    for key, value in replacements.items():
        source = source.replace(key, value)
    generated = BUILD / "main_gen.s"
    generated.write_text(source)
    subprocess.run(["64tass", "-b", "--nostart", "-o", str(image), str(generated)], check=True)
    generated.unlink()
    base = image.read_bytes()
    if len(base) != 0x8000:
        raise ValueError(f"unexpected code size: {len(base)}")
    rom = bytearray(b"\xff" * rom_size)
    rom[code_base : code_base + 0x8000] = base
    for offset_bank, track in zip(song_banks, slots):
        if len(track["data"]) > 0x20000:
            raise ValueError("SPC snapshot does not fit in its two banks")
        start = bank_offset(offset_bank)
        rom[start : start + len(track["data"])] = track["data"]
    start = bank_offset(BG1_BANK)
    rom[start : start + len(bg1_tiles)] = bg1_tiles
    for bank, (tiles, wall_map, colors) in zip(wall_banks, walls):
        start = bank_offset(bank)
        rom[start : start + 0x10000] = make_wall_bank(tiles, wall_map, colors)
    for bank, (blob, _) in zip(blob_banks, blobs):
        start = bank_offset(bank)
        rom[start : start + 0x10000] = blob
    start = bank_offset(M7_BANK)
    rom[start : start + 0x10000] = make_m7_bank(slots, bank_tracks, bank_base, load_font())
    for bank, data in zip(map_banks, map_layout):
        start = bank_offset(bank)
        rom[start : start + 0x10000] = data
    start = bank_offset(persp_bank)
    rom[start : start + PERSP_BANKS * 0x10000] = make_persp_bank()
    rom[checksum_offset : checksum_offset + 4] = b"\0\0\0\0"
    checksum = (sum(rom) + 0x01FE) & 0xFFFF
    rom[checksum_offset : checksum_offset + 2] = (checksum ^ 0xFFFF).to_bytes(2, "little")
    rom[checksum_offset + 2 : checksum_offset + 4] = checksum.to_bytes(2, "little")
    args.output.write_bytes(rom)
    image.unlink()
    mode_name = "ExHiROM" if exhirom else "HiROM"
    counts = ", ".join(f"bank {k + 1}: {len(t)}" for k, t in enumerate(bank_tracks))
    print(f"Built {args.output} ({len(rom)} bytes, {mode_name}, {len(slots)} songs; {counts})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
