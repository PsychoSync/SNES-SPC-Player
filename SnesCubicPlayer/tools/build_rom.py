#!/usr/bin/env python3
"""Build SnesCubicPlayer HiROM or ExHiROM ROMs from SPC files.

Each SPC's 64 KB APU RAM and 128-byte DSP block are split into 65 blocks of
1 KB. Every block is stored as zero, raw, LZSS, or Exomizer. Records (512
bytes per song) sit at ROM $10000, and blobs follow the record table.

Usage:
    build_rom.py FILE.spc ... --out ROM.sfc [--mode hirom|exhirom] [--codec auto] [--fit-first]
    build_rom.py DIR --dry-run --json
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ProcessPoolExecutor
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from dual_layer_font import (  # noqa: E402
    BACKDROP_PRESETS,
    FILL_PRESETS,
    SHADOW_PRESETS,
    build_font_assets,
    build_hand_assets,
    preset_table_bytes,
    sanitize_text,
)
from lzss_codec import BLOCK_SIZE, lzss_encode_block  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
ASM_MAIN = ROOT / "asm" / "main.s"
ASSET_DIR = ROOT / "assets"
FONT_DIR = ASSET_DIR / "fonts"
BUILD_DIR = ROOT / "build"
CACHE_DIR = BUILD_DIR / "cache"
ENCODER_VERSION = "1"

CODE_SIZE = 0x8000
REC_BASE = 0x10000
REC_SIZE = 512
REC_TABLE_OFFSET = 40
SONG_MAX = 999
APU_BLOCKS = 65
# Right-aligned compression label, shown on the bottom status row. Sits after the
# 65-entry block table, which ends at REC_TABLE_OFFSET + 4 * APU_BLOCKS.
REC_LABEL_OFFSET = REC_TABLE_OFFSET + 4 * APU_BLOCKS
REC_LABEL_LEN = 32
# Right-aligned "SPC RAM USED n/64 KB" text, shown on the bottom row while a song plays.
REC_RAM_OFFSET = REC_LABEL_OFFSET + REC_LABEL_LEN
REC_RAM_LEN = 32
SPC_SIG = b"SNES-SPC700 Sound File Data"
EXTRA_RAM_OFFSET = 0x101C0
DSP_OFFSET = 0x10100

# Per-game driver hook. Chrono Trigger's driver polls port 0 at HOOK_POLL_ADDR
# (CALL'd from its main loop). The hook jumps to a trampoline in a free window
# of SPC RAM. A non-zero magic value on port 0 re-enters the IPL ROM so the
# 65816 can upload the next song without a power cycle.
HOOK_POLL_ADDR = 0x0B96
HOOK_SIG = bytes([0xF8, 0xF4, 0xD0, 0x03, 0x6F])    # MOV X,$F4; BNE +3; RET
HOOK_WINDOW_LO = 0x0180
HOOK_WINDOW_END = 0x01F6                             # keep clear of the stack
HOOK_MAGIC = 0xA5
HOOK_TRAMPOLINE = bytes([
    0xF8, 0xF4,              # MOV X,$F4
    0xF0, 0x07,              # BEQ ret
    0xC8, HOOK_MAGIC,        # CMP X,#magic
    0xF0, 0x04,              # BEQ enter_ipl
    0x5F, 0x9D, 0x0B,        # JMP $0B9D (original non-zero path)
    0x6F,                    # ret: RET
    0x8F, 0x80, 0xF1,        # enter_ipl: MOV $F1,#$80 (IPL ROM on)
    0x5F, 0xC0, 0xFF,        # JMP $FFC0
])


@dataclass(frozen=True)
class RomMap:
    """ROM layout for one cartridge mapping mode.

    free: file ranges [lo, hi) that may hold records and blobs. Ranges end on
    64 KB bank boundaries. Code and header live at code_base.
    """
    name: str
    rom_size: int
    code_base: int
    free: tuple[tuple[int, int], ...]
    map_byte: int
    size_byte: int
    output: str


HIROM = RomMap(
    name="hirom",
    rom_size=0x400000,
    code_base=0x8000,
    free=((REC_BASE, 0x400000),),
    map_byte=0x21,
    size_byte=0x0C,
    output="SPCPlayer224_HiROM.sfc",
)
# ExHiROM: CPU banks $80-$FF map the first 4 MB, banks $00-$7D map the second
# 4 MB (A23 inverted into A22). Bank $40 holds the code and header, banks $7E
# and $7F are WRAM, so blobs use banks $41-$7D.
EXHIROM = RomMap(
    name="exhirom",
    rom_size=0x800000,
    code_base=0x408000,
    free=((REC_BASE, 0x400000), (0x410000, 0x7E0000)),
    map_byte=0x25,
    size_byte=0x0D,
    output="SPCPlayer224_ExHiROM.sfc",
)
MAPS = {"hirom": HIROM, "exhirom": EXHIROM}

MODE_ZERO, MODE_RAW, MODE_LZSS, MODE_EXO = 0, 1, 2, 3
MODE_NAMES = {MODE_ZERO: "zero", MODE_RAW: "raw", MODE_LZSS: "lzss", MODE_EXO: "exomizer"}
CODECS = ("auto", "none", "lzss", "exomizer")
LABEL_NAMES = ((MODE_EXO, "EXOMIZER"), (MODE_LZSS, "LZSS"), (MODE_RAW, "RAW"))


class BuildError(Exception):
    pass


class RomOverflow(Exception):
    pass


@dataclass
class Song:
    path: Path
    title: str
    regs: bytes
    blocks: list[tuple[int, bytes]]
    hookable: bool = False
    ram_kb: int = 0


def install_driver_hook(ram: bytearray) -> bool:
    """Patch the poll site and write the trampoline into a free window.

    Returns False (leaving ram untouched) when the driver signature is absent
    or no all-zero window exists in the stack-safe range.
    """
    poll = HOOK_POLL_ADDR
    if bytes(ram[poll:poll + len(HOOK_SIG)]) != HOOK_SIG:
        return False
    span = len(HOOK_TRAMPOLINE)
    for w in range(HOOK_WINDOW_LO, HOOK_WINDOW_END - span + 1):
        if not any(ram[w:w + span]):
            ram[poll:poll + 3] = bytes([0x5F, w & 0xFF, w >> 8])
            ram[w:w + span] = HOOK_TRAMPOLINE
            return True
    return False


def parse_spc(path: Path) -> tuple[bytes, bytes, str, bool, int]:
    """Return (regs, apu image, display title, hookable, non-zero RAM bytes) for one SPC file."""
    data = path.read_bytes()
    if len(data) < EXTRA_RAM_OFFSET + 64 or not data.startswith(SPC_SIG):
        raise BuildError(f"not a valid SPC file: {path.name}")
    regs = bytes(data[0x25:0x2C])
    tag = b""
    if data[0x23] == 0x1A:
        tag = data[0x2E:0x4E].split(b"\x00", 1)[0]
    text = tag.decode("latin-1").strip() or path.stem
    cleaned, _ = sanitize_text(text)
    title = cleaned.strip()[:32].ljust(32)
    ram = bytearray(data[0x100:0x10100])
    ram[0xFFC0:0x10000] = data[EXTRA_RAM_OFFSET:EXTRA_RAM_OFFSET + 64]
    ram_used = len(ram) - ram.count(0)
    hookable = install_driver_hook(ram)
    dsp = data[DSP_OFFSET:DSP_OFFSET + 128]
    apu = bytes(ram) + dsp + bytes(BLOCK_SIZE - len(dsp))
    return regs, apu, title, hookable, ram_used


def _encode_worker(args: tuple[bytes, bool, bool, str | None]) -> tuple[bytes, bytes | None, bytes | None]:
    block, want_lzss, want_exo, exo = args
    lz = lzss_encode_block(block) if want_lzss else None
    ex = exomizer_encode(block, exo) if want_exo else None
    return block, lz, ex


def exomizer_encode(block: bytes, exo: str | None) -> bytes:
    if not exo:
        raise BuildError("exomizer not found; pass --exomizer PATH")
    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / "in.bin"
        dst = Path(td) / "out.exo"
        src.write_bytes(block)
        subprocess.run(
            [exo, "raw", "-B", "-q", "-C", "-o", str(dst), str(src)],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        return dst.read_bytes()


def _cache_path(block: bytes, kind: str) -> Path:
    digest = hashlib.sha1(block).hexdigest()
    return CACHE_DIR / f"{digest}.{kind}.v{ENCODER_VERSION}"


def encode_unique_blocks(blocks: set[bytes], codec: str, exo: str | None) -> dict[bytes, dict[str, bytes]]:
    want_lzss = codec in ("auto", "lzss")
    want_exo = codec in ("auto", "exomizer")
    results: dict[bytes, dict[str, bytes]] = {}
    todo: list[bytes] = []
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    for block in blocks:
        entry: dict[str, bytes] = {}
        if want_lzss and _cache_path(block, "lzss").exists():
            entry["lzss"] = _cache_path(block, "lzss").read_bytes()
        if want_exo and _cache_path(block, "exo").exists():
            entry["exo"] = _cache_path(block, "exo").read_bytes()
        results[block] = entry
        if (want_lzss and "lzss" not in entry) or (want_exo and "exo" not in entry):
            todo.append(block)

    if todo:
        jobs = [(b, want_lzss and "lzss" not in results[b], want_exo and "exo" not in results[b], exo) for b in todo]
        with ProcessPoolExecutor(max_workers=os.cpu_count()) as pool:
            for block, lz, ex in pool.map(_encode_worker, jobs, chunksize=16):
                if lz is not None:
                    results[block]["lzss"] = lz
                    _cache_path(block, "lzss").write_bytes(lz)
                if ex is not None:
                    results[block]["exo"] = ex
                    _cache_path(block, "exo").write_bytes(ex)
    return results


def choose_block(block: bytes, codec: str, enc: dict[str, bytes]) -> tuple[int, bytes]:
    if not any(block):
        return MODE_ZERO, b""
    raw = (MODE_RAW, block)
    lz = (MODE_LZSS, enc["lzss"]) if "lzss" in enc else None
    ex = (MODE_EXO, enc["exo"]) if "exo" in enc else None
    if codec == "none":
        return raw
    if codec == "lzss":
        return lz
    if codec == "exomizer":
        return ex
    best = raw
    for cand in (lz, ex):
        if cand is not None and len(cand[1]) < len(best[1]):
            best = cand
    return best


def split_blocks(apu: bytes) -> list[bytes]:
    return [apu[i * BLOCK_SIZE:(i + 1) * BLOCK_SIZE] for i in range(APU_BLOCKS)]


def cpu_address(rom_offset: int) -> int:
    """CPU address of a file offset. Offsets below 4 MB map to banks $C0-$FF
    in both modes; offsets from $410000 up (ExHiROM only) map to banks $41-$7D."""
    bank = rom_offset >> 16
    if bank < 0x40:
        bank += 0xC0
    return (bank << 16) | (rom_offset & 0xFFFF)


def _place(off: int, size: int, free: tuple[tuple[int, int], ...]) -> int:
    """Return the first offset >= off where size bytes fit inside one bank and
    one free range. Raises RomOverflow when no range is left."""
    while True:
        if (off & 0xFFFF) + size > 0x10000:
            off = (off | 0xFFFF) + 1
            continue
        for lo, hi in free:
            if lo <= off < hi:
                return off
        later = [lo for lo, _ in free if lo > off]
        if not later:
            raise RomOverflow("rom full")
        off = min(later)


def compression_label(blocks: list[tuple[int, bytes]]) -> str:
    """Per-song summary such as 'EXOMIZER 40  LZSS 22  RAW 2'; zero blocks are not counted."""
    counts: dict[int, int] = {}
    for mode, _ in blocks:
        if mode != MODE_ZERO:
            counts[mode] = counts.get(mode, 0) + 1
    parts = [f"{name} {counts[mode]}" for mode, name in LABEL_NAMES if counts.get(mode)]
    return "  ".join(parts) or "NONE"


def layout(songs: list[Song], m: RomMap) -> tuple[list[bytes], list[tuple[int, bytes]]]:
    """Place records and blobs. Raises RomOverflow if the songs do not fit."""
    if len(songs) > SONG_MAX:
        raise RomOverflow("too many songs")
    off = REC_BASE + REC_SIZE * len(songs)
    placed: dict[bytes, int] = {}
    blobs: list[tuple[int, bytes]] = []
    records: list[bytes] = []
    for song in songs:
        rec = bytearray(REC_SIZE)
        rec[0:7] = song.regs
        rec[7] = 1 if song.hookable else 0
        rec[8:40] = song.title.encode("ascii")
        label = compression_label(song.blocks).rjust(REC_LABEL_LEN)
        if len(label) > REC_LABEL_LEN:
            raise BuildError(f"compression label too long: {label!r}")
        rec[REC_LABEL_OFFSET:REC_LABEL_OFFSET + REC_LABEL_LEN] = label.encode("ascii")
        ram_text = f"SPC RAM USED {song.ram_kb}/64 KB".rjust(REC_RAM_LEN)
        rec[REC_RAM_OFFSET:REC_RAM_OFFSET + REC_RAM_LEN] = ram_text.encode("ascii")
        for j, (mode, payload) in enumerate(song.blocks):
            addr = 0
            if mode != MODE_ZERO:
                if payload in placed:
                    addr = placed[payload]
                else:
                    size = len(payload)
                    off = _place(off, size, m.free)
                    addr = cpu_address(off)
                    placed[payload] = addr
                    blobs.append((off, payload))
                    off += size
            base = REC_TABLE_OFFSET + 4 * j
            rec[base:base + 3] = addr.to_bytes(3, "little")
            rec[base + 3] = mode
        records.append(bytes(rec))
    return records, blobs


def fits(songs: list[Song], n: int, m: RomMap) -> bool:
    try:
        layout(songs[:n], m)
        return True
    except RomOverflow:
        return False


def max_fitting(songs: list[Song], m: RomMap) -> int:
    lo, hi = 0, min(len(songs), SONG_MAX)
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if fits(songs, mid, m):
            lo = mid
        else:
            hi = mid - 1
    return lo


def _emit(label: str, data: bytes, lines: list[str]) -> None:
    lines.append(f"{label}:")
    for i in range(0, len(data), 16):
        chunk = ",".join(f"${b:02x}" for b in data[i:i + 16])
        lines.append(f"        .byte {chunk}")


def write_assets() -> None:
    font = build_font_assets(FONT_DIR)
    numtext = b"".join(f"{i + 1:>3} ".encode("ascii") for i in range(SONG_MAX))
    lines = ["; Generated by tools/build_rom.py. Do not edit.", ""]
    _emit("font_chr", font.font_chr, lines)
    lines.append("font_end:")
    _emit("left_map", font.left_map, lines)
    _emit("right_map", font.right_map, lines)
    _emit("cgram", font.cgram, lines)
    lines.append("cgram_end:")
    _emit("ct_fill_tab", preset_table_bytes(FILL_PRESETS), lines)
    _emit("ct_shadow_tab", preset_table_bytes(SHADOW_PRESETS), lines)
    _emit("ct_back_tab", preset_table_bytes(BACKDROP_PRESETS), lines)
    hand = build_hand_assets(ASSET_DIR / "HandCursor.png")
    _emit("hand_chr", hand.hand_chr, lines)
    lines.append("hand_chr_end:")
    _emit("obj_cgram", hand.obj_cgram, lines)
    lines.append("obj_cgram_end:")
    _emit("numtext", numtext, lines)
    _emit("zero_byte", b"\x00", lines)
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    (BUILD_DIR / "assets.s").write_text("\n".join(lines) + "\n")


def assemble(n: int, tass: str) -> bytes:
    write_assets()
    out = BUILD_DIR / f"main_{n}.bin"
    # 64tass prints its banner to stdout; capture it so the JSON on stdout stays clean.
    proc = subprocess.run(
        [tass, "--m65816", "-b", "-D", f"SONG_COUNT={n}", "-o", str(out), str(ASM_MAIN)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip().splitlines()[-5:]
        raise BuildError("64tass failed: " + " | ".join(detail))
    code = out.read_bytes()
    out.unlink()
    if len(code) != CODE_SIZE:
        raise BuildError(f"player image is {len(code)} bytes, expected {CODE_SIZE}")
    if code[0x7FC0:0x7FC0 + 17] != b"SNES CUBIC PLAYER":
        raise BuildError("header not at $FFC0; code overlaps the header")
    return code


def compose_rom(code: bytes, records: list[bytes], blobs: list[tuple[int, bytes]], m: RomMap) -> bytearray:
    rom = bytearray(b"\xFF" * m.rom_size)
    rom[m.code_base:m.code_base + CODE_SIZE] = code
    base = m.code_base - 0x8000
    rom[base + 0xFFD5] = m.map_byte
    rom[base + 0xFFD7] = m.size_byte
    for k, rec in enumerate(records):
        start = REC_BASE + REC_SIZE * k
        rom[start:start + REC_SIZE] = rec
    for off, payload in blobs:
        rom[off:off + len(payload)] = payload
    rom[base + 0xFFDC:base + 0xFFE0] = b"\xFF\xFF\x00\x00"
    total = sum(rom) & 0xFFFF
    rom[base + 0xFFDC:base + 0xFFDE] = (total ^ 0xFFFF).to_bytes(2, "little")
    rom[base + 0xFFDE:base + 0xFFE0] = total.to_bytes(2, "little")
    return rom


def collect_files(inputs: list[str]) -> list[Path]:
    files: list[Path] = []
    for item in inputs:
        p = Path(item)
        if p.is_dir():
            files += sorted(q for q in p.iterdir() if q.suffix.lower() == ".spc")
        elif p.is_file():
            files.append(p)
        else:
            raise BuildError(f"no such file or folder: {item}")
    return files


def build(args: argparse.Namespace) -> dict:
    m = MAPS[args.mode]
    files = collect_files(args.inputs)
    if not files:
        raise BuildError("no SPC files given")
    exo = args.exomizer or shutil.which("exomizer")
    if args.codec in ("auto", "exomizer") and not exo:
        raise BuildError("exomizer not found; install it or pass --exomizer PATH")
    tass = args.tass or shutil.which("64tass")

    parsed = []
    skipped: list[str] = []
    for f in files:
        try:
            regs, apu, title, hookable, ram_used = parse_spc(f)
        except BuildError as e:
            skipped.append(f.name)
            print(f"warning: skipping {e}", file=sys.stderr)
            continue
        ram_kb = (ram_used + 512) // 1024
        parsed.append((f, regs, split_blocks(apu), title, hookable, ram_kb))
    if not parsed:
        raise BuildError("no valid SPC files given")

    unique = {b for _, _, blocks, _, _, _ in parsed for b in blocks if any(b)}
    encoded = encode_unique_blocks(unique, args.codec, exo)
    songs = []
    for f, regs, blocks, title, hookable, ram_kb in parsed:
        chosen = [choose_block(b, args.codec, encoded.get(b, {})) for b in blocks]
        songs.append(Song(f, title, regs, chosen, hookable, ram_kb))

    total = len(songs)
    fit = max_fitting(songs, m)
    if fit == 0:
        raise BuildError("not even the first song fits in the ROM")
    rejected = total - fit
    result = {
        "status": "ok",
        "mode": m.name,
        "songs_total": total,
        "songs_included": fit,
        "songs_rejected": rejected,
        "first_rejected": songs[fit].path.name if rejected else None,
        "skipped_invalid": skipped,
        "rom_bytes_capacity": None,
        "rom_bytes_used": None,
        "rom_bytes_free": None,
        "output": None,
    }
    if rejected and not args.fit_first:
        result["status"] = "too_many"
        if args.json:
            print(json.dumps(result))
        raise SystemExit(3)

    chosen_songs = songs[:fit]
    records, blobs = layout(chosen_songs, m)
    capacity = sum(hi - lo for lo, hi in m.free)
    used = REC_SIZE * fit + sum(len(p) for _, p in blobs)
    result["rom_bytes_capacity"] = capacity
    result["rom_bytes_used"] = used
    result["rom_bytes_free"] = capacity - used
    counts: dict[str, int] = {}
    for s in chosen_songs:
        for mode, _ in s.blocks:
            counts[MODE_NAMES[mode]] = counts.get(MODE_NAMES[mode], 0) + 1
    result["block_modes"] = counts
    if args.dry_run:
        return result

    if not tass:
        raise BuildError("64tass not found; install it or pass --tass PATH")
    code = assemble(fit, tass)
    rom = compose_rom(code, records, blobs, m)
    out = Path(args.out) if args.out else BUILD_DIR / m.output
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(rom)
    result["output"] = str(out)
    return result


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("inputs", nargs="+", help="SPC files or folders")
    ap.add_argument("--out", help="output .sfc path")
    ap.add_argument("--mode", default="hirom", choices=["hirom", "exhirom"])
    ap.add_argument("--codec", default="auto", choices=CODECS)
    ap.add_argument("--fit-first", action="store_true",
                    help="build with the first songs that fit instead of failing")
    ap.add_argument("--dry-run", action="store_true", help="report capacity only")
    ap.add_argument("--exomizer", help="path to the exomizer binary")
    ap.add_argument("--tass", help="path to the 64tass binary")
    ap.add_argument("--json", action="store_true", help="print a JSON result")
    args = ap.parse_args(argv)
    try:
        result = build(args)
    except BuildError as e:
        if args.json:
            print(json.dumps({"status": "error", "message": str(e)}))
        else:
            print(f"error: {e}", file=sys.stderr)
        return 1
    if args.json:
        print(json.dumps(result))
    else:
        print(f"mode: {result['mode']}")
        print(f"songs: {result['songs_included']} of {result['songs_total']} "
              f"({result['songs_rejected']} rejected)")
        print(f"rom bytes used: {result['rom_bytes_used']}, free: {result['rom_bytes_free']}")
        if result["output"]:
            print(f"wrote {result['output']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
