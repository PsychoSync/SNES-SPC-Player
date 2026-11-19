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
from dataclasses import dataclass, replace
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
import gfx_scene  # noqa: E402
import trex_assets  # noqa: E402
import ocp_ui  # noqa: E402
import spc_bands  # noqa: E402
import spc_hook  # noqa: E402
import spc_accurate  # noqa: E402
import spc_timeline  # noqa: E402
import hook_audio  # noqa: E402
import spc_native  # noqa: E402
import spc_services  # noqa: E402
import ff4_gain  # noqa: E402
import spc_replay  # noqa: E402
from ocp_font import build_hires_font, parse_plfont88_cp437  # noqa: E402
from bios_boot import build_bios_art, build_bios_assets  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
ASM_MAIN = ROOT / "asm" / "main.s"
ASM_OCP = ROOT / "asm" / "ocp.s"
SHIPPING_HEADER = b"SNES CUBIC PLAYER"
# OCP only: the CUBIC scene's 64 KB bank (CPU $FF:0000). Songs and blobs use the rest.
GFX_OFF = 0x3F0000
OCP_HEADER = b"SNES OCP PLAYER"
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
NUMBER_TEXT = b"".join(f"{i + 1:>3} ".encode("ascii") for i in range(SONG_MAX))
APU_BLOCKS = 65
# Right-aligned compression label, shown on the bottom status row. Sits after the
# 65-entry block table, which ends at REC_TABLE_OFFSET + 4 * APU_BLOCKS.
REC_LABEL_OFFSET = REC_TABLE_OFFSET + 4 * APU_BLOCKS
REC_LABEL_LEN = 32
# Right-aligned "SPC RAM USED n/64 KB" text, shown on the bottom row while a song plays.
REC_RAM_OFFSET = REC_LABEL_OFFSET + REC_LABEL_LEN
REC_RAM_LEN = 32
# Song length in seconds (16-bit little endian, clamped to 1..REC_SECS_MAX), read by
# the OCP ROM to advance automatically. Sits after the RAM text.
REC_SECS_OFFSET = REC_RAM_OFFSET + REC_RAM_LEN
REC_CODEC_OFFSET = REC_SECS_OFFSET + 2
# Address (24-bit CPU address, 0 = none) of the song's spectrum band profiles.
REC_PROF_OFFSET = REC_CODEC_OFFSET + 1
# Game title and artist from the ID666 tag, shown on the scrolling "playing" line.
REC_GAME_OFFSET = 0x174
# Spectrum timeline of a song without a driver hook (see tools/spc_timeline.py): 24-bit ROM address and
# entry count (u16). Offsets 0x1B8 and 0x1BB, in asm/defs.inc as REC_SPEC and REC_SPEC_N.
REC_SPEC_OFFSET = 0x1B8
REC_SPEC_N_OFFSET = 0x1BB
REC_NATIVE_OFFSET = 0x1BD
REC_NATIVE_VOL_OFFSET = 0x1BE
REC_SPEC_KIND_OFFSET = 0x1BF
REC_ARTIST_OFFSET = REC_GAME_OFFSET + 32
REC_SECS_DEFAULT = 180
REC_SECS_MAX = 1000
SPC_SIG = b"SNES-SPC700 Sound File Data"
EXTRA_RAM_OFFSET = 0x101C0
DSP_OFFSET = 0x10100
HOOK_MAGIC = spc_hook.HOOK_MAGIC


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
    hook: int = 0
    ram_kb: int = 0
    secs: int = REC_SECS_DEFAULT
    game: str = ""
    artist: str = ""
    profiles: bytes = b""
    timeline: bytes = b""
    native: int = 0
    native_volume: int = 0
    control_path: str = "uncontrolled"
    spectrum_kind: int = 0


@dataclass
class SpcInfo:
    regs: bytes
    apu: bytes
    title: str
    game: str
    artist: str
    hook: int
    ram_used: int
    secs: int
    profiles: bytes
    timeline: bytes = b""
    native: int = 0
    native_volume: int = 0
    control_path: str = "uncontrolled"
    spectrum_kind: int = 0


