#!/usr/bin/env python3
"""Build a deterministic HiROM playlist with embedded SPC snapshots."""

from __future__ import annotations

import argparse
import hashlib
import math
from pathlib import Path
import shutil
import subprocess

try:
    from tools.inspect_spc import SPCFormatError, parse_spc
except ModuleNotFoundError:
    from inspect_spc import SPCFormatError, parse_spc

MIN_ROM_SIZE = 0x40000
BASE_SIZE = 0x8000
CODE_OFFSET = 0x8000
ASSET_OFFSET = 0x10000
TRACK_SLOT_SIZE = 0x20000
HEADER_OFFSET = 0xFFC0
CHECKSUM_OFFSET = 0xFFDC


def pack_rom(
    base: bytes, tracks: list[tuple[str, bytes]], splash_assets: bytes = b""
) -> bytes:
    """Place code, SPC snapshots, and splash assets in the HiROM image."""
    if len(base) != BASE_SIZE:
        raise ValueError(f"assembler output must be {BASE_SIZE} bytes, got {len(base)}")
    if not tracks:
        raise ValueError("at least one SPC track is required")
    if len(tracks) > 31:
        raise ValueError("at most 31 SPC tracks fit in this HiROM layout")

    for _, spc in tracks:
        if len(spc) > TRACK_SLOT_SIZE:
            raise ValueError(
                f"SPC snapshot exceeds {TRACK_SLOT_SIZE}-byte track slot"
            )
        parse_spc(spc)

    if len(splash_assets) > 0x10000:
        raise ValueError("splash assets must fit in one HiROM bank")

    splash_offset = ASSET_OFFSET + len(tracks) * TRACK_SLOT_SIZE
    required_size = splash_offset + len(splash_assets)
    rom_size = max(MIN_ROM_SIZE, 1 << (required_size - 1).bit_length())
    if rom_size > 0x400000:
        raise ValueError("ROM exceeds the 4 MiB HiROM limit")

    rom = bytearray(rom_size)
    rom[CODE_OFFSET : CODE_OFFSET + BASE_SIZE] = base
    rom[HEADER_OFFSET + 0x17] = rom_size.bit_length() - 11
    for index, (_, spc) in enumerate(tracks):
        offset = ASSET_OFFSET + index * TRACK_SLOT_SIZE
        rom[offset : offset + len(spc)] = spc
    rom[splash_offset : splash_offset + len(splash_assets)] = splash_assets

    if rom[HEADER_OFFSET : HEADER_OFFSET + 21] != b"SNES SPC PLAYLIST    ":
        raise ValueError("internal header title does not match the SPC playlist")
    if rom[HEADER_OFFSET + 0x15 : HEADER_OFFSET + 0x1C] != bytes(
        (0x21, 0x00, rom_size.bit_length() - 11, 0x00, 0x00, 0x00, 0x00)
    ):
        raise ValueError(f"internal header is not configured for a {rom_size // 1024} KiB HiROM")
    if rom[0xFFFC:0xFFFE] != b"\x00\x80":
        raise ValueError("emulation-mode reset vector must point to $00:$8000")

    rom[CHECKSUM_OFFSET : CHECKSUM_OFFSET + 4] = b"\0\0\0\0"
    checksum = (sum(rom) + 0x01FE) & 0xFFFF
    complement = checksum ^ 0xFFFF
    rom[CHECKSUM_OFFSET : CHECKSUM_OFFSET + 2] = complement.to_bytes(2, "little")
    rom[CHECKSUM_OFFSET + 2 : CHECKSUM_OFFSET + 4] = checksum.to_bytes(2, "little")
    return bytes(rom)


def make_splash_constants(
    track_count: int, tiles: bytes, tilemap: bytes, palette: bytes
) -> tuple[bytes, str]:
    """Validate splash binaries and describe their HiROM source addresses."""
    if not tiles or len(tiles) % 64:
        raise ValueError("splash tile data must contain complete 8-bpp tiles")
    if len(tiles) // 64 > 448:
        raise ValueError("splash tile data exceeds the 448-tile Mode 3 limit")
    if len(tilemap) != 0x800:
        raise ValueError("splash tile map must be exactly 2048 bytes")
    if len(palette) != 512:
        raise ValueError("splash palette must contain 256 SNES colors")
    bank = 0xC1 + track_count * 2
    if bank > 0xFF:
        raise ValueError("splash assets exceed the HiROM bank address space")

    map_address = len(tiles)
    palette_address = map_address + len(tilemap)
    payload = tiles + tilemap + palette
    if len(payload) > 0x10000:
        raise ValueError("splash asset bundle must fit in one HiROM bank")
    constants = (
        f"splash_asset_bank = ${bank:02x}\n"
        "splash_tiles_addr = $0000\n"
        f"splash_tiles_size = ${len(tiles):04x}\n"
        f"splash_map_addr = ${map_address:04x}\n"
        "splash_map_size = $0800\n"
        f"splash_palette_addr = ${palette_address:04x}\n"
        "splash_palette_size = $0200\n"
    )
    return payload, constants


