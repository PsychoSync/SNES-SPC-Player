"""Revision-locked FF4 gain research and explicitly opted-in, snapshot-gated ROM service."""

from __future__ import annotations

import argparse
import array
import hashlib
import json
import math
from pathlib import Path

import hook_audio
import spc_accurate as accurate
import spc_archive
import spc_experiments as experiments
import spc_hook as hook
import spc_services as services

GLOBALS = (0x0C, 0x1C, 0x2C, 0x3C)
WRITER = 0x10E9
WRITER_BYTES = bytes.fromhex("cb f2 c4 f3")
GLOBAL_CALLS = ((0x0819, 0), (0x081E, 1), (0x0846, 0), (0x084B, 1),
                (0x087D, 2), (0x0882, 3), (0x10A6, 2), (0x10AB, 3))
ACCEPTED_SNAPSHOTS = frozenset({
    "5095820d3e68846f73f1ffa381475878d72c501ded36315008d8b3bc3abd0456",
    "c6c30dc2502a2852a2c0440f6c7b863ff03c7fd99788a12724207613f0137638",
    "f3e326ee1af73c7b0b60d5002ed3aae2bd71c740323c8d8f22dbd6b662a2eaea",
    "b6526736d34e445a304138376e789cc2d46cae30a9abb352848edf27745c106a",
    "0a6a7c7267356b7d9b03961217813c3f44f7f4bc1ce1504e3889da6992e2abd5",
    "21e39206d04a3577bf79b33388a4696f04c50680f88d837f8a1b04a62cd82720",
    "dd0a37357fe0c9eab5e646b8be2c111cb9dac26bf880ea26b6579e43d9db5dc5",
    "2bb5fc36cb0660db3480148b0e9ca7443a3f6cf0ffd3b0dddbbcf5c3d4f1afad",
})


def scaled(value: int, level: int) -> int:
    if not 0 <= value <= 255 or not 0 <= level <= 16:
        raise ValueError("gain requires a byte and a level in 0..16")
    signed = value if value < 128 else value - 256
    magnitude = abs(signed) * level // 16
    return (-magnitude if signed < 0 else magnitude) & 255