def parse_song_secs(data: bytes) -> int:
    """Song length from the ID666 tag, falling back to REC_SECS_DEFAULT when absent.

    Text tags store three ASCII digits at $A9. Binary tags store a 16-bit
    little-endian value at $A9.
    """
    if data[0x23] == 0x1A:
        digits = data[0xA9:0xAC].decode("latin-1").strip("\x00 ")
        secs = int(digits) if digits.isdigit() else 0
    else:
        secs = int.from_bytes(data[0xA9:0xAB], "little")
    if secs <= 0:
        return REC_SECS_DEFAULT
    return min(secs, REC_SECS_MAX)


def ascii_field(raw: bytes, width: int = 32) -> str:
    """Printable ASCII of an ID666 text field, blank-padded to ``width``."""
    text = raw.split(b"\x00", 1)[0].decode("latin-1").strip()
    text = "".join(ch if " " <= ch <= "~" else "?" for ch in text)
    return text[:width].ljust(width)


def _parse_worker(job: tuple[Path, str, bool]) -> tuple[SpcInfo | None, str | None]:
    """parse_spc for a pool worker: a bad file comes back as an error message, not an exception."""
    path, policy, pcm_spectrum = job
    try:
        return parse_spc(path, policy, pcm_spectrum=pcm_spectrum), None
    except BuildError as e:
        return None, str(e)


def hook_options(policy: str) -> dict:
    """install_driver_hook arguments for a build policy. safe: the strict control-register check
    and hook_sites.json. audio retains the experimental hot-site gate."""
    if policy == "audio":
        return {"table": hook_audio.audio_table(), "gate": hook_audio.audible_gate, "sites": "hot"}
    return {}


def parse_spc(path: Path, policy: str = "safe", *, pcm_spectrum: bool = False) -> SpcInfo:
    """Read an SPC file: registers, RAM image with the driver hook, and tags."""
    data = path.read_bytes()
    if len(data) < EXTRA_RAM_OFFSET + 64 or not data.startswith(SPC_SIG):
        raise BuildError(f"not a valid SPC file: {path.name}")
    regs = bytes(data[0x25:0x2C])
    tagged = data[0x23] == 0x1A
    tag = data[0x2E:0x4E].split(b"\x00", 1)[0] if tagged else b""
    text = tag.decode("latin-1").strip() or path.stem
    cleaned, _ = sanitize_text(text)
    title = cleaned.strip()[:32].ljust(32)
    game = ascii_field(data[0x4E:0x6E]) if tagged else " " * 32
    artist = ascii_field(data[0xB1:0xD1]) if tagged else " " * 32
    ram = bytearray(data[0x100:0x10100])
    ram[0xFFC0:0x10000] = data[EXTRA_RAM_OFFSET:EXTRA_RAM_OFFSET + 64]
    original_ram = bytes(ram)
    ram_used = len(ram) - ram.count(0)
    dsp = data[DSP_OFFSET:DSP_OFFSET + 128]
    original_dsp = dsp
    release = policy == "release"
    adaptive = policy in ("adaptive", "native-experimental", "ff4-experimental", "ff4-gain-experimental")
    owned = spc_replay.identify_player(bytes(ram), regs) if adaptive else False
    adapter = (spc_native.identify(bytes(ram), experimental=True)
               if policy in ("native-experimental", "ff4-experimental", "ff4-gain-experimental") and not owned else
               spc_native.identify(bytes(ram)) if (adaptive or release) and not owned else None)
    hook = spc_hook.HOOK_FULL if owned else spc_hook.HOOK_NONE
    control_path = "common-runtime" if owned else "native" if adapter else "uncontrolled"
    if adapter and adapter.identifier in (spc_native.KART, spc_native.FOX):
        control_path = "native-reset"
    if not (adapter or owned):
        if release:
            if hashlib.sha256(data).hexdigest() in ff4_gain.ACCEPTED_SNAPSHOTS:
                try:
                    patched, dsp = ff4_gain.install(data, bytes(ram), dsp, regs)
                except ValueError as exc:
                    raise BuildError(f"FF4 gain for {path.name}: {exc}") from exc
                ram[:] = patched
                hook = spc_hook.HOOK_FULL
                adapter = spc_native.Adapter(spc_native.FF4_GAIN, spc_services.FF4_SCHEDULER.name, 0)
                control_path = "ff4-service-gain"
        elif adaptive:
            ff4 = (policy in ("ff4-experimental", "ff4-gain-experimental") and
                   spc_services.identify(bytes(ram), experimental=True) == spc_services.FF4_SCHEDULER)
            if policy == "ff4-gain-experimental" and ff4:
                try:
                    patched, dsp = ff4_gain.install(data, bytes(ram), dsp, regs)
                except ValueError as exc:
                    raise BuildError(f"FF4 gain for {path.name}: {exc}") from exc
                ram[:] = patched
                hook = spc_hook.HOOK_FULL
            elif policy == "ff4-experimental":
                hook = spc_services.install(ram, dsp, regs, experimental=True)
            else:
                hook = spc_services.install(ram, dsp, regs)
            if hook:
                gain = ff4 and policy == "ff4-gain-experimental"
                control_path = "ff4-service-gain" if gain else "ff4-service-fixed" if ff4 else "family-service"
                if ff4:
                    adapter = spc_native.Adapter(
                        spc_native.FF4_GAIN if gain else spc_native.FF4_SERVICE,
                        spc_services.FF4_SCHEDULER.name, 0)
        if not hook and not (adaptive or release):
            hook = spc_hook.install_driver_hook(ram, dsp, regs, **hook_options(policy))
            if hook:
                control_path = "hook-" + ("audio" if policy == "adaptive" else policy)
    apu = bytes(ram) + dsp + bytes(BLOCK_SIZE - len(dsp))
    profiles = spc_bands.song_profiles(bytes(ram), dsp) if hook == spc_hook.HOOK_FULL else b""
    secs = parse_song_secs(data)
    timeline = b""
    if pcm_spectrum:
        try:
            timeline = spc_timeline.build_spectrum(original_ram, original_dsp, regs, secs)
        except (OSError, ValueError, RuntimeError) as exc:
            raise BuildError(f"FFT spectrum for {path.name}: {exc}") from exc
    elif not release and hook != spc_hook.HOOK_FULL:
        timeline = spc_timeline.build(bytes(ram), dsp, regs, secs)
    return SpcInfo(regs, apu, title, game, artist, hook, ram_used, secs, profiles, timeline,
                   adapter.identifier if adapter else 0, adapter.volume if adapter else 0,
                   control_path, spc_timeline.SPECTRUM_KIND if pcm_spectrum else 0)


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


