#!/usr/bin/env python3
"""Build the 4096x4096 Mode 7 world: a generated landscape with the badge from the artwork.

The landscape is made here from original tiles: five biomes (sea, sand, grass, forest, rock), each
with six texture variants, so 30 tiles. Biome and variant change slowly across the world, so long
runs of the same tile id compress well. The badge is cut from the source picture at its centre and
quantised to its own colours. It is stored as cells of its own, trained into the remaining tile slots.

The world is 512x512 cells of 8x8 pixels. Each cell stores one tile id, one byte per cell.

Output (in the given directory):
  palette.bin  256 colours, RGB555, little endian (1..15 landscape, 16..55 badge)
  tiles.bin    255 tiles, 64 palette indices each (0..29 landscape, 30..254 badge)
  cells.bin    512x512 cell ids, row major (index = cy * 512 + cx)
  preview.png  the reconstruction at 2048 pixels, for checking
"""

import argparse
import os

import numpy as np
from PIL import Image

WORLD = 4096
CELLS = WORLD // 8
TILES = 255
BIOMES = 5
VARIANTS = 6
LAND_TILES = BIOMES * VARIANTS
BADGE_TILES = TILES - LAND_TILES
BADGE_COLOURS = 40
BADGE_CENTRE = (2064, 2036)
BADGE_RADIUS = (760, 730)
KMEANS_ITERATIONS = 12
TRAIN_SAMPLE = 32768

# Original colours for each biome, dark to light. Not taken from any existing game.
BIOME_COLOURS = [
    [(30, 70, 140), (40, 95, 170), (70, 130, 200)],
    [(180, 150, 85), (200, 170, 100), (220, 195, 130)],
    [(35, 95, 40), (50, 120, 50), (70, 145, 65)],
    [(15, 50, 25), (20, 70, 30), (30, 90, 40)],
    [(95, 88, 80), (120, 110, 100), (150, 140, 128)],
]
BIOME_SHARE = [0.22, 0.13, 0.25, 0.22, 0.18]


def periodic_noise(rng: np.random.Generator, lattice: int) -> np.ndarray:
    """Smooth value noise over the world, wrapping at the edges, as a CELLS x CELLS array."""
    g = rng.random((lattice, lattice))
    t = (np.arange(CELLS) + 0.5) * lattice / CELLS
    i0 = np.floor(t).astype(int) % lattice
    i1 = (i0 + 1) % lattice
    f = t - np.floor(t)
    f = f * f * (3 - 2 * f)
    fx = f[None, :]
    fy = f[:, None]
    top = g[i0][:, i0] * (1 - fx) + g[i0][:, i1] * fx
    bottom = g[i1][:, i0] * (1 - fx) + g[i1][:, i1] * fx
    return top * (1 - fy) + bottom * fy


def landscape(rng: np.random.Generator):
    """Returns the landscape tiles (30, 64) palette indices and the cell tile ids (CELLS, CELLS)."""
    height = 0.5 * periodic_noise(rng, 8) + 0.3 * periodic_noise(rng, 16) + 0.2 * periodic_noise(rng, 32)
    cuts = np.quantile(height, np.cumsum(BIOME_SHARE)[:-1])
    biome = np.searchsorted(cuts, height)

    v = periodic_noise(rng, 24)
    v_cuts = np.quantile(v, np.arange(1, VARIANTS) / VARIANTS)
    variant = np.searchsorted(v_cuts, v)

    texture = rng.integers(0, 3, size=(BIOMES, VARIANTS, 8, 8))
    tiles = np.zeros((LAND_TILES, 64), dtype=np.uint8)
    for b in range(BIOMES):
        for k in range(VARIANTS):
            tiles[b * VARIANTS + k] = (1 + b * 3 + texture[b, k]).reshape(64)
    cell_ids = (biome * VARIANTS + variant).astype(np.uint8)
    return tiles, cell_ids


def palette_rgb8() -> np.ndarray:
    """The 256-entry RGB palette: 1..15 landscape. The badge colours are filled in later."""
    pal = np.zeros((256, 3), dtype=np.uint8)
    for b, colours in enumerate(BIOME_COLOURS):
        for k, c in enumerate(colours):
            pal[1 + b * 3 + k] = c
    return pal


def rgb555(rgb: np.ndarray) -> np.ndarray:
    r, g, b = (rgb[..., i].astype(np.uint16) >> 3 for i in range(3))
    return (r | (g << 5) | (b << 10)).astype("<u2")


def nearest(points: np.ndarray, centres: np.ndarray, chunk: int = 16384) -> np.ndarray:
    """Index of the nearest centre for every point (squared Euclidean distance)."""
    c2 = (centres * centres).sum(1)
    out = np.empty(len(points), dtype=np.int32)
    for start in range(0, len(points), chunk):
        p = points[start:start + chunk]
        d = c2[None, :] - 2.0 * (p @ centres.T)
        out[start:start + chunk] = d.argmin(1)
    return out


