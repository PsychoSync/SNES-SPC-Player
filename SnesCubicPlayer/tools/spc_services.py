"""Experimental, revision-locked service points at scheduler timer boundaries.

Profiles define source fingerprints, scheduler sites and native-port isolation.
Every song still has to pass RAM-usage, command-response and audio gates.
A fingerprint is not a safety proof.
"""

from __future__ import annotations

from dataclasses import dataclass
import hashlib

import hook_audio
import spc_accurate
import spc_hook


@dataclass(frozen=True)
class Scheduler:
    name: str
    start: int
    end: int
    digest: str
    timer: int
    wait: bytes
    site: int
    neutral_reads: tuple[tuple[int, bytes, bytes], ...] = ()
    fast_idle: bool = False


SCHEDULERS = (
    Scheduler("7th-saga-timer1", 0x600, 0x1079,
              "63c70d6899a0c1f46a40c94b0c2cd256734dd38fecfc00093fd5fd9e9763fd5a",
              0x60C, bytes.fromhex("ec fe 00 f0 fb"), 0x611,
              ((0xD5F, bytes.fromhex("e5 f4 00"), bytes.fromhex("e5 15 00")),
               (0xD62, bytes.fromhex("65 f4 00"), bytes.fromhex("65 15 00")))),
    Scheduler("quintet-actraiser-timer0", 0x400, 0xE90,
              "a574713a451df1b987f2960c1e290dacdedbff503469dc9603d01ae5a9113f88",
              0x460, bytes.fromhex("eb fd f0 fc"), 0x464,
              ((0x4BA, bytes.fromhex("f4 f4"), bytes.fromhex("f4 04")),
               (0x4BC, bytes.fromhex("74 f4"), bytes.fromhex("74 04")),
               (0xDB1, bytes.fromhex("e4 f6"), bytes.fromhex("e8 00")),
               (0xDFA, bytes.fromhex("e4 f7"), bytes.fromhex("e8 00")))),
    Scheduler("cardmaster-timer0", 0x800, 0x12C0,
              "b78dd8328fcbe3291b70ff60d7e8fb59e2709bd17bc54d9d759799973ad10ec9",
              0x86D, bytes.fromhex("eb fd f0 fc"), 0x871,
              ((0x8E1, bytes.fromhex("f4 f4"), bytes.fromhex("f4 04")),
               (0x8E3, bytes.fromhex("74 f4"), bytes.fromhex("74 04")))),
    # The command-queue drain is not a permanent service point once the queue empties.
    Scheduler("paladins-quest-timer0", 0x800, 0xFF4,
              "41cc0e2ffd660cc0aa8a5fe9744ce0da46f43b6d95a491bf27130cc92cd89466",
              0x887, bytes.fromhex("e4 02 d0 09"), 0x88B,
              ((0x8C1, bytes.fromhex("ec f5 00"), bytes.fromhex("eb 06 00")),
               (0x8D4, bytes.fromhex("e5 f4 00"), bytes.fromhex("e8 00 00")))),
    Scheduler("super-mario-kart-timer0", 0x800, 0x2000,
              "0bfc3830467a2a73f0010495c8713164e6c2a561f6d4fc0a59e2ec40cdd62bc0",
              0x8AA, bytes.fromhex("ec fd 00 f0 fb"), 0x8AF,
              ((0x8F7, bytes.fromhex("e5 f4 00"), bytes.fromhex("e5 00 00")),
               (0x8FD, bytes.fromhex("f5 f4 00"), bytes.fromhex("f5 00 00")),
               (0x900, bytes.fromhex("75 f4 00"), bytes.fromhex("75 00 00"))),
              fast_idle=True),
    Scheduler("star-fox-timer0", 0x400, 0x2BFF,
              "5d8038c377d86a74752e68a5575f5cc8f7dcaa226fc86bcb111a94514f164823",
              0x480, bytes.fromhex("ec fd 00 f0 fb"), 0x485,
              ((0x4F2, bytes.fromhex("f5 f4 00"), bytes.fromhex("f5 04 00")),
               (0x4F5, bytes.fromhex("75 f4 00"), bytes.fromhex("75 04 00")),
               (0x503, bytes.fromhex("f5 f4 00"), bytes.fromhex("f5 08 00")),
               (0x506, bytes.fromhex("75 f4 00"), bytes.fromhex("75 08 00")),
               (0x2981, bytes.fromhex("e5 f7 00"), bytes.fromhex("e5 0b 00")),
               (0x2984, bytes.fromhex("65 f7 00"), bytes.fromhex("65 0b 00"))),
              fast_idle=True),
)