def _place(off: int, size: int, free: tuple[tuple[int, int], ...], *, bank_local: bool = True) -> int:
    """Place within one free range, optionally allowing linear bank crossings."""
    if bank_local and size > 0x10000:
        raise RomOverflow("bank-local blob exceeds 64 KB")
    while True:
        if bank_local and (off & 0xFFFF) + size > 0x10000:
            off = (off | 0xFFFF) + 1
            continue
        for lo, hi in free:
            if lo <= off and off + size <= hi:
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


def display_codec(blocks: list[tuple[int, bytes]]) -> int:
    """Return the dominant visible codec: 0=none, 2=LZSS, 3=Exomizer."""
    counts = {
        MODE_LZSS: sum(mode == MODE_LZSS for mode, _ in blocks),
        MODE_EXO: sum(mode == MODE_EXO for mode, _ in blocks),
    }
    if not counts[MODE_LZSS] and not counts[MODE_EXO]:
        return 0
    return MODE_EXO if counts[MODE_EXO] > counts[MODE_LZSS] else MODE_LZSS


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
        rec[7] = song.hook | (4 if song.control_path in
                             ("family-service", "ff4-service-fixed", "ff4-service-gain") else 0)
        rec[REC_NATIVE_OFFSET] = song.native
        rec[REC_NATIVE_VOL_OFFSET] = song.native_volume
        rec[8:40] = song.title.encode("ascii")
        label = compression_label(song.blocks).rjust(REC_LABEL_LEN)
        if len(label) > REC_LABEL_LEN:
            raise BuildError(f"compression label too long: {label!r}")
        rec[REC_LABEL_OFFSET:REC_LABEL_OFFSET + REC_LABEL_LEN] = label.encode("ascii")
        ram_text = f"SPC RAM USED {song.ram_kb}/64 KB".rjust(REC_RAM_LEN)
        rec[REC_RAM_OFFSET:REC_RAM_OFFSET + REC_RAM_LEN] = ram_text.encode("ascii")
        rec[REC_SECS_OFFSET:REC_SECS_OFFSET + 2] = song.secs.to_bytes(2, "little")
        rec[REC_CODEC_OFFSET] = display_codec(song.blocks)
        rec[REC_GAME_OFFSET:REC_GAME_OFFSET + 32] = song.game.encode("ascii")
        rec[REC_ARTIST_OFFSET:REC_ARTIST_OFFSET + 32] = song.artist.encode("ascii")

        def place_blob(payload: bytes, *, bank_local: bool = True) -> int:
            nonlocal off
            if payload in placed and (not bank_local or
                                      (placed[payload] & 0xFFFF) + len(payload) <= 0x10000):
                return placed[payload]
            off = _place(off, len(payload), m.free, bank_local=bank_local)
            addr = cpu_address(off)
            placed[payload] = addr
            blobs.append((off, payload))
            off += len(payload)
            return addr

        if song.profiles:
            rec[REC_PROF_OFFSET:REC_PROF_OFFSET + 3] = place_blob(song.profiles).to_bytes(3, "little")
        if song.timeline:
            stride = spc_timeline.SPECTRUM_BYTES if song.spectrum_kind == 1 else spc_timeline.ENTRY_BYTES
            if song.spectrum_kind not in (0, 1) or len(song.timeline) % stride:
                raise BuildError(f"invalid spectrum timeline for {song.path.name}")
            rec[REC_SPEC_OFFSET:REC_SPEC_OFFSET + 3] = place_blob(
                song.timeline, bank_local=song.spectrum_kind != 1).to_bytes(3, "little")
            entries = len(song.timeline) // stride
            rec[REC_SPEC_N_OFFSET:REC_SPEC_N_OFFSET + 2] = entries.to_bytes(2, "little")
            rec[REC_SPEC_KIND_OFFSET] = song.spectrum_kind
        for j, (mode, payload) in enumerate(song.blocks):
            addr = place_blob(payload) if mode != MODE_ZERO else 0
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