def units(ram: bytes, dsp: bytes, covered: list[tuple[int, int]], *, muted: bool = False) -> list:
    site = services.FF4_SCHEDULER.site
    if covered != [(site, 2), (site + 2, 2)] or ram[site:site + 4] != bytes.fromhex("f8 00 d8 8f"):
        raise ValueError("FF4 gain requires the exact neutralized scheduler entry")
    base = hook._trampoline(ram, covered, fast_idle=True)
    entry = base.index(("label", "tramp")) + 1
    # The idle path produces native X=0/Z=1 and $8F=0 without another displaced read.
    # Both short branches enter "service" immediately after this contiguous sequence.
    base[entry:entry + 3] = [("seq", [
        ("raw", bytes.fromhex("f8 f4 d0 08 e3 f7 05 d8 8f")),
        ("abs", hook.JMP, site + 4),
    ])]
    a = hook._Asm()
    for name, value in [("gain_level", 0 if muted else 16), ("gain_last", 0), ("gain_raw", 0),
                        ("gain_low", 0), ("gain_product", 0)]:
        a.label(name)
        a.raw(value)
    for index, register in enumerate(GLOBALS):
        a.label(f"gain_shadow_{index}")
        a.raw(dsp[register])
    for unit in base:
        if unit == ("label", "nonzero"):
            a.label("nonzero")
            a.raw(0x68, 0x80)
            a.branch(0x90, "gain_not_command")
            a.raw(0x68, 0x91)
            a.branch(0xB0, "gain_not_command")
            a.ins(0x65, "gain_last")
            a.branch(0xF0, "gain_ack")
            a.raw(0x2D)
            a.ins(0xE5, "gain_level")
            a.raw(0x68, 16)
            a.branch(0xD0, "gain_initialized")
            a.ins(0xE5, 0xF2)
            a.ins(0xC5, "save_dsp")
            for index, register in enumerate(GLOBALS):
                a.raw(0x8F, register, 0xF2)
                a.ins(0xE5, 0xF3)
                a.ins(0xC5, f"gain_shadow_{index}")
            a.ins(0xE5, "save_dsp")
            a.ins(0xC5, 0xF2)
            a.label("gain_initialized")
            a.raw(0xAE)
            a.ins(0xC5, "gain_last")
            a.raw(0x28, 0x1F)
            a.ins(0xC5, "gain_level")
            a.raw(0xCD, 1, 0x68, 16)
            a.branch(0xF0, "gain_routes_full")
            a.raw(0xCD, 4, 0x68, 8)
            a.branch(0xD0, "gain_routes_zero")
            a.raw(0xCD, 7)
            a.ins(hook.JMP, "gain_routes_full")
            a.label("gain_routes_zero")
            a.raw(0x68, 0)
            a.branch(0xD0, "gain_routes_full")
            a.raw(0xCD, 10)
            a.label("gain_routes_full")
            for index in range(4):
                a.ins(0xF5, f"gain_routes_{index}")
                for site, which in GLOBAL_CALLS:
                    if which == index:
                        a.ins(0xC5, site + 1)
                a.raw(0x3D)
                a.ins(0xF5, f"gain_routes_{index}")
                for site, which in GLOBAL_CALLS:
                    if which == index:
                        a.ins(0xC5, site + 2)
                a.raw(0x1D)
            a.raw(0x6D)  # The existing exchange saves A/X/PSW, not Y.
            a.ins(0xE5, 0xF2)
            a.ins(0xC5, "save_dsp")
            for index, register in enumerate(GLOBALS):
                a.ins(0xE5, f"gain_shadow_{index}")
                a.ins(0x3F, "gain_scale")
                a.raw(0x8F, register, 0xF2)
                a.raw(0xC4, 0xF3)
            a.ins(0xE5, "save_dsp")
            a.ins(0xC5, 0xF2)
            a.raw(0xEE)
            a.ins(0xE5, "gain_last")
            a.label("gain_ack")
            a.ins(0xC5, 0xF4)
            a.ins(0xE5, 0xF5)
            a.ins(0xC5, 0xF6)
            a.ins(hook.JMP, "restore")
            a.label("gain_not_command")
        else:
            a.units.append(unit)
    for index in range(4):
        a.label(f"gain_writer_partial_{index}")
        a.raw(0xCB, 0xF2, 0x0D, 0x6D)
        a.ins(0xC5, f"gain_shadow_{index}")
        a.ins(0x3F, "gain_scale_partial")
        a.raw(0xC4, 0xF3, 0xEE)
        a.ins(0xE5, f"gain_shadow_{index}")
        a.raw(0x8E, 0x6F)
        a.label(f"gain_writer_half_{index}")
        a.raw(0xCB, 0xF2, 0x0D)
        a.ins(0xC5, f"gain_shadow_{index}")
        a.raw(0x68, 0x80)
        a.branch(0x90, f"gain_half_positive_{index}")
        a.raw(0x7C, 0x88, 0)
        a.ins(hook.JMP, f"gain_half_write_{index}")
        a.label(f"gain_half_positive_{index}")
        a.raw(0x5C)
        a.label(f"gain_half_write_{index}")
        a.raw(0xC4, 0xF3)
        a.ins(0xE5, f"gain_shadow_{index}")
        a.raw(0x8E, 0x6F)
        a.label(f"gain_writer_mute_{index}")
        a.ins(0xC5, f"gain_shadow_{index}")
        a.raw(0xCB, 0xF2, 0x8F, 0, 0xF3, 0x6F)
    a.label("gain_scale")
    a.ins(0xC5, "gain_raw")
    a.ins(0xE5, "gain_level")
    a.raw(0x68, 16)
    a.branch(0xD0, "gain_partial")
    a.ins(0xE5, "gain_raw")
    a.raw(0x6F)
    a.label("gain_scale_partial")
    a.ins(0xC5, "gain_raw")
    a.label("gain_partial")
    a.ins(0xE5, "gain_raw")
    a.branch(0x10, "gain_magnitude")
    a.raw(0x48, 0xFF, 0xBC)
    a.label("gain_magnitude")
    a.raw(0xFD)
    a.ins(0xE5, "gain_level")
    a.raw(0xCF, 0x5C, 0x5C, 0x5C, 0x5C)
    a.ins(0xC5, "gain_low")
    a.raw(0xDD, 0x9F)
    a.ins(0x05, "gain_low")
    a.ins(0xC5, "gain_product")
    a.ins(0xE5, "gain_raw")
    a.branch(0x10, "gain_positive")
    a.ins(0xE5, "gain_product")
    a.raw(0x48, 0xFF, 0xBC, 0x6F)
    a.label("gain_positive")
    a.ins(0xE5, "gain_product")
    a.raw(0x6F)
    for index in range(4):
        a.label(f"gain_routes_{index}")
        a.units.append(("seq", [("abs", 0, WRITER),
                                ("abs", 0, f"gain_writer_partial_{index}"),
                                ("abs", 0, f"gain_writer_half_{index}"),
                                ("abs", 0, f"gain_writer_mute_{index}")]))
    return a.units