def make_runtime_graphics_bundle(
    track_count: int,
    splash_tiles: bytes,
    splash_map: bytes,
    splash_palette: bytes,
    info_tiles: bytes,
    info_map: bytes,
    info_palette: bytes,
    portal_shape_maps: bytes,
    info_reveal_count: int,
) -> tuple[bytes, str]:
    splash_payload, constants = make_splash_constants(
        track_count, splash_tiles, splash_map, splash_palette
    )
    if not info_tiles or len(info_tiles) % 64:
        raise ValueError("controller info tile data must contain complete 8-bpp tiles")
    if len(info_tiles) // 64 > 896:
        raise ValueError("controller info screen exceeds the 896-tile Mode 3 limit")
    if len(info_map) != 0x800:
        raise ValueError("controller info map must be exactly 2048 bytes")
    if len(info_palette) != 512:
        raise ValueError("controller info palette must contain 256 SNES colors")
    if len(portal_shape_maps) != 3 * 0x800:
        raise ValueError("exactly three alternate portal shape maps are required")
    if not 1 <= info_reveal_count <= 255:
        raise ValueError("controller info reveal sequence must fit the 8-bpp palette")

    info_tiles_address = len(splash_payload)
    info_map_address = info_tiles_address + len(info_tiles)
    info_palette_address = info_map_address + len(info_map)
    shape_maps_address = info_palette_address + len(info_palette)
    payload = (
        splash_payload
        + info_tiles
        + info_map
        + info_palette
        + portal_shape_maps
    )
    if len(payload) > 0x10000:
        raise ValueError("runtime graphics must fit in one HiROM bank")

    constants += (
        f"info_tiles_addr = ${info_tiles_address:04x}\n"
        f"info_tiles_size = ${len(info_tiles):04x}\n"
        f"info_map_addr = ${info_map_address:04x}\n"
        "info_map_size = $0800\n"
        f"info_palette_addr = ${info_palette_address:04x}\n"
        "info_palette_size = $0200\n"
        f"portal_shape_maps_addr = ${shape_maps_address:04x}\n"
        f"portal_shape_map_count = ${len(portal_shape_maps) // 0x800:02x}\n"
        "portal_shape_map_size = $0800\n"
        f"info_reveal_count = ${info_reveal_count:02x}\n"
    )
    return payload, constants


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--assembler", default="64tass")
    parser.add_argument(
        "--root", type=Path, default=Path(__file__).resolve().parents[1]
    )
    args = parser.parse_args()

    root = args.root.resolve()
    assets_dir = root / "assets"
    asset_paths = sorted(assets_dir.glob("*.spc")) + sorted(
        (assets_dir / "tracks").glob("*.spc")
    )
    source_path = root / "asm" / "player.s"
    build_dir = root / "build"
    output_path = build_dir / "spc-player.sfc"
    base_path = build_dir / "player-base.bin"

    try:
        if not asset_paths:
            raise ValueError("no SPC files found in assets/ or assets/tracks/")
        tracks = [(path.stem, path.read_bytes()) for path in asset_paths]
        for _, spc in tracks:
            parse_spc(spc)
        splash_tiles = (assets_dir / "splash_logo_tiles.bin").read_bytes()
        splash_map = (assets_dir / "splash_logo_map.bin").read_bytes()
        splash_palette = (assets_dir / "splash_logo_palette.bin").read_bytes()
        portal_tiles, portal_map, portal_palette = make_portal_assets()
        info_tiles, info_map, info_palette, info_reveal_count = (
            make_controller_info_assets()
        )
        portal_shape_maps = make_portal_shape_maps(portal_map)
        runtime_graphics, graphics_constants = make_runtime_graphics_bundle(
            len(tracks),
            splash_tiles,
            splash_map,
            splash_palette,
            info_tiles,
            info_map,
            info_palette,
            portal_shape_maps,
            info_reveal_count,
        )
    except (OSError, SPCFormatError, ValueError) as exc:
        parser.error(f"ROM assets are missing or invalid: {exc}")

    assembler = shutil.which(args.assembler)
    if assembler is None:
        parser.error(
            f"cannot find {args.assembler!r}; install 64tass or set ASSEMBLER=/path/to/64tass"
        )

    build_dir.mkdir(parents=True, exist_ok=True)
    try:
        bank_table, title_table, game_table, artist_table, hook_table = make_track_tables(tracks)
        (build_dir / "tracks.inc").write_text(
            f"track_count = {len(tracks)}\n"
            f"track_banks:\n    .byte {bank_table}\n"
            "track_titles:\n    .byte "
            + "\n    .byte ".join(title_table.splitlines())
            + "\ntrack_games:\n    .byte "
            + "\n    .byte ".join(game_table.splitlines())
            + "\ntrack_artists:\n    .byte "
            + "\n    .byte ".join(artist_table.splitlines())
            + "\ntrack_control_hooks:\n    .byte "
            + hook_table
            + "\n"
            + graphics_constants,
            encoding="ascii",
        )
        (build_dir / "font.bin").write_bytes(make_font())
        (build_dir / "portal_tiles.bin").write_bytes(portal_tiles)
        (build_dir / "portal_map.bin").write_bytes(portal_map)
        (build_dir / "portal_palette.bin").write_bytes(portal_palette)
        (build_dir / "portal_shape_maps.bin").write_bytes(portal_shape_maps)
        (build_dir / "controller_info_tiles.bin").write_bytes(info_tiles)
        (build_dir / "controller_info_map.bin").write_bytes(info_map)
        (build_dir / "controller_info_palette.bin").write_bytes(info_palette)
        (build_dir / "portal_fade_palette.bin").write_bytes(
            make_portal_fade_palette(portal_palette)
        )
    except ValueError as exc:
        parser.error(str(exc))
    try:
        subprocess.run(
            [assembler, "-a", "-f", "-b", "-q", "-o", str(base_path), str(source_path)],
            check=True,
            cwd=root,
        )
        base = base_path.read_bytes()
        rom = pack_rom(base, tracks, runtime_graphics)
        output_path.write_bytes(rom)
    except (OSError, subprocess.CalledProcessError, ValueError) as exc:
        parser.error(f"ROM build failed: {exc}")
    finally:
        base_path.unlink(missing_ok=True)

    print(
        f"Built {output_path} ({len(rom)} bytes, HiROM; {len(tracks)} track(s); "
        f"SPC SHA-256s: {', '.join(hashlib.sha256(spc).hexdigest() for _, spc in tracks)})."
    )
    return 0


