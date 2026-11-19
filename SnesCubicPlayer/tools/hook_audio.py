"""Audio check for driver hooks (the experimental build's gate).

For each song, every candidate port-0 read site is hooked in turn, and the hooked song's audio is
compared with the unhooked song's over AUDIO_SECS of playback (snes_spc output). Both runs are
reduced to 10 ms RMS envelopes in dB, and the metrics are:

- level_db: mean absolute dB error over the blocks where the unhooked song is audible;
- corr: Pearson correlation of the envelopes smoothed to 100 ms;
- stall_s: the longest run of audible-in-unhooked, silent-in-hooked time (a stalled driver);
- drift_ms: the largest timing offset between the runs (see drift_ms).

A candidate passes when the exchange check (exchange_ok, spc_accurate.accept) and verdict() both
accept it.

Usage: python3 tools/hook_audio.py SONG_DIR OUT.json [--table TABLE.json] [--secs 30] [--tries 8]
"""

from __future__ import annotations

import argparse
import array
import json
import math
import sys
from multiprocessing import Pool
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import spc_accurate  # noqa: E402
import spc_hook  # noqa: E402
import spc_probe  # noqa: E402

AUDIO_TABLE = Path(__file__).resolve().parent / "hook_sites_audio.json"
BLOCK = 640                                       # 10 ms of stereo audio at 32 kHz (shorts)
SMOOTH = 10                                       # blocks per 100 ms for the correlation
FLOOR_DB = -60.0                                  # envelope level counted as silence
AUDIO_SECS = 120                                  # 30 s missed drift and divergence that show by 120 s
DEFAULT_TRIES = 8
DRIFT_MARGIN = 0.01                               # correlation a non-zero lag must beat lag 0 by
LEVEL_MAX_DB = 1.0                                # verdict limits (see verdict)
CORR_MIN = 0.95
STALL_MAX_S = 0.0
DRIFT_MAX_MS = 50.0


def envelope(pcm: bytes) -> list[float]:
    """Mean-square level of each 10 ms block, in dB."""
    samples = array.array("h")
    samples.frombytes(pcm)
    levels = []
    for start in range(0, len(samples) - BLOCK + 1, BLOCK):
        power = sum(x * x for x in samples[start:start + BLOCK]) / BLOCK
        levels.append(10 * math.log10((power + 1.0) / 32768**2))
    return levels


def _pearson(xs: list[float], ys: list[float]) -> float:
    n = len(xs)
    mx, my = sum(xs) / n, sum(ys) / n
    sxy = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    sxx = sum((x - mx) ** 2 for x in xs)
    syy = sum((y - my) ** 2 for y in ys)
    if sxx == 0 or syy == 0:
        return 0.0
    return sxy / math.sqrt(sxx * syy)


def drift_ms(plain: list[float], hooked: list[float]) -> float:
    """Largest timing offset between the two runs: per 5 s window, the lag (within +-200 ms) that
    best aligns the 10 ms envelopes. A lag counts only when it beats lag 0 clearly; a steady tone
    matches at every lag, and then the offset is not measurable. A driver that runs a little
    slower or faster drifts here even when its level and 100 ms envelope still match."""
    n = min(len(plain), len(hooked))
    window, reach = 500, 20
    worst = 0
    for start in range(reach, n - window - reach, window):
        ref = plain[start:start + window]
        at_zero = _pearson(ref, hooked[start:start + window])
        best_lag, best = 0, at_zero + DRIFT_MARGIN
        for lag in range(-reach, reach + 1):
            r = _pearson(ref, hooked[start + lag:start + lag + window])
            if r > best:
                best_lag, best = lag, r
        worst = max(worst, abs(best_lag))
    return worst * 10.0


def similarity(plain: list[float], hooked: list[float]) -> dict:
    """Metrics of a hooked envelope against the unhooked one (see the module docstring)."""
    n = min(len(plain), len(hooked))
    p, h = plain[:n], hooked[:n]
    audible = [i for i in range(n) if p[i] > FLOOR_DB]
    if not audible:
        return {"level_db": 0.0, "corr": 1.0, "stall_s": 0.0, "drift_ms": 0.0, "silent_plain": True}
    level = sum(abs(p[i] - h[i]) for i in audible) / len(audible)
    groups = n // SMOOTH
    ps = [sum(p[g * SMOOTH:(g + 1) * SMOOTH]) / SMOOTH for g in range(groups)]
    hs = [sum(h[g * SMOOTH:(g + 1) * SMOOTH]) / SMOOTH for g in range(groups)]
    stall = run = 0
    for i in range(n):
        run = run + 1 if p[i] > FLOOR_DB and h[i] <= FLOOR_DB else 0
        stall = max(stall, run)
    return {"level_db": round(level, 3), "corr": round(_pearson(ps, hs), 4),
            "stall_s": round(stall * 0.01, 3), "drift_ms": drift_ms(p, h), "silent_plain": False}


def audio_envelope(ram: bytes, dsp: bytes, regs: bytes, secs: int, *, start: int = 0) -> list[float]:
    spc = spc_accurate.file_from_parts(ram, dsp, regs)
    with spc_accurate.Emulator(spc) as emu:
        remaining = start
        while remaining > 0:
            clocks = min(remaining, spc_accurate.CLOCKS_PER_FRAME)
            emu.frame(clocks)
            remaining -= clocks
        pcm = b"".join(emu.frame_audio() for _ in range(secs * 60))
    return envelope(pcm)