def train_codebook(features: np.ndarray, count: int, rng: np.random.Generator) -> np.ndarray:
    sample = features[rng.choice(len(features), min(TRAIN_SAMPLE, len(features)), replace=False)]
    centres = sample[rng.choice(len(sample), count, replace=False)].copy()
    for step in range(KMEANS_ITERATIONS):
        assign = nearest(sample, centres)
        counts = np.bincount(assign, minlength=count).astype(np.float32)
        sums = np.zeros_like(centres)
        np.add.at(sums, assign, sample)
        used = counts > 0
        centres[used] = sums[used] / counts[used, None]
        if (~used).any():
            centres[~used] = sample[rng.choice(len(sample), int((~used).sum()), replace=False)]
        print(f"  badge k-means step {step + 1}/{KMEANS_ITERATIONS}: {int(used.sum())} tiles in use")
    return centres


def badge_pixel_mask(badge: np.ndarray) -> np.ndarray:
    """Pixel mask of the badge cells, WORLD x WORLD."""
    return np.repeat(np.repeat(badge, 8, axis=0), 8, axis=1)


def convert(source: str, out_dir: str, seed: int) -> None:
    os.makedirs(out_dir, exist_ok=True)
    rng = np.random.default_rng(seed)
    original = Image.open(source).convert("RGB")
    if original.size != (WORLD, WORLD):
        raise ValueError(f"the badge artwork must be {WORLD}x{WORLD} ({original.size[0]}x{original.size[1]} given)")

    land_tiles, cells = landscape(rng)
    pal8 = palette_rgb8()

    xs = np.arange(WORLD, dtype=np.float32)
    dx = (xs - BADGE_CENTRE[0]) / BADGE_RADIUS[0]
    dy = (xs - BADGE_CENTRE[1]) / BADGE_RADIUS[1]
    inside = (dy[:, None] ** 2 + dx[None, :] ** 2) <= 1.0
    badge = inside.reshape(CELLS, 8, CELLS, 8).all(axis=(1, 3))
    by, bx = np.nonzero(badge)
    y0, y1, x0, x1 = by.min() * 8, (by.max() + 1) * 8, bx.min() * 8, (bx.max() + 1) * 8

    crop = original.crop((x0, y0, x1, y1))
    quant = crop.quantize(colors=BADGE_COLOURS, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    bpal = np.array(quant.getpalette()[: 3 * BADGE_COLOURS], dtype=np.uint8).reshape(-1, 3)
    qidx = np.zeros((WORLD, WORLD), dtype=np.uint8)
    qidx[y0:y1, x0:x1] = np.asarray(quant, dtype=np.uint8)
    blocks = qidx.reshape(CELLS, 8, CELLS, 8).transpose(0, 2, 1, 3).reshape(CELLS, CELLS, 64)
    bfeat = bpal.astype(np.float32)[blocks[badge]].reshape(-1, 192)
    print(f"badge: {int(badge.sum())} cells, {len(bpal)} colours")

    centres = train_codebook(bfeat, BADGE_TILES, rng)
    kid = nearest(bfeat, centres).astype(np.uint8)
    cells[badge] = LAND_TILES + kid

    pix = centres.reshape(BADGE_TILES, 64, 3)
    d = ((pix[:, :, None, :] - bpal[None, None, :, :].astype(np.float32)) ** 2).sum(-1)
    badge_tiles = (d.argmin(-1) + 16).astype(np.uint8)
    tiles = np.concatenate([land_tiles, badge_tiles])
    pal8[16 : 16 + len(bpal)] = bpal

    palette_out = np.zeros(256, dtype="<u2")
    palette_out[1:56] = rgb555(pal8[1:56])
    with open(os.path.join(out_dir, "palette.bin"), "wb") as f:
        f.write(palette_out.tobytes())
    with open(os.path.join(out_dir, "tiles.bin"), "wb") as f:
        f.write(tiles.tobytes())
    with open(os.path.join(out_dir, "cells.bin"), "wb") as f:
        f.write(cells.tobytes())

    index = tiles[cells.astype(np.int32)].reshape(CELLS, CELLS, 8, 8).transpose(0, 2, 1, 3).reshape(WORLD, WORLD)
    recon = pal8[index]
    mask = badge_pixel_mask(badge)
    error = np.abs(recon[mask].astype(np.int32) - np.asarray(original, dtype=np.int32)[mask])
    print(f"badge mean abs error per channel: {error.mean():.2f}")
    Image.fromarray(recon).resize((2048, 2048), Image.Resampling.BOX).save(os.path.join(out_dir, "preview.png"))
    total = sum(os.path.getsize(os.path.join(out_dir, n)) for n in ("palette.bin", "tiles.bin", "cells.bin"))
    print(f"map data: {total} bytes ({CELLS * CELLS} bytes of cells)")


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("source", help="4096x4096 artwork that holds the badge")
    parser.add_argument("--out", default="build/map", help="output folder")
    parser.add_argument("--seed", type=int, default=1)
    args = parser.parse_args(argv)
    convert(args.source, args.out, args.seed)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