def make_track_tables(
    tracks: list[tuple[str, bytes]],
) -> tuple[str, str, str, str, str]:
    banks = []
    titles = []
    games = []
    artists = []
    hooks = []
    for index, (name, spc) in enumerate(tracks):
        bank = 0xC1 + index * 2
        if bank > 0xFF:
            raise ValueError("track bank address exceeds HiROM address space")
        banks.append(f"${bank:02x}")
        image = parse_spc(spc)
        titles.append(_make_text_record(image.song_title or name))
        games.append(_make_text_record(image.game_title or "N/A"))
        artists.append(_make_text_record(image.artist or "N/A"))
        hooks.append("$01" if supports_control_hooks(spc) else "$00")
    return (
        ", ".join(banks),
        "\n".join(titles),
        "\n".join(games),
        "\n".join(artists),
        ", ".join(hooks),
    )


def supports_control_hooks(spc: bytes) -> bool:
    image = parse_spc(spc)
    ram = image.ram
    hook_ram = ram[0xFA00:0xFAFD]
    hook_region_unused = all(value in (0x00, 0xFF) for value in hook_ram)
    echo_start = image.dsp[0x6D] << 8
    echo_length = (image.dsp[0x7D] & 0x0F) * 0x800
    echo_end = echo_start + echo_length
    echo_overlaps_hook = False
    if echo_length:
        if echo_end <= 0x10000:
            echo_overlaps_hook = echo_start < 0xFAFD and 0xFA00 < echo_end
        else:
            echo_overlaps_hook = (
                echo_start < 0xFAFD or 0xFA00 < (echo_end & 0xFFFF)
            )
    return (
        ram[0x0279:0x027C] == b"\x3f\xaf\x0c"
        and ram[0x027C:0x0280] == b"\xeb\xfd\xf0\xf9"
        and ram[0x0CAF:0x0CB1] == b"\xf8\xf4"
        and ram[0x0FF9:0x100F] == b"\xc8\xf0\xb0\x04\xc8\x90\xb0\x0d\x7d\x28\x1f\x1c\xfd\xf6\xb3\x14\x2d\xf6\xb2\x14\x2d\x6f"
        and ram[0x14BA:0x14BE] == b"\xdd\x12\xdd\x12"
        and ram[0x14D2:0x14D4] == b"\x2c\x11"
        and ram[0x1329:0x132C] == b"\x8f\x03\xf1"
        and hook_region_unused
        and not echo_overlaps_hook
    )