def measure(plain_ram: bytes, hooked_ram: bytes, dsp: bytes, regs: bytes,
            secs: int = AUDIO_SECS) -> dict:
    """The metrics of a hooked song against the unhooked song, over `secs` of playback."""
    return similarity(audio_envelope(plain_ram, dsp, regs, secs),
                      audio_envelope(hooked_ram, dsp, regs, secs))


def verdict(metrics: dict) -> bool:
    """True when the hooked song sounds like the unhooked one: its level, envelope and timing
    match, and it never falls silent. A song that is silent to begin with is not accepted."""
    return (not metrics["silent_plain"] and metrics["level_db"] <= LEVEL_MAX_DB
            and metrics["corr"] >= CORR_MIN and metrics["stall_s"] <= STALL_MAX_S
            and metrics["drift_ms"] <= DRIFT_MAX_MS)


def exchange_ok(hooked_ram: bytes, dsp: bytes, regs: bytes) -> bool:
    """The hooked song still switches tracks: the DSP exchanges echo and the IPL handshake appears
    (spc_accurate.accept). The audio can match while a hook breaks switching, so this is required."""
    return spc_accurate.accept(spc_accurate.file_from_parts(hooked_ram, dsp, regs))["passed"]


def audible_gate(plain_ram: bytes, hooked_ram: bytes, dsp: bytes, regs: bytes) -> bool:
    """The install_driver_hook gate for the experimental build: switching works, and the audio
    matches (30 s per candidate). The cheap exchange check runs first."""
    return exchange_ok(hooked_ram, dsp, regs) and verdict(measure(plain_ram, hooked_ram, dsp, regs))


def audio_table() -> dict:
    """The experimental build's site table (see build_table). Empty when the file is missing."""
    return json.loads(AUDIO_TABLE.read_text()) if AUDIO_TABLE.exists() else {}


def _recorder(slot: dict, secs: int):
    """A gate for install_driver_hook that measures the candidate and never installs it."""
    def gate(plain_ram: bytes, hooked_ram: bytes, dsp: bytes, regs: bytes) -> bool:
        metrics = measure(plain_ram, hooked_ram, dsp, regs, secs)
        slot["fit"] = True
        slot.update(metrics)
        slot["exchange"] = exchange_ok(hooked_ram, dsp, regs)
        slot["pass"] = slot["exchange"] and verdict(metrics)
        return False
    return gate


def study(args: tuple[str, int, int]) -> dict:
    path, secs, tries = args
    data = Path(path).read_bytes()
    ram = bytearray(data[0x100:0x10100])
    ram[0xFFC0:0x10000] = data[0x101C0:0x10200]      # as build_rom.parse_spc does
    dsp = bytes(data[0x10100:0x10180])
    regs = bytes(data[0x25:0x2C])
    probe = spc_probe.run(spc_probe.image_from_parts(bytes(ram), dsp, regs), spc_hook.PROBE_CYCLES)
    result = {"file": Path(path).name, "halted": bool(probe["halted"]), "candidates": []}
    if probe["halted"]:
        return result
    for addr in spc_hook.hot_sites(ram, probe)[:tries]:
        slot = {"site": addr, "key": spc_hook.site_key(ram, addr), "fit": False}
        spc_hook.install_driver_hook(bytearray(ram), dsp, regs, probe=probe, site=addr,
                                     gate=_recorder(slot, secs))
        result["candidates"].append(slot)
    return result


def build_table(rows: list[dict]) -> dict:
    """The site table for the experimental build: the first passing candidate of each driver key.
    The build still checks every song with audible_gate, so a key only chooses the site to try."""
    table = {}
    for row in rows:
        for c in row["candidates"]:
            if c.get("pass") and c["key"] not in table:
                table[c["key"]] = {
                    "read": f"${c['site']:04X} ({row['file']})",
                    "verified": (f"audio: level {c['level_db']} dB, corr {c['corr']}, "
                                 f"drift {c['drift_ms']} ms over {AUDIO_SECS} s"),
                }
    return dict(sorted(table.items()))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("songs", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--table", type=Path, help="also write the experimental site table here")
    parser.add_argument("--secs", type=int, default=AUDIO_SECS)
    parser.add_argument("--tries", type=int, default=DEFAULT_TRIES)
    parser.add_argument("--jobs", type=int, default=10)
    args = parser.parse_args()
    paths = sorted(str(p) for p in args.songs.glob("*.spc"))
    with Pool(args.jobs) as pool:
        rows = pool.map(study, [(p, args.secs, args.tries) for p in paths])
    args.out.write_text(json.dumps(rows, indent=1))
    fitted = sum(1 for r in rows for c in r["candidates"] if c["fit"])
    passed = sum(1 for r in rows for c in r["candidates"] if c.get("pass"))
    print(f"songs {len(rows)} candidates fitted {fitted} passed {passed} -> {args.out}")
    if args.table:
        table = build_table(rows)
        args.table.write_text(json.dumps(table, indent=2) + "\n")
        print(f"table {len(table)} keys -> {args.table}")


if __name__ == "__main__":
    main()
