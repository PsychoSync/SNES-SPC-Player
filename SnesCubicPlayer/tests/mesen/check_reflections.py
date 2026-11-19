"""Check captured scene composition against the ROM's actual quantized OBJ tiles."""

import argparse
from pathlib import Path
import sys

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import gfx_scene as gs
import scene_objects as so


def rgb(word):
    return tuple(round(((word >> shift) & 31) * 255 / 31) for shift in (0, 5, 10))


def check(log, output):
    payload, offsets = gs.load_payload()
    captures, maps = {}, {}
    passed = False
    output.mkdir(parents=True, exist_ok=True)
    with log.open() as stream:
        for line in stream:
            if line.startswith("REFLECTIONS_FAIL"):
                raise AssertionError(line.strip())
            passed |= line.strip() == "REFLECTIONS_PASS"
            if line.startswith("REFLECTIONS_CAPTURE "):
                header, png = line.strip().split(" png=")
                label = header.split()[1]
                fields = dict(field.split("=", 1) for field in header.split()[2:])
                maps[label] = bytes.fromhex(fields["map"])
                path = output / f"{label}.png"
                path.write_bytes(bytes.fromhex(png))
                captures[label] = Image.open(path).convert("RGB")
    if not passed:
        raise AssertionError("scene integration test did not pass")
    stable = {"age290", "age410", "age1100", "bottom", "browsed", "selected_middle", "playing", "switched"}
    if not stable | {"age20", "age60", "age120", "age185"} <= captures.keys():
        raise AssertionError("missing intro/browser captures")
    final = captures["age290"]
    if final.size != (256, 224):
        raise AssertionError(f"unexpected scene size {final.size}")
    templates = payload[offsets["obj_templates"]:
                        offsets["obj_templates"] + offsets["count_objects"] * 8]
    track = payload[offsets["obj_tracks"] + (offsets["count_frames"] - 1) * 16:
                    offsets["obj_tracks"] + offsets["count_frames"] * 16]
    entries = so.frame_entries(templates, track)
    colors = [rgb(int.from_bytes(payload[offsets["pal_obj"] + i * 2:
                                        offsets["pal_obj"] + i * 2 + 2], "little"))
              for i in range(128)]
    expected = {}
    for x, y, tile, attr in entries:
        if attr & 0x80 or y >= 224:
            continue
        base = tile + ((attr & 1) << 8)
        pal = (attr >> 1) & 7
        for py in range(16):
            for px in range(16):
                name = base + (py // 8) * 16 + px // 8
                start = offsets["obj_tiles"] + name * 32 + (py % 8) * 2
                bit = 7 - px % 8
                index = sum(((payload[start + byte] >> bit) & 1) << plane
                            for plane, byte in enumerate((0, 1, 16, 17)))
                if index and 0 <= x + px < 256 and 0 <= y + py < 224:
                    expected.setdefault((x + px, y + py), colors[pal * 16 + index])
    errors = [(p, color, final.getpixel(p)) for p, color in expected.items()
              if max(abs(a - b) for a, b in zip(color, final.getpixel(p))) > 1]
    if errors:
        raise AssertionError(f"foreground mismatch: {len(errors)} pixels; first {errors[:3]}")
    font = payload[offsets["text_font"]:offsets["text_font"] + 8192]
    text_pixels = 0
    for label in stable:
        image, tilemap = captures[label], maps[label]
        counts = [0, 0, 0]
        for y in range(64):
            colors = [(0, 0, 0)] + [
                rgb(int.from_bytes(payload[offsets[name] + y * 3 + 1:
                                           offsets[name] + y * 3 + 3], "little"))
                for name in ("cg_blue", "cg_grey")
            ]
            for x in range(256):
                if (x, y) in expected:
                    continue
                index = 0
                if y >= 8:
                    offset = ((y - 8) // 8) * 64 + (x // 8) * 2
                    tile = int.from_bytes(tilemap[offset:offset + 2], "little") & 0x3FF
                    start = tile * 16 + ((y - 8) % 8) * 2
                    bit = 7 - x % 8
                    index = ((font[start] >> bit) & 1) | (((font[start + 1] >> bit) & 1) << 1)
                if index:
                    if not 16 <= x < 240:
                        raise AssertionError(f"{label}: text escaped horizontal clipping")
                    counts[index] += 1
                actual = image.getpixel((x, y))
                if max(abs(a - b) for a, b in zip(actual, colors[index])) > 1:
                    raise AssertionError(f"{label}: faded text mismatch at {(x, y)}: "
                                         f"{actual} != {colors[index]}")
        if min(counts[1:]) < 100:
            raise AssertionError(f"{label}: gray titles or blue selection missing: {counts}")
        text_pixels += sum(counts[1:])
    before = captures["age290"].crop((16, 8, 240, 40)).tobytes()
    after = captures["age410"].crop((16, 8, 240, 40)).tobytes()
    if before != after:
        raise AssertionError("visible song list moved without user input")
    print(f"REFLECTIONS_CAPTURE_PASS captures={len(captures)} foreground_pixels={len(expected)} "
          f"text_pixels={text_pixels} screen=256x224 list_clip=16,8,224,56 "
          "console_occlusion=verified gray_blue_fade=verified idle=stable")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--out-dir", type=Path, default=Path("build/reflections/captures"))
    args = parser.parse_args()
    check(args.log, args.out_dir)