def _words(values: list[int]) -> bytes:
    return b"".join(v.to_bytes(2, "little") for v in values)


def write_assets(ocp_font: Path | None = None, defines: dict[str, int] | None = None,
                 n: int = SONG_MAX) -> None:
    lines = ["; Generated by tools/build_rom.py. Do not edit.", ""]
    lines.extend(f"{key} = {value}" for key, value in (defines or {}).items())
    if ocp_font is None:
        font = build_font_assets(FONT_DIR)
        _emit("font_chr", font.font_chr, lines)
        lines.append("font_end:")
        _emit("left_map", font.left_map, lines)
        _emit("right_map", font.right_map, lines)
        _emit("cgram", font.cgram, lines)
    else:
        try:
            glyphs = parse_plfont88_cp437(Path(ocp_font).read_text(encoding="utf-8", errors="replace"))
        except ValueError as e:
            raise BuildError(f"OCP font: {e}")
        _emit("font_chr", build_hires_font(ocp_ui.with_ui_glyphs(glyphs),
                                           ocp_ui.build_bar_tiles()), lines)
        lines.append("font_end:")
        _emit("cgram", ocp_ui.cgram_bytes(), lines)
    lines.append("cgram_end:")
    if ocp_font is None:
        _emit("ct_fill_tab", preset_table_bytes(FILL_PRESETS), lines)
        _emit("ct_shadow_tab", preset_table_bytes(SHADOW_PRESETS), lines)
        _emit("ct_back_tab", preset_table_bytes(BACKDROP_PRESETS), lines)
        hand = build_hand_assets(ASSET_DIR / "HandCursor.png")
        _emit("hand_chr", hand.hand_chr, lines)
        lines.append("hand_chr_end:")
        _emit("obj_cgram", hand.obj_cgram, lines)
        lines.append("obj_cgram_end:")
    # Empty playlist slots still need numbers when a ROM contains fewer than 64 songs.
    _emit("numtext", NUMBER_TEXT if ocp_font is None else NUMBER_TEXT[:max(n, 64) * 4], lines)
    _emit("zero_byte", b"\x00", lines)
    if ocp_font is not None:
        pal1, pal2 = ocp_ui.style_palette_words()
        _emit("style_pal1", _words(pal1), lines)
        _emit("style_pal2", _words(pal2), lines)
        _emit("tpl_rows", ocp_ui.template_bytes(), lines)
        tile_base, _ = ocp_ui.bar_tables()
        _emit("bar_tile_base", tile_base, lines)
        _emit("bar_mul5", _words(ocp_ui.bar_multipliers(5)), lines)
        _emit("bar_mul6", _words(ocp_ui.bar_multipliers(6)), lines)
        _emit("band_shift", spc_bands.shift_table(), lines)
        _emit("band_att", spc_bands.attenuation_table(), lines)
        _emit("band_generic", spc_bands.generic_profile(), lines)
        _emit("timeline_steps", _words(list(spc_timeline.SPECTRUM_STEPS)), lines)
        try:
            bios_font, bios_pairs, bios_screen, bios_animation = build_bios_assets()
            bios_art = build_bios_art()
        except (OSError, ValueError) as e:
            raise BuildError(f"BIOS assets: {e}") from e
        _emit("bios_font", bios_font, lines)
        _emit("bios_pairs", bios_pairs, lines)
        lines.append("bios_pairs_end:")
        _emit("bios_screen", bios_screen, lines)
        _emit("bios_art", bios_art, lines)
        _emit("bios_animation", bios_animation, lines)
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    (BUILD_DIR / "assets.s").write_text("\n".join(lines) + "\n")