def _make_text_record(value: str) -> str:
    cleaned = "".join(
        char
        if char in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 -.:/>%"
        else " "
        for char in value
    )
    text = cleaned[:44].ljust(44)
    return ", ".join([*(f"${ord(char):02x}" for char in text), "$00"])


def make_font() -> bytes:
    glyphs = {
        " ": ("00000",) * 7,
        "A": ("01110","10001","10001","11111","10001","10001","10001"),
        "B": ("11110","10001","10001","11110","10001","10001","11110"),
        "C": ("01111","10000","10000","10000","10000","10000","01111"),
        "D": ("11110","10001","10001","10001","10001","10001","11110"),
        "E": ("11111","10000","10000","11110","10000","10000","11111"),
        "F": ("11111","10000","10000","11110","10000","10000","10000"),
        "G": ("01111","10000","10000","10111","10001","10001","01111"),
        "H": ("10001","10001","10001","11111","10001","10001","10001"),
        "I": ("11111","00100","00100","00100","00100","00100","11111"),
        "J": ("00111","00010","00010","00010","10010","10010","01100"),
        "K": ("10001","10010","10100","11000","10100","10010","10001"),
        "L": ("10000","10000","10000","10000","10000","10000","11111"),
        "M": ("10001","11011","10101","10101","10001","10001","10001"),
        "N": ("10001","11001","10101","10011","10001","10001","10001"),
        "O": ("01110","10001","10001","10001","10001","10001","01110"),
        "P": ("11110","10001","10001","11110","10000","10000","10000"),
        "Q": ("01110","10001","10001","10001","10101","10010","01101"),
        "R": ("11110","10001","10001","11110","10100","10010","10001"),
        "S": ("01111","10000","10000","01110","00001","00001","11110"),
        "T": ("11111","00100","00100","00100","00100","00100","00100"),
        "U": ("10001","10001","10001","10001","10001","10001","01110"),
        "V": ("10001","10001","10001","10001","10001","01010","00100"),
        "W": ("10001","10001","10001","10101","10101","10101","01010"),
        "X": ("10001","10001","01010","00100","01010","10001","10001"),
        "Y": ("10001","10001","01010","00100","00100","00100","00100"),
        "Z": ("11111","00001","00010","00100","01000","10000","11111"),
        "a": ("00000","00000","01110","00001","01111","10001","01111"),
        "b": ("10000","10000","10110","11001","10001","10001","11110"),
        "c": ("00000","00000","01111","10000","10000","10000","01111"),
        "d": ("00001","00001","01101","10011","10001","10001","01111"),
        "e": ("00000","00000","01110","10001","11111","10000","01111"),
        "f": ("00110","01001","01000","11100","01000","01000","01000"),
        "g": ("00000","01111","10001","10001","01111","00001","01110"),
        "h": ("10000","10000","10110","11001","10001","10001","10001"),
        "i": ("00100","00000","01100","00100","00100","00100","01110"),
        "j": ("00010","00000","00110","00010","00010","10010","01100"),
        "k": ("10000","10000","10010","10100","11000","10100","10010"),
        "l": ("01100","00100","00100","00100","00100","00100","01110"),
        "m": ("00000","00000","11010","10101","10101","10101","10101"),
        "n": ("00000","00000","10110","11001","10001","10001","10001"),
        "o": ("00000","00000","01110","10001","10001","10001","01110"),
        "p": ("00000","00000","11110","10001","11110","10000","10000"),
        "q": ("00000","00000","01111","10001","01111","00001","00001"),
        "r": ("00000","00000","10110","11001","10000","10000","10000"),
        "s": ("00000","00000","01111","10000","01110","00001","11110"),
        "t": ("01000","01000","11100","01000","01000","01001","00110"),
        "u": ("00000","00000","10001","10001","10001","10011","01101"),
        "v": ("00000","00000","10001","10001","10001","01010","00100"),
        "w": ("00000","00000","10001","10001","10101","10101","01010"),
        "x": ("00000","00000","10001","01010","00100","01010","10001"),
        "y": ("00000","10001","10001","10001","01111","00001","01110"),
        "z": ("00000","00000","11111","00010","00100","01000","11111"),
        "0": ("01110","10001","10011","10101","11001","10001","01110"),
        "1": ("00100","01100","00100","00100","00100","00100","01110"),
        "2": ("01110","10001","00001","00010","00100","01000","11111"),
        "3": ("11110","00001","00001","01110","00001","00001","11110"),
        "4": ("00010","00110","01010","10010","11111","00010","00010"),
        "5": ("11111","10000","10000","11110","00001","00001","11110"),
        "6": ("01110","10000","10000","11110","10001","10001","01110"),
        "7": ("11111","00001","00010","00100","01000","01000","01000"),
        "8": ("01110","10001","10001","01110","10001","10001","01110"),
        "9": ("01110","10001","10001","01111","00001","00001","01110"),
        ":": ("00000","00100","00100","00000","00100","00100","00000"),
        "+": ("00000","00100","00100","11111","00100","00100","00000"),
        "-": ("00000","00000","00000","11111","00000","00000","00000"),
        ">": ("10000","01000","00100","00010","00100","01000","10000"),
        ".": ("00000","00000","00000","00000","00000","00100","00100"),
        "/": ("00001","00010","00010","00100","01000","01000","10000"),
        "%": ("11001","11010","00100","01000","10110","00110","00000"),
    }
    output = bytearray()
    for code in range(32, 128):
        rows = glyphs.get(chr(code), ("00000",) * 7)
        planes = [0] * 16
        for y, row in enumerate(rows):
            planes[y * 2] = int(row, 2) << 2
        output.extend(planes)
    return bytes(output)


