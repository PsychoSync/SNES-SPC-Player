#!/usr/bin/env python3
"""Build the standalone Mode 5 runner and its background-layer artwork."""

from __future__ import annotations

import hashlib
import json
import shutil
import struct
import subprocess
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"
SHEET = ROOT / "assets/upstream/100-offline-sprite.png"
WIDTH, HEIGHT = 448, 80
FRAME_BYTES = WIDTH * HEIGHT // 8
ROM_SIZE = 0x80000

# These are original, small bitmap letters for the standalone controls/status.
FONT = {
    " ": ("000",) * 5,
    "A": ("010", "101", "111", "101", "101"),
    "B": ("110", "101", "110", "101", "110"),
    "C": ("111", "100", "100", "100", "111"),
    "D": ("110", "101", "101", "101", "110"),
    "E": ("111", "100", "110", "100", "111"),
    "G": ("111", "100", "101", "101", "111"),
    "I": ("111", "010", "010", "010", "111"),
    "J": ("001", "001", "001", "101", "010"),
    "K": ("101", "101", "110", "101", "101"),
    "M": ("101", "111", "111", "101", "101"),
    "N": ("101", "111", "111", "111", "101"),
    "O": ("010", "101", "101", "101", "010"),
    "P": ("110", "101", "110", "100", "100"),
    "R": ("110", "101", "110", "101", "101"),
    "S": ("111", "100", "111", "001", "111"),
    "T": ("111", "010", "010", "010", "010"),
    "U": ("101", "101", "101", "101", "111"),
    "W": ("101", "101", "111", "111", "101"),
    "/": ("001", "001", "010", "100", "100"),
}


def text_mask(text: str) -> Image.Image:
    image = Image.new("1", (len(text) * 8 - 2, 5))
    for i, char in enumerate(text):
        for y, row in enumerate(FONT[char]):
            for x, bit in enumerate(row):
                if bit == "1":
                    image.putpixel((i * 8 + x * 2, y), 1)
                    image.putpixel((i * 8 + x * 2 + 1, y), 1)
    return image


def sheet_mask(sheet: Image.Image, box: tuple[int, int, int, int],
               size: tuple[int, int], *, preserve_lines: bool = False) -> Image.Image:
    crop = sheet.crop(box).convert("RGBA")
    mask = Image.new("1", crop.size)
    pixels = crop.load()
    mask.putdata([int(pixels[x, y][3] >= 128 and max(pixels[x, y][:3]) < 240)
                  for y in range(crop.height) for x in range(crop.width)])
    if preserve_lines:
        return mask.convert("L").resize(size, Image.Resampling.BOX).point(
            lambda value: 255 if value else 0, mode="1")
    return mask.resize(size, Image.Resampling.NEAREST)


def make_masks(sheet: Image.Image) -> dict[str, Image.Image]:
    masks = {}
    for name, offset in (("IDLE", 0), ("RUN1", 88), ("RUN2", 132), ("CRASH", 220)):
        masks[name] = sheet_mask(sheet, (848 + offset, 2, 892 + offset, 49), (48, 24))
    for i, offset in enumerate((264, 323)):
        masks[f"DUCK{i + 1}"] = sheet_mask(
            sheet, (848 + offset, 24, 907 + offset, 49), (64, 13))
    masks["SMALL"] = sheet_mask(sheet, (228, 2, 245, 37), (18, 18))
    masks["LARGE"] = sheet_mask(sheet, (332, 2, 357, 52), (26, 25))
    for i in range(2):
        masks[f"BIRD{i + 1}"] = sheet_mask(
            sheet, (134 + 46 * i, 2, 180 + 46 * i, 42), (48, 20))
    masks["CLOUD"] = sheet_mask(sheet, (86, 2, 132, 16), (48, 7), preserve_lines=True)
    for i in range(10):
        masks[f"DIGIT{i}"] = sheet_mask(
            sheet, (655 + i * 10, 2, 665 + i * 10, 15), (10, 7))
    masks["OVER"] = sheet_mask(sheet, (655, 15, 846, 26), (192, 6))
    masks["RESTART"] = sheet_mask(sheet, (2, 2, 38, 34), (32, 16))
    masks["PROMPT"] = text_mask("PRESS B TO RUN")
    masks["PAUSED"] = text_mask("START TO RUN")
    masks["HI"] = sheet_mask(sheet, (755, 2, 775, 15), (20, 7))
    masks["HELP"] = text_mask("A/B/UP JUMP   DOWN DUCK")
    return masks


def shifted_tiles(mask: Image.Image, sx: int, sy: int) -> tuple[bytes, int, int]:
    cols = (mask.width + sx + 7) // 8
    rows = (mask.height + sy + 7) // 8
    padded = Image.new("1", (cols * 8, rows * 8))
    padded.paste(mask, (sx, sy))
    pixels = padded.load()
    data = bytes(sum(int(bool(pixels[tx * 8 + x, ty * 8 + y])) << (7 - x)
                     for x in range(8))
                 for ty in range(rows) for tx in range(cols) for y in range(8))
    return data, cols, rows


def encode_4bpp(mask: Image.Image) -> bytes:
    plane0, _, _ = shifted_tiles(mask, 0, 0)
    result = bytearray()
    for start in range(0, len(plane0), 8):
        for value in plane0[start:start + 8]:
            result.extend((value, 0))
        result.extend(bytes(16))
    return bytes(result)


