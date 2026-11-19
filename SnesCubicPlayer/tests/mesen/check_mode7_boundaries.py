"""Check rendered floor continuity in Mesen's unfiltered RGB/RGBA boundary screenshots."""

import json
import struct
import sys
import zlib
from pathlib import Path


def pixels(png):
    position, compressed = 8, []
    if png[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("invalid screenshot PNG")
    while position < len(png):
        length = int.from_bytes(png[position:position + 4], "big")
        tag, body = png[position + 4:position + 8], png[position + 8:position + 8 + length]
        position += length + 12
        if tag == b"IHDR":
            width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", body)
        if tag == b"IDAT":
            compressed.append(body)
    if depth != 8 or color not in (2, 6) or interlace:
        raise ValueError("unsupported screenshot pixel format")
    channels = 3 if color == 2 else 4
    stride = width * channels
    raw = zlib.decompress(b"".join(compressed))
    if len(raw) != height * (stride + 1) or any(raw[y * (stride + 1)] for y in range(height)):
        raise ValueError("expected Mesen's unfiltered screenshot format")
    return [
        tuple(raw[y * (stride + 1) + 1 + x * channels:y * (stride + 1) + 4 + x * channels])
        for y in range(height * 64 // 224, height * 146 // 224)
        for x in range(width * 8 // 256, width * 80 // 256)
    ]


def main():
    frames = {}
    with Path(sys.argv[1]).open() as log:
        for line in log:
            if line.startswith("SCENE_BOUNDARY "):
                head, png = line.strip().split(" png=")
                frames[int(head.split("camera=")[1])] = pixels(bytes.fromhex(png))
    order = list(range(1010, 1024)) + list(range(13))
    if any(camera not in frames for camera in order):
        raise ValueError("missing camera-boundary screenshots")
    changes = []
    for a, b in zip(order, order[1:]):
        left, right = frames[a], frames[b]
        if len(left) != len(right):
            raise ValueError("screenshot dimensions changed")
        fraction = sum(max(abs(x - y) for x, y in zip(p, q)) > 8
                       for p, q in zip(left, right)) / len(left)
        changes.append({"from": a, "to": b, "changed_fraction": fraction})
    worst = max(row["changed_fraction"] for row in changes)
    print(json.dumps({"frames": len(frames), "worst_changed_fraction": worst, "changes": changes}))
    if worst > 0.15:
        print("BOUNDARY_RENDER_FAIL abrupt floor discontinuity")
        return 1
    print("BOUNDARY_RENDER_PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