def make_8bpp_tilemap(
    pixels: bytes, width: int, height: int, max_tiles: int = 448
) -> tuple[bytes, bytes]:
    """Pack an indexed 256-pixel-wide image into deduplicated SNES 8-bpp tiles."""
    if width != 256 or height > 256 or width % 8 or height % 8:
        raise ValueError("8-bpp tile images must be 256 pixels wide and tile-aligned")
    if len(pixels) != width * height:
        raise ValueError("8-bpp image pixel buffer has an invalid size")

    tiles = bytearray(64)
    tile_ids = {bytes(64): 0}
    tilemap = bytearray()
    for tile_y in range(0, height, 8):
        for tile_x in range(0, width, 8):
            tile = bytes(
                pixels[(tile_y + row) * width + tile_x + column]
                for row in range(8)
                for column in range(8)
            )
            tile_number = tile_ids.get(tile)
            if tile_number is None:
                tile_number = len(tile_ids)
                if tile_number >= max_tiles:
                    raise ValueError(
                        f"8-bpp image exceeds the {max_tiles}-tile VRAM limit"
                    )
                tile_ids[tile] = tile_number
                for plane_pair in range(4):
                    for row in range(8):
                        for plane in (plane_pair * 2, plane_pair * 2 + 1):
                            value = 0
                            for column in range(8):
                                color_index = tile[row * 8 + column]
                                value |= ((color_index >> plane) & 1) << (7 - column)
                            tiles.append(value)
            tilemap.extend(tile_number.to_bytes(2, "little"))

    tilemap.extend(bytes(0x800 - len(tilemap)))
    return bytes(tiles), bytes(tilemap)