def build_assets() -> tuple[bytes, dict]:
    sheet = Image.open(SHEET)
    masks = make_masks(sheet)
    blob = bytearray()
    table = bytearray()
    for mask in masks.values():
        for sy in range(8):
            for sx in range(8):
                data, cols, rows = shifted_tiles(mask, sx, sy)
                address = 0x10000 + len(blob)
                if (address & 0xFFFF) + len(data) > 0x10000:
                    blob.extend(bytes(0x10000 - (address & 0xFFFF)))
                    address = 0x10000 + len(blob)
                table.extend(struct.pack("<IHH", 0xC00000 + address, cols * 8, rows))
                blob.extend(data)
    (BUILD / "actor_table.bin").write_bytes(table)

    ground = Image.new("1", (512, 224))
    horizon = sheet_mask(sheet, (2, 54, 602, 66), (512, 6), preserve_lines=True)
    ground.paste(horizon, (0, 140))
    pairs: dict[bytes, int] = {}
    ground_map = []
    for ty in range(32):
        for tx in range(32):
            cell = ground.crop((tx * 16, ty * 8, tx * 16 + 16, ty * 8 + 8))
            pair = (encode_4bpp(cell.crop((0, 0, 8, 8))) +
                    encode_4bpp(cell.crop((8, 0, 16, 8))))
            index = pairs.setdefault(pair, len(pairs) * 2)
            ground_map.append(index)
    (BUILD / "ground_tiles.bin").write_bytes(b"".join(pairs))
    (BUILD / "ground_map.bin").write_bytes(struct.pack("<1024H", *ground_map))

    actor_map = [560] * 1024
    border = Image.new("1", (512, 224))
    border.paste(1, (30, 71, 482, 72))
    border.paste(1, (30, 152, 482, 153))
    border.paste(1, (30, 72, 32, 152))
    border.paste(1, (480, 72, 482, 152))
    static_pairs = {bytes(32): 560}
    for row in range(32):
        for col in range(32):
            cell = border.crop((col * 16, row * 8, col * 16 + 16, row * 8 + 8))
            plane0, _, _ = shifted_tiles(cell, 0, 0)
            pair = bytes(byte for value in plane0 for byte in (value, 0))
            actor_map[row * 32 + col] = static_pairs.setdefault(
                pair, 560 + len(static_pairs) * 2)
    (BUILD / "actor_static.bin").write_bytes(b"".join(static_pairs))
    for row in range(10):
        for col in range(28):
            actor_map[(row + 9) * 32 + col + 2] = row * 56 + col * 2
    (BUILD / "actor_map.bin").write_bytes(struct.pack("<1024H", *actor_map))
    include = [f"IMG_{name} = {i}" for i, name in enumerate(masks)]
    include += [
        "actor_table: .binary \"actor_table.bin\"",
        "ground_tiles: .binary \"ground_tiles.bin\"",
        "ground_tiles_end:",
        "ground_map: .binary \"ground_map.bin\"",
        "actor_map: .binary \"actor_map.bin\"",
        "actor_static: .binary \"actor_static.bin\"",
        "actor_static_end:",
    ]
    (BUILD / "assets.inc").write_text("\n".join(include) + "\n")
    preview = Image.new("RGB", (448, 80))
    preview.paste((173, 173, 173), (0, 68), horizon.crop((32, 0, 480, 6)))
    for name, xy in (("RUN1", (40, 46)), ("SMALL", (180, 52)),
                     ("LARGE", (290, 45)), ("BIRD1", (365, 25)),
                     ("CLOUD", (230, 15)), ("PROMPT", (172, 20))):
        preview.paste((173, 173, 173), xy, masks[name])
    preview.save(BUILD / "assets-preview.png")
    manifest = {
        "screen": [512, 224], "playfield": [32, 72, WIDTH, HEIGHT],
        "border": [30, 71, 452, 82],
        "mode": 5, "interlace": False, "mapping": "HiROM",
        "hardware_cells": [28, 10], "pattern_columns": 56,
        "frame_dma_bytes": FRAME_BYTES, "plane0_only": True,
        "upstream_commit": "5455bfa408ec6b707c7300ff194b7390733a766d",
        "sheet_sha256": hashlib.sha256(SHEET.read_bytes()).hexdigest(),
        "assets": {name: list(mask.size) for name, mask in masks.items()},
    }
    return bytes(blob), manifest


def build() -> Path:
    BUILD.mkdir(exist_ok=True)
    assets, manifest = build_assets()
    subprocess.run(["64tass", "-b", "--nostart", "--long-branch",
                    "--labels=" + str(BUILD / "labels.txt"),
                    "-o", str(BUILD / "code.bin"), str(ROOT / "asm/main.s")],
                   check=True)
    code = (BUILD / "code.bin").read_bytes()
    if len(code) != 0x8000 or 0x10000 + len(assets) > ROM_SIZE:
        raise ValueError("Code or artwork exceeds the cartridge layout")
    rom = bytearray([0xFF]) * ROM_SIZE
    rom[0x8000:0x10000] = code
    rom[0x10000:0x10000 + len(assets)] = assets
    rom[0xFFDC:0xFFE0] = bytes(4)
    checksum = (sum(rom) + 0x1FE) & 0xFFFF
    struct.pack_into("<HH", rom, 0xFFDC, checksum ^ 0xFFFF, checksum)
    out = BUILD / "TRexRunner_HiROM.sfc"
    out.write_bytes(rom)
    (BUILD / "assets.json").write_text(json.dumps(manifest, indent=2) + "\n")
    for name in ("LICENSE", "LICENSE.chromium"):
        shutil.copy2(ROOT / "assets/upstream" / name, BUILD / name)
    print(f"{out}: {len(rom)} bytes, 512x224, playfield 448x80, HiROM")
    return out


if __name__ == "__main__":
    build()