def candidate(ram: bytes, dsp: bytes, regs: bytes, *, muted: bool = False
              ) -> tuple[bytes, dict[str, int]] | None:
    if services.identify(ram, experimental=True) != services.FF4_SCHEDULER:
        return None
    if ram[WRITER:WRITER + 4] != WRITER_BYTES:
        return None
    profile = services.FF4_SCHEDULER
    probe = hook.spc_probe.run(hook.spc_probe.image_from_parts(ram, dsp, regs), hook.PROBE_CYCLES)
    if probe["halted"]:
        return None
    walk = hook._walk(ram, regs[0] | regs[1] << 8, regs[6])
    targets = set(walk.targets) | set(probe["targets"])
    trial = bytearray(ram)
    for address, expected, replacement in profile.neutral_reads:
        if trial[address:address + len(expected)] != expected:
            return None
        trial[address:address + len(expected)] = replacement
    covered = hook.covered_instructions(trial, profile.site, targets)
    writer = hook.covered_instructions(ram, WRITER, targets)
    if covered is None or writer != [(WRITER, 2), (WRITER + 2, 2)]:
        return None
    if any(ram[site:site + 3] != bytes.fromhex("3f e9 10")
           or site + 1 in targets or site + 2 in targets for site, _ in GLOBAL_CALLS):
        return None
    reserved = hook._reserved(ram, dsp, walk) | set(range(profile.start, profile.end))
    free = sorted(hook._free_runs(ram, reserved, probe.get("free", [])),
                  key=lambda run: -run[1])
    labels: dict[str, int] = {}
    placed = hook._place(units(trial, dsp, covered, muted=muted),
                         [run for run in free if run[1] >= hook.MIN_RUN], addresses=labels)
    if placed is None:
        return None
    pieces, entry = placed
    for base, data in pieces:
        trial[base:base + len(data)] = data
    trial[profile.site:profile.site + 3] = bytes([hook.JMP]) + entry.to_bytes(2, "little")
    if muted:
        for site, index in GLOBAL_CALLS:
            trial[site:site + 3] = bytes([0x3F]) + labels[f"gain_writer_mute_{index}"].to_bytes(2, "little")
    return bytes(trial), labels


def install(data: bytes, ram: bytes, dsp: bytes, regs: bytes) -> tuple[bytes, bytes]:
    """Only validated snapshots may enter the isolated ROM policy; start safely muted."""
    if hashlib.sha256(data).hexdigest() not in ACCEPTED_SNAPSHOTS:
        raise ValueError("FF4 snapshot has not passed both aged gain/audio gates")
    normalized, _ = spc_archive.snapshot(data)
    if ram != normalized or dsp != data[0x10100:0x10180] or regs != data[0x25:0x2C]:
        raise ValueError("FF4 gain input parts differ from the validated snapshot")
    built = candidate(ram, dsp, regs, muted=True)
    if built is None:
        raise ValueError("accepted FF4 snapshot failed revision or protected-placement checks")
    muted_dsp = bytearray(dsp)
    for register in GLOBALS:
        muted_dsp[register] = 0
    return built[0], bytes(muted_dsp)


def set_gain(emu: accurate.Emulator, level: int, *,
             inputs: experiments.Inputs | None = None) -> int:
    if not 0 <= level <= 16:
        raise ValueError("gain level must be in 0..16")
    command = 0x80 | level
    token = (emu.read_port(2) + 1) & 255
    write = inputs.write_port if inputs is not None else emu.write_port
    write(1, token)
    write(0, command)
    spent = 0
    try:
        while spent < 16384:
            emu.frame(32)
            spent += 32
            if emu.read_port(0) == command and emu.read_port(2) == token:
                return spent
        raise TimeoutError(f"FF4 gain {level} was not acknowledged within 16384 clocks")
    finally:
        write(0, 0)