def make_controller_info_assets() -> tuple[bytes, bytes, bytes, int]:
    """Draw a monochrome controller guide with a palette-driven reveal order."""
    width, height = 256, 224
    pixels = bytearray(width * height)
    reveal_count = 0
    font = make_font()

    def next_color() -> int:
        nonlocal reveal_count
        reveal_count += 1
        if reveal_count > 255:
            raise ValueError("controller guide exceeds the 8-bpp palette limit")
        return reveal_count

    def plot(x: int, y: int, color: int) -> None:
        if 0 <= x < width and 0 <= y < height:
            pixels[y * width + x] = color

    def draw_line(
        start: tuple[int, int],
        end: tuple[int, int],
        color: int,
        dotted: bool = False,
    ) -> None:
        x, y = start
        end_x, end_y = end
        dx = abs(end_x - x)
        sx = 1 if x < end_x else -1
        dy = -abs(end_y - y)
        sy = 1 if y < end_y else -1
        error = dx + dy
        step = 0
        while True:
            if not dotted or step % 2 == 0:
                plot(x, y, color)
            if x == end_x and y == end_y:
                break
            doubled = error * 2
            if doubled >= dy:
                error += dy
                x += sx
            if doubled <= dx:
                error += dx
                y += sy
            step += 1

    def draw_polyline(points: list[tuple[int, int]], color: int) -> None:
        for first, second in zip(points, points[1:]):
            draw_line(first, second, color)

    def draw_cubic(
        control: tuple[tuple[int, int], tuple[int, int], tuple[int, int], tuple[int, int]],
        color: int,
    ) -> None:
        first, second, third, fourth = control
        points = []
        for step in range(33):
            t = step / 32
            inverse = 1 - t
            x = (
                inverse**3 * first[0]
                + 3 * inverse**2 * t * second[0]
                + 3 * inverse * t**2 * third[0]
                + t**3 * fourth[0]
            )
            y = (
                inverse**3 * first[1]
                + 3 * inverse**2 * t * second[1]
                + 3 * inverse * t**2 * third[1]
                + t**3 * fourth[1]
            )
            points.append((round(x), round(y)))
        draw_polyline(points, color)

    def draw_ellipse(
        center_x: int,
        center_y: int,
        radius_x: int,
        radius_y: int,
        color: int,
    ) -> None:
        points = []
        for step in range(65):
            angle = math.tau * step / 64
            points.append(
                (
                    round(center_x + radius_x * math.cos(angle)),
                    round(center_y + radius_y * math.sin(angle)),
                )
            )
        draw_polyline(points, color)

    def draw_text(text: str, x: int, y: int) -> None:
        color = next_color()
        for character_index, character in enumerate(text):
            offset = (ord(character) - 0x20) * 16
            for row in range(7):
                row_bits = font[offset + row * 2] >> 2
                for column in range(5):
                    if row_bits & (1 << (4 - column)):
                        plot(x + character_index * 6 + column, y + row, color)

    def draw_right_text(text: str, y: int) -> None:
        draw_text(text, width - len(text) * 6 + 1, y)

    def draw_vertical_text(text: str, center_x: int, y: int) -> None:
        for character_index, character in enumerate(text):
            draw_text(character, center_x - 2, y + character_index * 8)

    outer_curves = (
        ((20, 96), (20, 76), (36, 56), (60, 50)),
        ((60, 50), (78, 45), (96, 46), (108, 53)),
        ((108, 53), (116, 54), (119, 55), (123, 56)),
        ((123, 56), (126, 56), (130, 56), (133, 56)),
        ((133, 56), (137, 55), (140, 54), (148, 53)),
        ((148, 53), (161, 46), (179, 45), (198, 50)),
        ((198, 50), (222, 57), (236, 76), (236, 96)),
        ((236, 96), (236, 115), (222, 131), (200, 136)),
        ((200, 136), (179, 140), (158, 128), (141, 123)),
        ((141, 123), (132, 120), (124, 120), (115, 122)),
        ((115, 122), (96, 126), (77, 140), (56, 136)),
        ((56, 136), (33, 132), (20, 115), (20, 96)),
    )
    for curve in outer_curves:
        draw_cubic(curve, next_color())

    inner_curves = (
        ((29, 96), (29, 77), (43, 62), (63, 57)),
        ((63, 57), (81, 53), (96, 54), (105, 60)),
        ((105, 60), (113, 62), (117, 63), (122, 63)),
        ((122, 63), (126, 63), (130, 63), (134, 63)),
        ((134, 63), (139, 63), (143, 62), (151, 60)),
        ((151, 60), (161, 54), (177, 53), (196, 57)),
        ((196, 57), (215, 62), (227, 77), (227, 96)),
        ((227, 96), (227, 113), (214, 124), (197, 127)),
        ((197, 127), (179, 131), (159, 120), (140, 116)),
        ((140, 116), (131, 114), (125, 114), (116, 116)),
        ((116, 116), (97, 120), (78, 131), (58, 127)),
        ((58, 127), (40, 124), (29, 113), (29, 96)),
    )
    for curve in inner_curves:
        draw_cubic(curve, next_color())

    for center_x in (64, 192):
        color = next_color()
        draw_polyline(
            [
                (center_x - 21, 51),
                (center_x - 21, 43),
                (center_x - 17, 39),
                (center_x + 17, 39),
                (center_x + 21, 43),
                (center_x + 21, 51),
            ],
            color,
        )
    draw_text("L: PREVIOUS", 5, 7)
    draw_right_text("R: NEXT", 7)
    draw_line((64, 39), (64, 20), next_color(), dotted=True)
    draw_line((192, 39), (192, 20), next_color(), dotted=True)

    dpad_color = next_color()
    draw_polyline(
        [
            (57, 73),
            (69, 73),
            (69, 87),
            (83, 87),
            (83, 99),
            (69, 99),
            (69, 113),
            (57, 113),
            (57, 99),
            (43, 99),
            (43, 87),
            (57, 87),
            (57, 73),
        ],
        dpad_color,
    )
    for triangle in (
        ((59, 76), (63, 69), (67, 76), (59, 76)),
        ((59, 110), (63, 117), (67, 110), (59, 110)),
        ((46, 89), (39, 93), (46, 97), (46, 89)),
        ((80, 89), (87, 93), (80, 97), (80, 89)),
    ):
        draw_polyline(list(triangle), next_color())
    draw_ellipse(63, 93, 3, 3, next_color())

    for center_x in (107, 137):
        color = next_color()
        draw_line((center_x - 8, 106), (center_x + 8, 94), color)
        draw_line((center_x - 8, 109), (center_x + 8, 97), color)
        draw_line((center_x - 8, 106), (center_x - 8, 109), color)
        draw_line((center_x + 8, 94), (center_x + 8, 97), color)

    face_buttons = ((184, 78), (170, 94), (184, 110), (198, 94))
    for center_x, center_y in face_buttons:
        draw_ellipse(center_x, center_y, 7, 7, next_color())
        draw_ellipse(center_x, center_y, 4, 4, next_color())

    labels = (
        ((46, 93), 100, 145, 169, "LEFT: COLORS", "left"),
        ((63, 93), 106, 147, 187, "UP/DOWN: MOVE", "left"),
        ((80, 93), 112, 149, 205, "RIGHT: SCROLL", "left"),
        ((184, 78), 144, 145, 205, "X+UP: NEW SHAPE", "right"),
        ((190, 78), 150, 147, 187, "X+SELECT: INFO", "right"),
        ((191, 102), 156, 149, 169, "A/B: PLAY", "right"),
    )
    left_column_edge = 4 + len("UP/DOWN: MOVE") * 6 + 4
    routes = []
    for start, lane_x, entry_y, label_y, text, side in labels:
        if side == "left":
            label_edge = left_column_edge
        else:
            label_x = width - len(text) * 6 + 1
            label_edge = label_x - 4
        routes.append(
            (start, lane_x, entry_y, label_y, text, side, label_edge)
        )

    for start, lane_x, entry_y, _, _, _, _ in routes:
        color = next_color()
        draw_line(start, (lane_x, entry_y), color, dotted=True)

    for _, lane_x, entry_y, label_y, _, _, _ in routes:
        color = next_color()
        draw_line(
            (lane_x, entry_y),
            (lane_x, label_y),
            color,
            dotted=True,
        )

    # Cut underpassing vertical leaders at crossings to keep each route distinct.
    for route_index, (
        _, lane_x, _, label_y, _, _, label_edge
    ) in enumerate(routes):
        for other_index, (
            _, other_lane_x, entry_y, other_label_y, _, _, _
        ) in enumerate(routes):
            if route_index == other_index:
                continue
            if (
                min(lane_x, label_edge) < other_lane_x < max(lane_x, label_edge)
                and entry_y <= label_y <= other_label_y
            ):
                for gap_y in range(label_y - 1, label_y + 2):
                    plot(other_lane_x, gap_y, 0)

    for _, lane_x, _, label_y, _, _, label_edge in routes:
        color = next_color()
        draw_line((lane_x, label_y), (label_edge, label_y), color, dotted=True)

    draw_line((107, 123), (118, 139), next_color(), dotted=True)
    draw_line((137, 123), (136, 139), next_color(), dotted=True)
    draw_vertical_text("BROWSE", 118, 143)
    draw_vertical_text("PLAY/PAUSE", 136, 143)

    for _, _, _, label_y, text, side, _ in routes:
        if side == "left":
            draw_text(text, 4, label_y - 3)
        else:
            draw_right_text(text, label_y - 3)
    title_x = (width - len("PLAYER CONTROLS") * 6 + 1) // 2
    draw_text("PLAYER CONTROLS", title_x, 17)

    tiles, tilemap = make_8bpp_tilemap(bytes(pixels), width, height, max_tiles=896)
    return tiles, tilemap, bytes(512), reveal_count