FF4_SCHEDULER = Scheduler(
    "akao-ff4-timer0-research", 0x0800, 0x19A9,
    "ab639a6db0f2bf02b6d9f2b0966c2b9f85ef9b8fe5f4442900e7584390d49d75",
    0x0893, bytes.fromhex("e4 fd 0d 3f c2 13 8e f0 f7"), 0x13C2,
    ((0x13C2, bytes.fromhex("f8 f4"), bytes.fromhex("f8 00")),),
    fast_idle=True)


def identify(ram: bytes, *, experimental: bool = False) -> Scheduler | None:
    if len(ram) != 65536:
        raise ValueError("scheduler identification requires 65536 RAM bytes")
    profiles = SCHEDULERS + (FF4_SCHEDULER,) if experimental else SCHEDULERS
    for profile in profiles:
        if (ram[profile.timer:profile.timer + len(profile.wait)] == profile.wait and
                hashlib.sha256(ram[profile.start:profile.end]).hexdigest() == profile.digest):
            return profile
    return None


def measure_active(plain: bytes, patched: bytes, dsp: bytes, regs: bytes,
                   seconds: int, *, start: int = 0) -> dict:
    """Compare audio while 30 Hz DSP reads exercise the service, not just idle hooks."""
    reference = hook_audio.audio_envelope(plain, dsp, regs, seconds, start=start)
    chunks = []
    missed = longest_response = 0
    poll_budget, poll_step = 16384, 32
    with spc_accurate.Emulator(spc_accurate.file_from_parts(patched, dsp, regs)) as emu:
        emu.write_port(0, 0)
        emu.write_port(3, 0)
        remaining = start
        while remaining > 0:
            clocks = min(remaining, spc_accurate.CLOCKS_PER_FRAME)
            emu.frame(clocks)
            remaining -= clocks
        for frame in range(seconds * 60):
            command = 0xC0 + (frame // 2 % 64)
            emu.write_port(0, 0)
            spent = 0
            if frame % 2 == 0:
                emu.write_port(1, 0x88)
                emu.write_port(2, 0x98)
                emu.write_port(3, command)
                # Poll and release within the frame, before native output writes
                # overwrite the reply and without repeating a held exchange.
                while spent < poll_budget:
                    chunks.append(emu.frame_audio(poll_step))
                    spent += poll_step
                    if emu.read_port(3) == command:
                        longest_response = max(longest_response, spent)
                        break
                else:
                    missed += 1
                emu.write_port(3, 0)
            chunks.append(emu.frame_audio(spc_accurate.CLOCKS_PER_FRAME - spent))
    result = hook_audio.similarity(reference, hook_audio.envelope(b"".join(chunks)))
    result["unacknowledged_requests"] = missed
    result["max_response_clocks"] = longest_response
    result["poll_budget_clocks"] = poll_budget
    return result


def audible_gate(plain: bytes, patched: bytes, dsp: bytes, regs: bytes) -> bool:
    if not hook_audio.exchange_ok(patched, dsp, regs):
        return False
    metrics = measure_active(plain, patched, dsp, regs, hook_audio.AUDIO_SECS)
    return metrics["unacknowledged_requests"] == 0 and hook_audio.verdict(metrics)


def install(ram: bytearray, dsp: bytes, regs: bytes, *, gate=None, probe=None,
            experimental: bool = False) -> int:
    profile = identify(bytes(ram), experimental=experimental)
    if profile is None:
        return spc_hook.HOOK_NONE
    original = bytes(ram)
    trial = bytearray(ram)
    for address, expected, replacement in profile.neutral_reads:
        if trial[address:address + len(expected)] != expected:
            return spc_hook.HOOK_NONE
        trial[address:address + len(expected)] = replacement
    if probe is None:
        probe = spc_hook.spc_probe.run(
            spc_hook.spc_probe.image_from_parts(original, dsp, regs), spc_hook.PROBE_CYCLES)
    check = gate if gate is not None else audible_gate

    def compare_original(_neutral, patched, dsp, regs):
        return check(original, patched, dsp, regs)

    installed = spc_hook.install_driver_hook(
        trial, dsp, regs, site=profile.site, probe=probe, gate=compare_original,
        fast_idle=profile.fast_idle)
    if installed:
        ram[:] = trial
    return installed


def study(image: bytes, *, start: int, max_sites: int = 20000) -> list[dict]:
    """Isolated exact-revision service evidence; never authorizes player controls."""
    import spc_experiments as experiments

    ram, dsp, regs = image[0x100:0x10100], image[0x10100:0x10180], image[0x25:0x2C]
    profile = identify(ram, experimental=True)
    if profile is None:
        return [{"name": "scheduler-service", "outcome": "skipped",
                 "reason": "no allowlisted scheduler revision; no patch or commands",
                 "metrics": {}, "host_writes": [], "traces": {},
                 "trace_dropped": 0, "control_authorized": False}]
    name = "ff4" if profile == FF4_SCHEDULER else profile.name
    result = {"name": f"{name}-scheduler-service", "outcome": "rejected", "reason": "",
              "provenance": (experiments.PROVENANCE["ff4"] if profile == FF4_SCHEDULER
                             else "observed exact scheduler fingerprint; tools/spc_services.py"),
              "metrics": {
                  "profile": profile.name,
                  "start_clocks": start,
                  "code_sha256": profile.digest, "site": profile.site,
                  "memory_probe_clocks": spc_hook.PROBE_CYCLES,
                  "audio_seconds": hook_audio.AUDIO_SECS},
              "traces": {}, "host_writes": []}
    probe = spc_hook.spc_probe.run(
        spc_hook.spc_probe.image_from_parts(ram, dsp, regs), spc_hook.PROBE_CYCLES)
    candidates = []

    def capture(_plain, patched, _dsp, _regs):
        candidates.append(patched)
        return False

    install(bytearray(ram), dsp, regs, probe=probe, gate=capture, experimental=True)
    if not candidates:
        result["reason"] = "no protected trampoline placement or relocatable service entry"
        return [experiments.finish(result)]
    patched = candidates[0]
    metrics = result["metrics"]
    metrics["patch_ranges"] = []
    run_start = None
    for index in range(65537):
        changed = index < 65536 and ram[index] != patched[index]
        if changed and run_start is None:
            run_start = index
        if not changed and run_start is not None:
            metrics["patch_ranges"].append([run_start, index - run_start])
            run_start = None
    metrics["active_audio"] = measure_active(
        ram, patched, dsp, regs, hook_audio.AUDIO_SECS, start=start)
    with spc_accurate.Emulator(spc_accurate.file_from_parts(patched, dsp, regs)) as emu:
        experiments.advance(emu, start)
        inputs = experiments.Inputs(emu)
        emu.trace_start(max_sites)
        telemetry = []
        try:
            inputs.write_port(0, 0)
            for index in range(32):
                voice = index % 8
                command = 0xC0 + index
                inputs.write_port(1, voice * 16 + 0x88)
                inputs.write_port(2, voice * 16 + 0x89)
                inputs.write_port(3, command)
                clocks = experiments.wait(emu, ((3, command),), f"{profile.name} live telemetry")
                telemetry.append({"voice": voice, "reply_clocks": clocks,
                                  "envx": emu.read_port(1), "outx": emu.read_port(2)})
                inputs.write_port(3, 0)
                experiments.advance(emu, 64)
                if voice == 7:
                    experiments.advance(emu, spc_accurate.CLOCKS_PER_FRAME * 4)
            metrics["telemetry"] = telemetry
            reads = {row[2] for row in emu.trace()["sites"] if row[0] == 1}
            metrics["telemetry_register_reads_seen"] = all(
                voice * 16 + register in reads for voice in range(8) for register in (8, 9))
            inputs.write_port(0, spc_hook.HOOK_MAGIC)
            metrics["ipl_ready_clocks"] = experiments.wait(
                emu, ((0, 0xAA), (1, 0xBB)), f"{profile.name} service IPL")
            metrics["real_ipl_seen"] = experiments.real_ipl(emu, emu.trace())
            token = experiments.upload(inputs, 0x0300, experiments.CANARY, 0xCC)
            experiments.header(inputs, 0x0300, 0, token)
            experiments.advance(emu, 8192)
            metrics["canary_executed"] = experiments.executed(
                emu.trace(), 0x0300, experiments.CANARY)
            metrics["canary_outputs_match"] = (
                emu.read_port(2), emu.read_port(3)) == (0x5A, 0xA7)
            metrics["canary_bytes_match"] = (
                emu.state()[0x400:0x400 + len(experiments.CANARY)] == experiments.CANARY)
        except TimeoutError as exc:
            metrics["protocol_error"] = str(exc)
        emu.trace_stop()
        result["traces"]["service"] = emu.trace()
        result["host_writes"] = inputs.writes
    audio = metrics["active_audio"]
    control = (len(telemetry) == 32 and metrics.get("telemetry_register_reads_seen") and
               all(metrics.get(key) for key in
                   ("real_ipl_seen", "canary_executed", "canary_outputs_match", "canary_bytes_match")))
    metrics["control_gate"] = control
    metrics["audio_gate"] = (
        audio["unacknowledged_requests"] == 0 and hook_audio.verdict(audio))
    if control and metrics["audio_gate"]:
        result.update(outcome="supported",
                      reason="bounded telemetry, executed real IPL/second canary and active-audio gates passed")
    else:
        result["reason"] = "failed " + ", ".join(
            name for name in ("control_gate", "audio_gate") if not metrics[name])
    return [experiments.finish(result)]