def pcm(image: bytes, level: int, start: int, seconds: int, *, reference: bool = False) -> bytes:
    with accurate.Emulator(image) as emu:
        emu.write_port(0, 0)
        emu.write_port(3, 0)
        experiments.advance(emu, start)
        if reference:
            emu.gain_reference(level)
            spent = 0
        else:
            spent = set_gain(emu, level)
        experiments.advance(emu, 16384 - spent)
        experiments.advance(emu, accurate.CLOCKS_PER_FRAME * 15)
        return b"".join(emu.frame_audio() for _ in range(seconds * 60))


def rms(data: bytes) -> float:
    samples = array.array("h")
    samples.frombytes(data)
    if not samples:
        raise ValueError("empty PCM capture")
    return math.sqrt(sum(x * x for x in samples) / len(samples))


def study(data: bytes, start: int, seconds: int) -> dict:
    ram, _ = spc_archive.snapshot(data)
    dsp = data[0x10100:0x10180]
    regs = data[0x25:0x2C]
    result = {"snapshot_sha256": hashlib.sha256(data).hexdigest(),
              "control_authorized": False, "outcome": "rejected",
              "start_clocks": start, "audio_seconds": seconds}
    built = candidate(ram, dsp, regs)
    if built is None:
        result.update(outcome="skipped", reason="no exact FF4 revision or protected placement")
        return result
    patched, labels = built
    image = accurate.file_from_parts(patched, dsp, regs)
    result["labels"] = labels
    result["patched_sha256"] = hashlib.sha256(image).hexdigest()
    result["active_audio"] = services.measure_active(ram, patched, dsp, regs, seconds, start=start)
    protocol = []
    with accurate.Emulator(image) as emu:
        emu.write_port(0, 0)
        emu.write_port(3, 0)
        experiments.advance(emu, start)
        inputs = experiments.Inputs(emu)
        state = emu.state()
        shadow_addresses = {labels[f"gain_shadow_{i}"]: i for i in range(4)}
        shadow = [state[0x100 + labels[f"gain_shadow_{i}"]] for i in range(4)]
        current_level = state[0x100 + labels["gain_level"]]
        initialized = state[0x100 + labels["gain_last"]] != 0
        result["global_initial_state"] = {"shadow": list(shadow), "level": current_level,
                                         "initialized": initialized}
        emu.log_start()
        for level in range(17):
            clocks = set_gain(emu, level, inputs=inputs)
            experiments.advance(emu, accurate.CLOCKS_PER_FRAME * 2)
            state = emu.state()
            shadows = [state[0x100 + labels[f"gain_shadow_{i}"]] for i in range(4)]
            actual = [state[0x10100 + reg] for reg in GLOBALS]
            protocol.append({"level": level, "clocks": clocks, "shadow": shadows,
                             "actual": actual,
                             "expected": [scaled(v, level) for v in shadows] if level != 16 else None,
                             "native_routes": all(
                                 state[0x100 + site:0x100 + site + 3] == bytes.fromhex("3f e9 10")
                                 for site, _ in GLOBAL_CALLS)})
        for level in (8, 0, 16):
            set_gain(emu, level, inputs=inputs)
            if level == 16:
                recovery = b"".join(emu.frame_audio() for _ in range(60))
            else:
                experiments.advance(emu, accurate.CLOCKS_PER_FRAME * 60)
        result["recovery_rms"] = rms(recovery)
        mismatches = global_writes = native_shadow_writes = voice_writes = 0
        level_writes = [0] * 17
        audit_events = []
        for _clock, kind, address, value in emu.log_events():
            if kind == "ram-write":
                if address == labels["gain_level"]:
                    current_level = value
                    audit_events.append([_clock, kind, address, value])
                elif address == labels["gain_last"]:
                    initialized = value != 0
                    audit_events.append([_clock, kind, address, value])
                elif address in shadow_addresses:
                    shadow[shadow_addresses[address]] = value
                    native_shadow_writes += int(initialized)
                    audit_events.append([_clock, kind, address, value])
            elif kind == "dsp" and address in GLOBALS:
                audit_events.append([_clock, kind, address, value])
                global_writes += 1
                level_writes[current_level] += 1
                if current_level == 16:
                    shadow[GLOBALS.index(address)] = value
                elif value != scaled(shadow[GLOBALS.index(address)], current_level):
                    mismatches += 1
            elif kind == "dsp" and address & 15 in (0, 1):
                voice_writes += 1
        result["global_write_audit"] = {
            "writes": global_writes, "mismatches": mismatches, "dropped": emu.log_dropped,
            "native_shadow_writes": native_shadow_writes, "voice_writes": voice_writes,
            "level_writes": level_writes}
        result["global_write_events"] = audit_events
        emu.log_stop()
        emu.trace_start()
        telemetry = []
        for index in range(16):
            if index in (0, 8):
                set_gain(emu, 0 if index == 0 else 8, inputs=inputs)
            voice, command = index % 8, 0xC0 + index
            for port, value in ((1, voice * 16 + 0x88), (2, voice * 16 + 0x89), (3, command)):
                inputs.write_port(port, value)
            clocks = experiments.wait(emu, ((3, command),), "gain telemetry")
            telemetry.append({"voice": voice, "clocks": clocks, "envx": emu.read_port(1),
                              "outx": emu.read_port(2)})
            inputs.write_port(3, 0)
            experiments.advance(emu, 64)
        result["telemetry"] = telemetry
        set_gain(emu, 0, inputs=inputs)
        inputs.write_port(0, hook.HOOK_MAGIC)
        result["ipl_clocks"] = experiments.wait(emu, ((0, 0xAA), (1, 0xBB)), "gain IPL")
        result["real_ipl"] = experiments.real_ipl(emu, emu.trace())
        token = experiments.upload(inputs, 0x0300, experiments.CANARY, 0xCC)
        experiments.header(inputs, 0x0300, 0, token)
        experiments.advance(emu, 8192)
        result["canary_executed"] = experiments.executed(emu.trace(), 0x0300, experiments.CANARY)
        result["canary_outputs"] = (emu.read_port(2), emu.read_port(3)) == (0x5A, 0xA7)
        result["control_trace_dropped"] = emu.trace()["dropped"]
        reads = {row[2] for row in emu.trace()["sites"] if row[0] == 1}
        result["telemetry_reads_seen"] = all(
            voice * 16 + register in reads for voice in range(8) for register in (8, 9))
        emu.trace_stop()
        result["control_trace"] = emu.trace()
        result["host_writes"] = inputs.writes
    result["levels"] = protocol
    full, half, mute = (pcm(image, level, start, seconds) for level in (16, 8, 0))
    full_rms, half_rms = rms(full), rms(half)
    result["full_rms"] = full_rms
    result["half_db"] = 20 * math.log10(max(half_rms, 1) / max(full_rms, 1))
    result["mute_peak"] = max(abs(x) for x in array.array("h", mute))
    result["half_ideal_shape"] = hook_audio.similarity(
        hook_audio.envelope(full), [v + 6.0206 for v in hook_audio.envelope(half)])
    reference = pcm(accurate.file_from_parts(ram, dsp, regs), 8, start, seconds, reference=True)
    shape = hook_audio.similarity(hook_audio.envelope(reference), hook_audio.envelope(half))
    result["half_shape"] = shape
    result["half_reference_rms"] = rms(reference)
    active = result["active_audio"]
    checks = {
        "full_audio": active["unacknowledged_requests"] == 0 and hook_audio.verdict(active),
        "all_levels": len(protocol) == 17 and min(level_writes) >= 4 and mismatches == 0
                      and protocol[16]["native_routes"],
        "native_rewrites": native_shadow_writes > 0 and mismatches == 0
                           and result["global_write_audit"]["dropped"] == 0,
        "reset": result["real_ipl"] and result["canary_executed"] and result["canary_outputs"]
                 and result["control_trace_dropped"] == 0,
        "telemetry": result["telemetry_reads_seen"],
        "audible_reference": full_rms > 32768 * 10**(-60 / 20),
        "half_gain": abs(result["half_db"] + 6.0206) <= 1,
        "half_timing": hook_audio.verdict(shape),
        "mute": result["mute_peak"] == 0,
        "recovery_audible": result["recovery_rms"] > 32768 * 10**(-60 / 20),
    }
    result["checks"] = checks
    result["outcome"] = "supported" if all(checks.values()) else "rejected"
    if active["silent_plain"] and checks["all_levels"] and checks["native_rewrites"] and checks["reset"]:
        result["outcome"] = "inconclusive"
    result["reason"] = ("bounded full/half/mute and protocol checks passed" if all(checks.values())
                        else "failed: " + ", ".join(k for k, v in checks.items() if not v))
    if result["outcome"] == "inconclusive":
        result["reason"] = "silent reference prevents an audio conclusion"
    return result


