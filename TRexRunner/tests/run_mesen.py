#!/usr/bin/env python3
"""Run real-ROM input checks and validate screenshots, including the black margins."""

import argparse
from io import BytesIO
from pathlib import Path
import subprocess

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]


def verify_capture(name: str, png: bytes) -> None:
    image = Image.open(BytesIO(png)).convert("RGB")
    if image.size == (512, 448):
        # Mesen doubles non-interlaced hi-res scanlines in its PNG output.
        for y in range(224):
            if image.crop((0, y * 2, 512, y * 2 + 1)).tobytes() != image.crop(
                    (0, y * 2 + 1, 512, y * 2 + 2)).tobytes():
                raise AssertionError(f"{name}: alternating scanlines differ")
        image = image.resize((512, 224), Image.Resampling.NEAREST)
    if image.size != (512, 224):
        raise AssertionError(f"{name}: unexpected resolution {image.size}")
    bbox = image.getbbox()
    if bbox != (30, 71, 482, 153):
        raise AssertionError(f"{name}: unexpected bordered playfield bounds: {bbox}")
    color = image.getpixel((30, 71))
    expected_border = Image.new("RGB", image.size)
    expected_border.paste(color, (30, 71, 482, 153))
    expected_border.paste((0, 0, 0), (32, 72, 480, 152))
    actual_border = image.copy()
    actual_border.paste((0, 0, 0), (32, 72, 480, 152))
    if color == (0, 0, 0) or actual_border.tobytes() != expected_border.tobytes():
        raise AssertionError(f"{name}: broken border or pixels outside the border")
    for _, (r, g, b) in image.getcolors(512 * 224):
        if r != g or r != b or r >= 240:
            raise AssertionError(f"{name}: expected gray artwork on black")
    if not image.crop((306, 72, 466, 79)).getbbox():
        raise AssertionError(f"{name}: score layer is missing")
    if name == "ready":
        for label, box in (("dinosaur", (72, 118, 120, 142)),
                           ("cloud", (332, 85, 380, 92)),
                           ("prompt", (206, 94, 316, 99))):
            if not image.crop(box).getbbox():
                raise AssertionError(f"{name}: missing {label}")
    if name in {"left_edge", "negative_one"}:
        if not image.crop((32, 117, 44, 138)).getbbox():
            raise AssertionError(f"{name}: partly off-screen cactus disappeared")
    if not any(all(image.getpixel((x, y)) != (0, 0, 0) for x in range(32, 480))
               for y in range(140, 146)):
        raise AssertionError(f"{name}: ground line is broken or missing")
    image.save(ROOT / f"build/{name}.png")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mesen", default="Mesen")
    args = parser.parse_args()
    result = subprocess.run(
        [args.mesen, "--testRunner", str(ROOT / "tests/gameplay.lua"),
         str(ROOT / "build/TRexRunner_HiROM.sfc"), "--timeout=120", "--enableStdout",
         "--snes.disableFrameSkipping=true", "--doNotSaveSettings"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=150)
    (ROOT / "build/mesen.log").write_bytes(result.stdout)
    lines = result.stdout.decode("latin1").splitlines()
    parts, captures, name = [], set(), None
    for line in lines:
        if line.startswith("TREX_"):
            print(line)
        if line.startswith("PNGHEX_BEGIN "):
            name, parts = line.split()[1], []
        elif line.startswith("PNGHEX "):
            parts.append(line[7:])
        elif line == "PNGHEX_END":
            verify_capture(name, bytes.fromhex("".join(parts)))
            captures.add(name)
    if result.returncode or "TREX_PASS" not in lines:
        raise RuntimeError(f"Mesen gameplay check failed; see {ROOT / 'build/mesen.log'}")
    expected = {"ready", "jump", "crashed", "duck", "bird", "cactus",
                "right_edge", "left_edge", "negative_one"}
    if captures != expected:
        raise AssertionError(f"Missing screenshots: {expected - captures}")
    print("CAPTURE_PASS 512x224; intact outer border, unchanged 448x80 playfield")


if __name__ == "__main__":
    main()
