"""Reproduce native-control checks on SPCs or an uncompressed/LZSS player ROM."""

from __future__ import annotations

import argparse
import array
import json
import math
from pathlib import Path

import rom_unpack
import spc_accurate
import spc_native


def sources(path: Path):
    if path.suffix.lower() == ".sfc":
        rom = path.read_bytes()
        for index in range(rom_unpack.song_count(rom)):
            rec = rom[0x10000 + index * 512:0x10000 + (index + 1) * 512]
            yield f"{index:03d} {rom_unpack.text(rec[8:40])}", rom_unpack.spc_file(
                rec, rom_unpack.decode_song(rom, rec))
    else:
        for item in sorted(path.glob("*.spc")) if path.is_dir() else [path]:
            yield item.name, item.read_bytes()


def rms(emu, frames=30):
    samples = array.array("h")
    for _ in range(frames):
        samples.frombytes(emu.frame_audio())
    return 10 * math.log10((sum(x * x for x in samples) / len(samples) + 1) / 32768**2)


def check(name: str, data: bytes) -> dict | None:
    ram = bytearray(data[0x100:0x10100])
    ram[0xFFC0:] = data[0x101C0:0x10200]
    adapter = spc_native.identify(bytes(ram))
    if adapter is None:
        return None
    result = {"song": name, "revision": adapter.revision, "levels": []}
    with spc_accurate.Emulator(data) as emu:
        for _ in range(180):
            emu.frame()
        for level in (0, 8, 16):
            spc_native.set_volume(emu, adapter, level)
            for _ in range(30):
                emu.frame()
            actual = emu.state()[0x100 + 0xA6]
            expected = adapter.volume * level // 16
            if actual != expected:
                raise RuntimeError(f"{name}: native volume {actual}, expected {expected}")
            result["levels"].append({"level": level, "driver_volume": actual,
                                     "rms_dbfs": round(rms(emu), 2)})
        if result["levels"][2]["rms_dbfs"] - result["levels"][0]["rms_dbfs"] < 6:
            raise RuntimeError(f"{name}: mute/restore did not produce a measurable level change")
        result["ipl_frames"] = spc_native.reset(emu, adapter)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    checked = []
    total = 0
    for name, data in sources(args.source):
        total += 1
        result = check(name, data)
        if result is not None:
            checked.append(result)
    if not checked:
        raise RuntimeError("no revision-locked native adapters matched; no controls were tested")
    args.out.write_text(json.dumps({"total": total, "native_tested": len(checked),
                                   "checks": checked,
                                   "limits": ["IPL re-entry, not subsequent upload",
                                              "native volume replaces the driver's volume envelope",
                                              "emulator evidence, not hardware certification"]},
                                  indent=2) + "\n")
    print(f"PASS: {len(checked)}/{total} matched native adapters; report: {args.out}")


if __name__ == "__main__":
    main()