def make_portal_assets() -> tuple[bytes, bytes, bytes]:
    def pixel(x: int, y: int) -> int:
        u = math.tau * x / 256
        v = math.tau * y / 128
        dx = math.sin(u)
        dy = math.sin(v)
        radius = math.sqrt(dx * dx + dy * dy)
        angle = math.atan2(dy, dx)
        twist = angle + 1.6 / (radius + 0.35)
        twist += 0.18 * math.sin(radius * 11 - angle * 3)
        warped_radius = radius
        warped_radius += 0.075 * math.sin(twist * 5 + radius * 13)
        warped_radius += 0.035 * math.sin(twist * 9 - radius * 23)
        wave = math.sin(
            warped_radius * 34
            + 1.6 * math.sin(twist * 4 + warped_radius * 7)
            + 0.65 * math.sin(twist * 9 - warped_radius * 4)
        )
        filament = math.sin(twist * 11 - warped_radius * 19)
        value = 2 + int((wave + 1) * 2)
        if filament > 0.94:
            value = 8
        if radius < 0.28 and math.sin(twist * 3 + warped_radius * 20) > 0.7:
            value = 7
        return min(value, 8)

    def encode_tile(rows: list[list[int]]) -> bytes:
        output = bytearray()
        for low_plane, high_plane in ((0, 1), (2, 3)):
            for row in rows:
                low_bits = 0
                high_bits = 0
                for x, value in enumerate(row):
                    low_bits |= ((value >> low_plane) & 1) << (7 - x)
                    high_bits |= ((value >> high_plane) & 1) << (7 - x)
                output.extend((low_bits, high_bits))
        return bytes(output)

    tile_ids: dict[bytes, int] = {}
    tiles = bytearray()
    tilemap = bytearray()
    for row in range(32):
        for column in range(32):
            cell = [
                [pixel(column * 16 + x, row * 8 + y) for x in range(16)]
                for y in range(8)
            ]
            pair = encode_tile([line[:8] for line in cell])
            pair += encode_tile([line[8:] for line in cell])
            if pair not in tile_ids:
                pair_id = len(tile_ids)
                if pair_id >= 512:
                    raise ValueError("portal artwork exceeds the Mode 5 tile-pair limit")
                tile_ids[pair] = pair_id
                tiles.extend(pair)
            else:
                pair_id = tile_ids[pair]
            entry = pair_id * 2 | 0x0400
            tilemap.extend(entry.to_bytes(2, "little"))

    color_patterns = (
        ((1.0, 1.0, 1.0), (0, -math.tau / 3, math.tau / 3)),
        ((0.12, 0.55, 1.0), (2.2, 1.1, 0.2)),
        ((0.72, 0.12, 1.0), (0.2, 1.0, -0.4)),
        ((1.0, 0.55, 0.1), (-0.1, 0.5, 1.8)),
    )
    palette = bytearray()
    for weights, offsets in color_patterns:
        for frame in range(32):
            phase = math.tau * frame / 32
            for shade in range(16):
                if shade == 0:
                    color = 0
                else:
                    brightness = 1 + shade * 6 / 15
                    channels = [
                        round(
                            brightness
                            * weight
                            * (0.5 + 0.5 * math.cos(phase + shade * 0.31 + offset))
                        )
                        for weight, offset in zip(weights, offsets)
                    ]
                    red, green, blue = channels
                    color = red | (green << 5) | (blue << 10)
                palette.extend(color.to_bytes(2, "little"))

    return bytes(tiles), bytes(tilemap), bytes(palette)


