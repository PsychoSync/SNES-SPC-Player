"""Foreground layout and staggered landing tracks for the Mode 7 reflections scene."""

from __future__ import annotations

from dataclasses import dataclass
import math
import struct


@dataclass(frozen=True)
class SceneObject:
    asset: str
    x: int
    y: int
    width: int
    height: int
    delay: int
    bounce: float
    shake: int

    @property
    def grid_height(self) -> int:
        return math.ceil(self.height / 16) * 16

    @property
    def grid_y(self) -> int:
        return self.y + self.height - self.grid_height

    @property
    def contact(self) -> int:
        return self.y + self.height


# Console comes first in OAM so it occludes the red die's reflection.
OBJECTS = (
    SceneObject("snes-console.png", 56, 128, 144, 69, 150, 0.45, 4),
    SceneObject("red-dice.png", 104, 41, 48, 53, 150, 0.45, 4),
    SceneObject("purple-dice.png", 26, 59, 32, 35, 30, 0.22, 2),
    SceneObject("green-dice.png", 188, 59, 32, 35, 90, 0.22, 2),
)
BLOCK = 16
SHAKE_FRAMES = 12


def block_name(index: int) -> int:
    bank, local = divmod(index, 64)
    pair, slot = divmod(local, 8)
    return bank * 256 + pair * 32 + slot * 2


def motion(obj: SceneObject) -> tuple[list[int], list[bool], list[tuple[int, int]]]:
    if obj == OBJECTS[1]:
        # Different travel distances, but the final pair lands and bounces together.
        tops, landed, shake = motion(OBJECTS[0])
        scale = obj.contact / OBJECTS[0].contact
        return [round(y * scale) for y in tops], landed, shake
    tops, landed, impacts = [], [], []
    top, speed, settled = float(-obj.grid_height), 0.0, False
    while True:
        frame = len(tops)
        if frame > obj.delay and not settled:
            speed += 0.9
            top += speed
            if top >= obj.grid_y:
                top = float(obj.grid_y)
                impacts.append(frame)
                speed = -speed * obj.bounce
                if abs(speed) < 1:
                    speed, settled = 0.0, True
        tops.append(round(top) - obj.grid_y)
        landed.append(bool(impacts))
        if settled and frame >= impacts[-1] + SHAKE_FRAMES:
            break
    shake = [(0, 0)] * len(tops)
    for number, frame in enumerate(impacts):
        amplitude = obj.shake * 0.55 ** number
        for k in range(min(SHAKE_FRAMES, len(tops) - frame)):
            fade = 1 - k / SHAKE_FRAMES
            dx = round(amplitude * 0.5 * fade * (-1 if k % 2 == 0 else 1))
            dy = round(amplitude * fade * (1 if k % 2 == 0 else -1))
            old = shake[frame + k]
            shake[frame + k] = old[0] + dx, old[1] + dy
    return tops, landed, shake


def tracks() -> bytes:
    all_tracks = [motion(obj) for obj in OBJECTS]
    data = bytearray()
    frame_count = max(len(t[0]) for t in all_tracks)
    for frame in range(frame_count):
        offsets, mask, shakes = [], 0, []
        for i, (tops, landed, shake) in enumerate(all_tracks):
            f = min(frame, len(tops) - 1)
            offsets.append(tops[f])
            mask |= int(landed[f]) << i
            shakes.append(shake[f])
        # The console and red die are one impact group, not two added shakes.
        pair = max(shakes[:2], key=lambda v: abs(v[0]) + abs(v[1]))
        dx = pair[0] + sum(s[0] for s in shakes[2:])
        dy = pair[1] + sum(s[1] for s in shakes[2:])
        active = sum(1 << i for i, obj in enumerate(OBJECTS) if frame > obj.delay)
        data.extend(struct.pack("<6hHH", *offsets, dx, dy, mask, active))
    return bytes(data)