def study_muted(data: bytes, start: int, seconds: int) -> dict:
    ram, _ = spc_archive.snapshot(data)
    dsp, regs = data[0x10100:0x10180], data[0x25:0x2C]
    result = {"snapshot_sha256": hashlib.sha256(data).hexdigest(),
              "control_authorized": False, "start_clocks": start,
              "audio_seconds": seconds, "muted_start": True}
    built = candidate(ram, dsp, regs, muted=True)
    if built is None:
        return dict(result, outcome="skipped", reason="no protected muted placement")
    boot = bytearray(dsp)
    for register in GLOBALS:
        boot[register] = 0
    image = accurate.file_from_parts(built[0], bytes(boot), regs)
    reference = accurate.file_from_parts(ram, dsp, regs)
    result["patched_sha256"] = hashlib.sha256(image).hexdigest()
    checks = {}
    for level, name in ((16, "full"), (8, "half")):
        actual = pcm(image, level, start, seconds)
        plain = pcm(reference, level, start, seconds, reference=True)
        metrics = hook_audio.similarity(hook_audio.envelope(plain), hook_audio.envelope(actual))
        result[name + "_shape"] = metrics
        checks[name + "_audio"] = hook_audio.verdict(metrics)
    mute = pcm(image, 0, start, seconds)
    result["mute_peak"] = max(abs(x) for x in array.array("h", mute))
    checks["mute"] = result["mute_peak"] == 0
    result["checks"] = checks
    result["outcome"] = "supported" if all(checks.values()) else "rejected"
    result["reason"] = ("muted-start full/half/mute gates passed" if all(checks.values())
                        else "failed: " + ", ".join(k for k, passed in checks.items() if not passed))
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("songs", type=Path, nargs="+")
    parser.add_argument("--start-seconds", type=int, default=3)
    parser.add_argument("--seconds", type=int, default=120)
    parser.add_argument("--muted-start", action="store_true", help="gate the actual muted ROM install")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.start_seconds < 0 or args.seconds <= 0:
        parser.error("start must be nonnegative and audio seconds positive")
    paths = sorted({p for path in args.songs for p in
                    (path.glob("*.spc") if path.is_dir() else [path])})
    if not paths:
        parser.error("no .spc inputs found")
    rows = []
    for path in paths:
        try:
            run = study_muted if args.muted_start else study
            row = run(path.read_bytes(), args.start_seconds * 1024000, args.seconds)
        except (OSError, ValueError, TimeoutError, RuntimeError) as exc:
            row = {"outcome": "error", "reason": str(exc), "control_authorized": False}
        row["file"] = str(path)
        rows.append(row)
        print(path.name, row["outcome"], row.get("reason", ""), flush=True)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps({
        "results": rows, "control_authorized": False,
        "provenance": {str(path.name): hashlib.sha256(path.read_bytes()).hexdigest()
                       for path in (Path(__file__), Path(hook.__file__), Path(services.__file__),
                                    Path(hook_audio.__file__), Path(accurate.__file__),
                                    *accurate.SOURCES, *accurate.HEADERS)},
        "ipl_sha256": hashlib.sha256(accurate.ipl_rom()).hexdigest(),
        "profile_sha256": services.FF4_SCHEDULER.digest,
        "seconds": args.seconds, "start_seconds": args.start_seconds}, indent=2) + "\n")
    return 1 if any(row["outcome"] == "error" for row in rows) else 0


if __name__ == "__main__":
    raise SystemExit(main())
