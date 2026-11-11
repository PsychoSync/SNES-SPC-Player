#!/usr/bin/env python3
"""Convert the supplied seal image into indexed SNES Mode 3 splash assets."""

from __future__ import annotations

from collections import deque
from pathlib import Path

from PIL import Image, ImageDraw

from tools.build_rom import make_font


def _find_seal(image: Image.Image) -> tuple[Image.Image, Image.Image]:
    rgb = image.convert("RGB")
    pixels = rgb.load()
    width, height = rgb.size
    seed = None
    for y in range(height // 4, (height * 3) // 4):
        for x in range(width // 3, (width * 2) // 3):
            red, green, blue = pixels[x, y]
            if red > 100 and red > green * 1.4 and red > blue * 1.2:
                seed = (x, y)
                break
        if seed is not None:
            break
    if seed is None:
        raise ValueError("could not find the red seal to seed background removal")

    threshold_squared = 18 * 18
    background = pixels[0, 0]
    state = bytearray(width * height)
    queue = deque((seed[1] * width + seed[0],))
    state[queue[0]] = 1
    points = []

    while queue:
        index = queue.popleft()
        x = index % width
        y = index // width
        points.append((x, y))
        for neighbor in (index - 1, index + 1, index - width, index + width):
            if neighbor < 0 or neighbor >= width * height or state[neighbor]:
                continue
            nx = neighbor % width
            ny = neighbor // width
            if abs(nx - x) + abs(ny - y) != 1:
                continue
            pixel = pixels[nx, ny]
            distance_squared = sum(
                (pixel[channel] - background[channel]) ** 2 for channel in range(3)
            )
            if distance_squared > threshold_squared:
                state[neighbor] = 1
                queue.append(neighbor)
            else:
                state[neighbor] = 2

    left = min(x for x, _ in points)
    top = min(y for _, y in points)
    right = max(x for x, _ in points) + 1
    bottom = max(y for _, y in points) + 1
    crop = rgb.crop((left, top, right, bottom))
    mask = Image.new("L", crop.size)
    mask_pixels = mask.load()
    for x, y in points:
        color = pixels[x, y]
        distance = sum(
            (color[channel] - background[channel]) ** 2 for channel in range(3)
        ) ** 0.5
        alpha = round(max(0, min(255, (distance - 14) * 255 / 20)))
        mask_pixels[x - left, y - top] = alpha
    return crop, mask


def _font_rows(character: str, font: bytes) -> tuple[int, ...]:
    offset = (ord(character) - 0x20) * 16
    return tuple(font[offset + row * 2] >> 2 for row in range(7))


def convert(
    source: Path, output_dir: Path, preview_path: Path
) -> tuple[int, tuple[int, int]]:
    image = Image.open(source).convert("RGB")
    logo, alpha = _find_seal(image)

    max_logo_size = 160
    scale = min(max_logo_size / logo.width, max_logo_size / logo.height)
    logo_size = (
        max(1, round(logo.width * scale)),
        max(1, round(logo.height * scale)),
    )
    logo = logo.resize(logo_size, Image.Resampling.NEAREST)
    alpha = alpha.resize(logo_size, Image.Resampling.NEAREST)

    canvas_size = (256, 224)
    canvas = Image.new("RGB", canvas_size, (0, 0, 0))
    visible = Image.new("L", canvas_size, 0)
    draw = ImageDraw.Draw(canvas)
    visible_draw = ImageDraw.Draw(visible)

    title = "SNES SPC PLAYER"
    title_scale = 2
    title_width = (len(title) * 6 - 1) * title_scale
    title_x = (canvas_size[0] - title_width) // 2
    title_y = 13
    font = make_font()
    for character_index, character in enumerate(title):
        for row_index, row in enumerate(_font_rows(character, font)):
            for column_index in range(5):
                if row & (1 << (4 - column_index)):
                    x = title_x + (character_index * 6 + column_index) * title_scale
                    y = title_y + row_index * title_scale
                    bounds = (x, y, x + title_scale - 1, y + title_scale - 1)
                    draw.rectangle(bounds, fill=(226, 221, 202))
                    visible_draw.rectangle(bounds, fill=255)

    logo_x = (canvas_size[0] - logo.width) // 2
    logo_y = 48
    canvas.paste(logo, (logo_x, logo_y))
    visible.paste(alpha, (logo_x, logo_y))

    indexed = canvas.quantize(
        colors=255,
        method=Image.Quantize.MEDIANCUT,
        dither=Image.Dither.FLOYDSTEINBERG,
    )
    palette = indexed.getpalette()[: 255 * 3]
    if len(palette) < 255 * 3:
        palette.extend([0] * (255 * 3 - len(palette)))
    palette_bytes = bytearray()
    for index in range(256):
        if index == 0:
            palette_bytes.extend((0, 0))
            continue
        red, green, blue = palette[(index - 1) * 3 : index * 3]
        color = (
            round(red * 31 / 255)
            | (round(green * 31 / 255) << 5)
            | (round(blue * 31 / 255) << 10)
        )
        palette_bytes.extend(color.to_bytes(2, "little"))

    indices = indexed.tobytes()
    mask_bytes = visible.tobytes()
    pixel_indices = bytes(
        index + 1 if alpha_value else 0
        for index, alpha_value in zip(indices, mask_bytes)
    )

    tiles = bytearray(64)
    tilemap = bytearray()
    tile_number = 1
    for tile_y in range(0, canvas_size[1], 8):
        for tile_x in range(0, canvas_size[0], 8):
            tile_pixels = [
                pixel_indices[(tile_y + row) * canvas_size[0] + tile_x + column]
                for row in range(8)
                for column in range(8)
            ]
            if any(
                mask_bytes[(tile_y + row) * canvas_size[0] + tile_x + column]
                for row in range(8)
                for column in range(8)
            ):
                tilemap.extend(tile_number.to_bytes(2, "little"))
                for plane_pair in range(4):
                    for row in range(8):
                        for plane in (plane_pair * 2, plane_pair * 2 + 1):
                            value = 0
                            for column in range(8):
                                color_index = tile_pixels[row * 8 + column]
                                value |= ((color_index >> plane) & 1) << (7 - column)
                            tiles.append(value)
                tile_number += 1
            else:
                tilemap.extend((0).to_bytes(2, "little"))

    tilemap.extend(bytes(0x800 - len(tilemap)))
    output_dir.mkdir(parents=True, exist_ok=True)
    (output_dir / "splash_logo_tiles.bin").write_bytes(tiles)
    (output_dir / "splash_logo_map.bin").write_bytes(tilemap)
    (output_dir / "splash_logo_palette.bin").write_bytes(palette_bytes)
    preview = Image.new("RGBA", canvas_size, (0, 0, 0, 255))
    preview_data = []
    palette_rgb = [(0, 0, 0)] + [
        tuple(palette[index * 3 : index * 3 + 3]) for index in range(255)
    ]
    for index, alpha_value in zip(pixel_indices, mask_bytes):
        preview_data.append((*palette_rgb[index], alpha_value))
    preview.putdata(preview_data)
    preview_path.parent.mkdir(parents=True, exist_ok=True)
    preview.save(preview_path)

    return len(tiles) // 64, logo_size


def main() -> int:
    root = Path(__file__).resolve().parents[1]
    tiles, logo_size = convert(
        root / "assets" / "splash_logo_source.jpg",
        root / "assets",
        root / "build" / "splash_logo_preview.png",
    )
    if tiles > 448:
        raise ValueError(f"splash needs {tiles} tiles; Mode 3 layout supports 448")
    print(f"Generated splash assets: {tiles} tiles; logo scaled to {logo_size[0]}x{logo_size[1]}.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