def frame_entries(templates: bytes, track: bytes) -> list[tuple[int, int, int, int]]:
    """Reference for the assembly composer; all foreground sprites are 16x16."""
    dx, dy = struct.unpack_from("<hh", track, 8)
    landed = int.from_bytes(track[12:14], "little")
    entries = []
    for start in range(0, len(templates), 8):
        x, y, tile, attr, offset, mask, active, _ = templates[start:start + 8]
        delta = struct.unpack_from("<h", track, offset)[0] if offset != 0xFF else 0
        if mask:
            delta = -delta
        yy = y + delta + dy
        hidden = (mask and not landed & mask) or (
            active and not int.from_bytes(track[14:16], "little") & active
        )
        y_out = 224 if hidden or yy < -15 or yy >= 224 else yy & 255
        entries.append(((x + dx) & 255, y_out, tile, attr))
    return entries


def build_art(directory, encode_tile, encode_word) -> dict[str, bytes]:
    from PIL import Image

    tile_data = bytearray(512 * 32)
    palettes, tops, reflections = [], [], []
    block_index = 0

    def write_block(index, pixels):
        base = block_name(index)
        if base + 17 >= 512:
            raise ValueError("scene art exceeds the 512 OBJ tile names")
        for ty in range(2):
            for tx in range(2):
                name = base + ty * 16 + tx
                rows = [row[tx * 8:tx * 8 + 8] for row in pixels[ty * 8:ty * 8 + 8]]
                tile_data[name * 32:(name + 1) * 32] = encode_tile(rows)

    for group, obj in enumerate(OBJECTS):
        image = Image.open(directory / obj.asset).convert("RGBA")
        if image.size != (obj.width, obj.height):
            raise ValueError(f"{obj.asset}: expected {obj.width}x{obj.height}, got {image.size}")
        opaque = [p[:3] for p in image.get_flattened_data() if p[3] >= 128]
        strip = Image.new("RGB", (len(opaque), 1))
        strip.putdata(opaque)
        count = 15
        quantized = strip.quantize(colors=count, method=Image.Quantize.MEDIANCUT)
        raw = quantized.getpalette()
        colors = [tuple(raw[k * 3:k * 3 + 3]) for k in range(count)]
        palettes.append(b"\x00\x00" + b"".join(encode_word(c) for c in colors))
        mapping = {
            rgb: 1 + min(range(count), key=lambda k: sum((a - b) ** 2 for a, b in zip(rgb, colors[k])))
            for rgb in set(opaque)
        }
        pixels = [[0] * obj.width for _ in range(obj.grid_height)]
        for y in range(obj.height):
            for x in range(obj.width):
                r, g, b, a = image.getpixel((x, y))
                if a >= 128:
                    pixels[y + obj.grid_height - obj.height][x] = mapping[r, g, b]
        for row in range(obj.grid_height // BLOCK):
            for col in range(obj.width // BLOCK):
                block = [p[col * BLOCK:(col + 1) * BLOCK]
                         for p in pixels[row * BLOCK:(row + 1) * BLOCK]]
                if not any(any(p) for p in block):
                    continue
                write_block(block_index, block)
                name = block_name(block_index)
                attr = 0x30 | (group << 1) | (name >> 8)
                x, y = obj.x + col * BLOCK, obj.grid_y + row * BLOCK
                tops.append(bytes((x, y, name & 255, attr, group * 2, 0, 1 << group, 0)))
                ry = obj.contact + obj.grid_height - (row + 1) * BLOCK
                if ry < 224:
                    reflections.append(bytes((x, ry, name & 255, attr | 0x88,
                                              group * 2, 1 << group, 0, 0)))
                block_index += 1

    templates = b"".join(tops + reflections)
    if len(templates) // 8 > 128:
        raise ValueError("scene exceeds 128 OAM entries")
    result = {
        "obj_tiles": bytes(tile_data),
        "pal_obj": b"".join(palettes * 2),
        "obj_templates": templates,
        "obj_tracks": tracks(),
        "oam_init": bytes((0, 224, 0, 0)) * 128 + bytes(32),
    }
    for f in range(len(result["obj_tracks"]) // 16):
        entries = frame_entries(templates, result["obj_tracks"][f * 16:(f + 1) * 16])
        for line in range(224):
            visible = sum(((line - y) & 255) < 16 for _, y, _, _ in entries)
            if visible > 17:
                raise ValueError(f"sprite scanline overflow at frame {f}, line {line}: {visible * 2} tiles")
    return result
