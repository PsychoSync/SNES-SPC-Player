"""Assemble the embedded runner; regenerate its packed artwork with Pillow."""

from __future__ import annotations

import importlib.util
import struct
import subprocess
from pathlib import Path

import ocp_ui

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT.parent / "TRexRunner"
ASSETS = ROOT / "assets" / "runner"
ROM_OFFSET = 0x390000
CODE_OFFSET = 0x3E8000
END_OFFSET = 0x3F0000


def generate_art() -> None:
    spec = importlib.util.spec_from_file_location("native_runner_assets", SOURCE / "tools/build_rom.py")
    if spec is None or spec.loader is None:
        raise ValueError("Cannot load the native runner asset builder")
    native = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(native)
    from PIL import Image

    with Image.open(native.SHEET) as sheet:
        masks = native.make_masks(sheet)
        masks["GROUND"] = native.sheet_mask(
            sheet, (2, 54, 602, 66), (512, 6), preserve_lines=True)
    art, table = bytearray(), bytearray()
    for mask in masks.values():
        for sy in range(8):
            for sx in range(8):
                data, cols, rows = native.shifted_tiles(mask, sx, sy)
                address = ROM_OFFSET + len(art)
                if (address & 0xFFFF) + len(data) > 0x10000:
                    art.extend(bytes(0x10000 - (address & 0xFFFF)))
                    address = ROM_OFFSET + len(art)
                table.extend(struct.pack("<IHH", 0xC00000 + address, cols * 8, rows))
                art.extend(data)
    if ROM_OFFSET + len(art) > 0x3E0000:
        raise ValueError("Runner masks exceed the reserved cartridge region")
    ASSETS.mkdir(parents=True, exist_ok=True)
    (ASSETS / "tiles.bin").write_bytes(art)
    (ASSETS / "actor_table.bin").write_bytes(table)
    (ASSETS / "assets.inc").write_text(
        "\n".join(f"IMG_{name} = {i}" for i, name in enumerate(masks)) +
        '\nactor_table: .binary "actor_table.bin"\n')
    border = bytearray()
    for side in ("left", "right"):
        for first, last in ((3, 8), (0, 8), (0, 5)):
            mask = Image.new("1", (16, 8))
            mask.paste(1, (14 if side == "left" else 0, first,
                           16 if side == "left" else 2, last))
            border.extend(native.encode_4bpp(mask))
    mask = Image.new("1", (16, 8))
    mask.paste(1, (0, 4, 16, 5))
    border.extend(native.encode_4bpp(mask))
    (ASSETS / "border.bin").write_bytes(border)


def build_payload(tass: str) -> bytes:
    directory = ROOT / "build/runner"
    directory.mkdir(parents=True, exist_ok=True)
    art = (ASSETS / "tiles.bin").read_bytes()
    border = (ASSETS / "border.bin").read_bytes()
    if len(art) > 0x3E0000 - ROM_OFFSET or len(border) != 7 * 64:
        raise ValueError("Invalid packed runner artwork")
    out = directory / "core.bin"
    proc = subprocess.run(
        [tass, "-X", "-b", "--nostart", "--long-branch",
         "--labels=" + str(directory / "labels.txt"),
         "-o", str(out), str(ROOT / "asm/ocp_runner_core.s")],
        capture_output=True, text=True)
    if proc.returncode:
        raise ValueError("Runner assembly failed:\n" + proc.stderr)
    code = out.read_bytes()
    if CODE_OFFSET + len(code) > END_OFFSET:
        raise ValueError("Runner code/tables exceed the reserved bank")
    payload = bytearray(b"\xff" * (END_OFFSET - ROM_OFFSET))
    payload[:len(art)] = art
    bars = ocp_ui.build_bar_tiles()[:4096]
    restore = 0x3E0000 - ROM_OFFSET
    payload[restore:restore + len(bars)] = bars
    payload[restore + 0x4000:restore + 0x4000 + len(border)] = border
    payload[CODE_OFFSET - ROM_OFFSET:CODE_OFFSET - ROM_OFFSET + len(code)] = code
    return bytes(payload)


if __name__ == "__main__":
    generate_art()
