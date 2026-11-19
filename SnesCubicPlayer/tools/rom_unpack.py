"""Unpack the songs of a SnesCubicPlayer ROM back into SPC files.

usage: rom_unpack.py ROM.sfc OUT_DIR

Reads the record table (512 bytes per song at ROM $10000; the song count is the SONG_COUNT
immediate stored to N_SONGS), decodes each song's 65 blocks (zero, raw, LZSS or Exomizer) and
writes APU RAM + DSP + header registers as a standard SPC file, plus a sidecar JSON with the
title, game, artist and length from the record. Exomizer blocks are rejected: the repo has no
host-side Exomizer decoder, and no ROM built with --codec auto has been unpacked so far.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from lzss_codec import BLOCK_SIZE, lzss_decode_block  # noqa: E402

REC_BASE = 0x10000
REC_SIZE = 512
REC_TABLE_OFFSET = 40
APU_BLOCKS = 65
REC_LABEL_OFFSET = REC_TABLE_OFFSET + 4 * APU_BLOCKS
REC_SECS_OFFSET = REC_LABEL_OFFSET + 32 + 32
REC_GAME_OFFSET = 0x174
REC_ARTIST_OFFSET = REC_GAME_OFFSET + 32
MODE_ZERO, MODE_RAW, MODE_LZSS, MODE_EXO = 0, 1, 2, 3
SPC_SIG = b"SNES-SPC700 Sound File Data v0.30\x1a\x1a"
SONG_COUNT_RE = re.compile(rb"\xA9(..)\x8D\x26\x03")       # LDA #SONG_COUNT; STA N_SONGS


def cpu_to_file(addr: int) -> int:
    bank = addr >> 16
    if bank < 0xC0:
        raise ValueError(f"block address {addr:06X} is outside the HiROM map")
    return ((bank - 0xC0) << 16) | (addr & 0xFFFF)


def song_count(rom: bytes) -> int:
    hits = SONG_COUNT_RE.findall(rom[:0x400000])
    if len(hits) != 1:
        raise ValueError(f"expected one N_SONGS store, found {len(hits)}")
    return int.from_bytes(hits[0], "little")


def decode_song(rom: bytes, rec: bytes) -> bytes:
    apu = bytearray()
    for j in range(APU_BLOCKS):
        base = REC_TABLE_OFFSET + 4 * j
        addr = int.from_bytes(rec[base:base + 3], "little")
        mode = rec[base + 3]
        if mode == MODE_ZERO:
            apu += bytes(BLOCK_SIZE)
        elif mode == MODE_RAW:
            start = cpu_to_file(addr)
            apu += rom[start:start + BLOCK_SIZE]
        elif mode == MODE_LZSS:
            start = cpu_to_file(addr)
            block, _ = lzss_decode_block(rom[start:start + 3 * BLOCK_SIZE], BLOCK_SIZE)
            apu += block
        elif mode == MODE_EXO:
            raise ValueError("Exomizer block: no host decoder in this repo")
        else:
            raise ValueError(f"unknown block mode {mode}")
    return bytes(apu)


def text(raw: bytes) -> str:
    return raw.decode("latin-1").rstrip(" \x00")


def spc_file(rec: bytes, apu: bytes) -> bytes:
    """A standard SPC file. APU RAM is the first 64 KB, the DSP block follows, and the 64 bytes
    under the IPL ROM are the extra RAM the builder stored at $FFC0."""
    head = bytearray(0x100)
    head[0:len(SPC_SIG)] = SPC_SIG
    head[0x23] = 0x1A                       # ID666 tag present
    head[0x24] = 30
    head[0x25:0x2C] = bytes(rec[0:7])
    head[0x2E:0x2E + 32] = text(rec[8:40]).encode("latin-1")[:32].ljust(32, b"\x00")
    head[0x4E:0x4E + 32] = text(rec[REC_GAME_OFFSET:REC_GAME_OFFSET + 32]).encode("latin-1")[:32].ljust(32, b"\x00")
    head[0xB1:0xB1 + 32] = text(rec[REC_ARTIST_OFFSET:REC_ARTIST_OFFSET + 32]).encode("latin-1")[:32].ljust(32, b"\x00")
    secs = int.from_bytes(rec[REC_SECS_OFFSET:REC_SECS_OFFSET + 2], "little")
    head[0xA9:0xAC] = f"{min(secs, 999):03d}".encode("ascii")
    ram = apu[:0x10000]
    dsp = apu[0x10000:0x10000 + 128]
    extra = ram[0xFFC0:0x10000]
    return bytes(head) + bytes(ram) + bytes(dsp) + bytes(0x40) + bytes(extra)


def unpack(rom_path: Path, out: Path) -> list[dict]:
    rom = rom_path.read_bytes()
    count = song_count(rom)
    out.mkdir(parents=True, exist_ok=True)
    manifest = []
    for k in range(count):
        rec = rom[REC_BASE + REC_SIZE * k: REC_BASE + REC_SIZE * (k + 1)]
        apu = decode_song(rom, rec)
        name = f"{k:03d}_{''.join(c for c in text(rec[8:40]) if c.isalnum() or c in ' -_')[:40].strip().replace(' ', '_')}.spc"
        (out / name).write_bytes(spc_file(rec, apu))
        entry = {
            "file": name,
            "title": text(rec[8:40]),
            "game": text(rec[REC_GAME_OFFSET:REC_GAME_OFFSET + 32]),
            "artist": text(rec[REC_ARTIST_OFFSET:REC_ARTIST_OFFSET + 32]),
            "secs": int.from_bytes(rec[REC_SECS_OFFSET:REC_SECS_OFFSET + 2], "little"),
        }
        manifest.append(entry)
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    return manifest


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("rom", type=Path)
    ap.add_argument("out", type=Path)
    args = ap.parse_args(argv)
    manifest = unpack(args.rom, args.out)
    print(f"unpacked {len(manifest)} songs to {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
