"""Verify real integrated-game captures, exact panel geometry and player preservation."""

import argparse
from io import BytesIO
from pathlib import Path

from PIL import Image


def verify(log: Path, out: Path) -> None:
    lines = log.read_text(errors="replace").splitlines()
    if "RUNNER_PASS" not in lines or any("RUNNER_FAIL" in line for line in lines):
        raise AssertionError("Integrated gameplay/audio/input test did not pass")
    captures = {}
    out.mkdir(parents=True, exist_ok=True)
    for line in lines:
        if not line.startswith("RUNNER_SHOT "):
            continue
        _, name, hex_png = line.split()
        image = Image.open(BytesIO(bytes.fromhex(hex_png))).convert("RGB")
        if image.size == (512, 448):
            for y in range(224):
                if image.crop((0, 2 * y, 512, 2 * y + 1)).tobytes() != image.crop(
                        (0, 2 * y + 1, 512, 2 * y + 2)).tobytes():
                    raise AssertionError(f"{name}: alternating scanlines differ")
            image = image.resize((512, 224), Image.Resampling.NEAREST)
        if image.size != (512, 224):
            raise AssertionError(f"{name}: wrong screen size {image.size}")
        captures[name] = image
        image.save(out / f"{name}.png")
        if name == "before":
            continue
        panel = image.crop((0, 136, 512, 224))
        if panel.getbbox() != (30, 3, 482, 85):
            raise AssertionError(f"{name}: lower-panel bounds {panel.getbbox()}")
        color = panel.getpixel((30, 3))
        expected = Image.new("RGB", panel.size)
        expected.paste(color, (30, 3, 482, 85))
        expected.paste((0, 0, 0), (32, 4, 480, 84))
        actual = panel.copy()
        actual.paste((0, 0, 0), (32, 4, 480, 84))
        if color == (0, 0, 0) or actual.tobytes() != expected.tobytes():
            raise AssertionError(f"{name}: broken 452x82 border or pixels outside it")
        if any(r != g or r != b for _, (r, g, b) in panel.getcolors(512 * 88)):
            raise AssertionError(f"{name}: non-monochrome game artwork")
        if not image.crop((306, 140, 466, 147)).getbbox():
            raise AssertionError(f"{name}: score missing")
        if not any(all(image.getpixel((x, y)) != (0, 0, 0) for x in range(32, 480))
                   for y in range(208, 214)):
            raise AssertionError(f"{name}: ground line broken")
        if name in {"left_edge", "negative_one"} and not image.crop((32, 185, 44, 206)).getbbox():
            raise AssertionError(f"{name}: clipped obstacle disappeared")
    expected_names = {"before", "ready", "jump", "crashed", "duck", "bird", "cactus",
                      "right_edge", "left_edge", "negative_one", "expanded_entry"}
    if captures.keys() != expected_names:
        raise AssertionError(f"Wrong captures: {captures.keys() ^ expected_names}")
    if captures["before"].crop((0, 0, 512, 136)).tobytes() != captures["ready"].crop(
            (0, 0, 512, 136)).tobytes():
        raise AssertionError("Game entry changed upper-player pixels")
    for label, box in (("dinosaur", (72, 186, 120, 210)),
                       ("cloud", (332, 153, 380, 160)),
                       ("prompt", (206, 162, 316, 167))):
        if not captures["ready"].crop(box).getbbox():
            raise AssertionError(f"Ready screen missing {label}")
    print("RUNNER_CAPTURE_PASS captures=11 screen=512x224 field=448x80 "
          "border=452x82 center=256,180 upper_player=unchanged")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--out-dir", type=Path, default=Path("build/runner/captures"))
    args = parser.parse_args()
    verify(args.log, args.out_dir)