def assemble(n: int, tass: str, asm_path: Path = ASM_MAIN, header: bytes = SHIPPING_HEADER,
             ocp_font: Path | None = None, defines: dict[str, int] | None = None) -> bytes:
    write_assets(ocp_font, defines, n)
    out = BUILD_DIR / f"main_{n}.bin"
    # 64tass prints its banner to stdout; capture it so the JSON on stdout stays clean.
    proc = subprocess.run(
        [tass, "--m65816", "-b", "-D", f"SONG_COUNT={n}", "-o", str(out), str(asm_path)],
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
    if code[0x7FC0:0x7FC0 + len(header)] != header:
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
    if args.hook_policy in ("release", "adaptive", "native-experimental", "ff4-experimental",
                            "ff4-gain-experimental") and not args.ocp_font:
        raise BuildError(f"the {args.hook_policy} control policy requires the OCP player (--ocp-font)")
    m = MAPS[args.mode]
    if args.ocp_font:
        # Reserve the embedded runner and Mode 7 payloads in the first 4 MB.
        m = replace(m, free=((REC_BASE, trex_assets.ROM_OFFSET),) + m.free[1:])
    files = collect_files(args.inputs)
    if not files:
        raise BuildError("no SPC files given")
    exo = args.exomizer or shutil.which("exomizer")
    if args.codec in ("auto", "exomizer") and not exo:
        raise BuildError("exomizer not found; install it or pass --exomizer PATH")
    tass = args.tass or shutil.which("64tass")

    pcm_spectrum = bool(args.ocp_font)
    if args.hook_policy == "release" and not spc_accurate.IPL_FILE.exists():
        pcm_spectrum = False
        print("warning: no local IPL; prerecorded FFT spectrum is unavailable", file=sys.stderr)
    elif args.hook_policy == "release":
        try:
            spc_accurate.ipl_rom()
            spc_accurate.library()
        except (OSError, ValueError, RuntimeError) as exc:
            raise BuildError(f"FFT spectrum setup: {exc}") from exc
    parsed = []
    skipped: list[str] = []
    with ProcessPoolExecutor(max_workers=min(4, os.cpu_count() or 1)) as pool:
        outcomes = list(pool.map(_parse_worker, [(f, args.hook_policy, pcm_spectrum) for f in files]))
    for f, (info, error) in zip(files, outcomes):
        if error is not None:
            skipped.append(f.name)
            print(f"warning: skipping {error}", file=sys.stderr)
            continue
        parsed.append((f, info))
    if not parsed:
        raise BuildError("no valid SPC files given")
    uncontrolled_excluded = []
    if args.require_controls:
        uncontrolled_excluded = [f.name for f, info in parsed if not (info.hook or info.native)]
        parsed = [(f, info) for f, info in parsed if info.hook or info.native]
        if uncontrolled_excluded:
            print(f"excluding {len(uncontrolled_excluded)} songs without accepted controls",
                  file=sys.stderr)
        if not parsed:
            raise BuildError("no songs passed the required control checks")

    unique = {b for _, info in parsed for b in split_blocks(info.apu) if any(b)}
    encoded = encode_unique_blocks(unique, args.codec, exo)
    songs = []
    for f, info in parsed:
        chosen = [choose_block(b, args.codec, encoded.get(b, {})) for b in split_blocks(info.apu)]
        songs.append(Song(f, info.title, info.regs, chosen, info.hook,
                          (info.ram_used + 512) // 1024, info.secs,
                          info.game, info.artist, info.profiles, info.timeline,
                          info.native, info.native_volume, info.control_path, info.spectrum_kind))

    total = len(songs)
    fit = max_fitting(songs, m)
    if fit == 0:
        raise BuildError("not even the first song fits in the ROM")
    rejected = total - fit
    result = {
        "status": "ok",
        "mode": m.name,
        "fft_spectrum": pcm_spectrum if args.ocp_font else None,
        "songs_total": total,
        "songs_included": fit,
        "songs_rejected": rejected,
        "first_rejected": songs[fit].path.name if rejected else None,
        "skipped_invalid": skipped,
        "uncontrolled_excluded": uncontrolled_excluded,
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
    result["control_paths"] = {
        "native": sum(s.native not in (0, spc_native.FF4_SERVICE, spc_native.FF4_GAIN)
                      for s in chosen_songs),
        "hook": sum(s.hook != 0 for s in chosen_songs),
        "uncontrolled": sum(s.native == 0 and s.hook == 0 for s in chosen_songs),
    }
    result["control_details"] = {
        path: sum(s.control_path == path for s in chosen_songs)
        for path in sorted({s.control_path for s in chosen_songs})
    }
    if args.dry_run:
        return result

    if not tass:
        raise BuildError("64tass not found; install it or pass --tass PATH")
    ocp_font = Path(args.ocp_font) if args.ocp_font else None
    if ocp_font is not None and not ocp_font.is_file():
        raise BuildError(f"OCP font not found: {ocp_font}")
    asm_path, header = (ASM_OCP, OCP_HEADER) if ocp_font else (ASM_MAIN, SHIPPING_HEADER)
    defines = None
    if ocp_font:
        gfx_payload, gfx_offsets = gfx_scene.load_payload()
        defines = gfx_scene.assembler_defines(cpu_address(GFX_OFF), gfx_offsets)
        try:
            runner_payload = trex_assets.build_payload(tass)
        except (OSError, ValueError, ImportError) as e:
            raise BuildError(f"T-Rex assets: {e}") from e
    code = assemble(fit, tass, asm_path, header, ocp_font, defines)
    if ocp_font:
        blobs.append((GFX_OFF, gfx_payload))
        blobs.append((trex_assets.ROM_OFFSET, runner_payload))
    rom = compose_rom(code, records, blobs, m)
    if args.out:
        out = Path(args.out)
    else:
        name = m.output.replace("SPCPlayer224", "OCPExperimental") if ocp_font else m.output
        out = BUILD_DIR / name
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(rom)
    if ocp_font:
        for name in ("LICENSE", "LICENSE.chromium"):
            shutil.copyfile(trex_assets.SOURCE / "assets/upstream" / name,
                            out.parent / f"T-Rex-{name}")
    result["output"] = str(out)
    return result


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("inputs", nargs="+", help="SPC files or folders")
    ap.add_argument("--out", help="output .sfc path")
    ap.add_argument("--mode", default="hirom", choices=["hirom", "exhirom"])
    ap.add_argument("--codec", default="auto", choices=CODECS)
    ap.add_argument("--hook-policy", default="safe",
                    choices=["safe", "release", "audio", "adaptive", "native-experimental", "ff4-experimental",
                             "ff4-gain-experimental"],
                    help="driver hook gate: release (known FF6 revision and admitted FF4 snapshots; "
                         "optional local IPL for FFT), safe (control registers, hook_sites.json) or "
                         "audio (experimental: audible match, hook_sites_audio.json) or "
                         "adaptive (revision-locked native/scheduler controls or owned runtime), "
                         "native-experimental (opt-in Kart/Fox reset-only native uploaders), "
                         "ff4-experimental (add per-song-gated fixed-gain FF4 services), "
                         "ff4-gain-experimental (only accepted FF4 snapshots get adjustable gain)")
    ap.add_argument("--fit-first", action="store_true",
                    help="build with the first songs that fit instead of failing")
    ap.add_argument("--require-controls", action="store_true",
                    help="exclude songs without switching controls (native-experimental includes reset-only)")
    ap.add_argument("--dry-run", action="store_true", help="report capacity only")
    ap.add_argument("--exomizer", help="path to the exomizer binary")
    ap.add_argument("--tass", help="path to the 64tass binary")
    ap.add_argument("--ocp-font", help="build the experimental OCP ROM using this font8x8.inc.c")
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