def make_portal_shape_maps(tilemap: bytes) -> bytes:
    """Create alternate portal silhouettes by warping the existing tile map."""
    if len(tilemap) != 0x800:
        raise ValueError("portal tile map must be exactly 2048 bytes")
    entries = [
        int.from_bytes(tilemap[offset : offset + 2], "little")
        for offset in range(0, len(tilemap), 2)
    ]
    output = bytearray()
    for shape in range(1, 4):
        for y in range(32):
            for x in range(32):
                if shape == 1:
                    source_x = (31 - x + y // 5) & 31
                    source_y = y
                    flips = 0x4000
                elif shape == 2:
                    source_x = (x + y // 3) & 31
                    source_y = (y + x // 7) & 31
                    flips = 0x8000 if (x + y) & 1 else 0
                else:
                    source_x = (x + round(3 * math.sin(y * math.tau / 32))) & 31
                    source_y = (y + round(2 * math.sin(x * math.tau / 32))) & 31
                    flips = 0xC000 if (x ^ y) & 1 else 0
                entry = entries[source_y * 32 + source_x] | flips
                output.extend(entry.to_bytes(2, "little"))
    return bytes(output)


def make_portal_fade_palette(palette: bytes) -> bytes:
    output = bytearray()
    for step in range(9):
        frame = palette[step * 32 : (step + 1) * 32]
        for offset in range(0, len(frame), 2):
            color = int.from_bytes(frame[offset : offset + 2], "little")
            red = color & 0x1F
            green = (color >> 5) & 0x1F
            blue = (color >> 10) & 0x1F
            faded = (
                ((red * step + 4) // 8)
                | (((green * step + 4) // 8) << 5)
                | (((blue * step + 4) // 8) << 10)
            )
            output.extend(faded.to_bytes(2, "little"))
    return bytes(output)


if __name__ == "__main__":
    raise SystemExit(main())
