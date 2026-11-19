"""Opt-in, revision-locked native transport/gain experiments, never ROM authorization."""

from __future__ import annotations

import array
import hashlib
import math

import spc_accurate as accurate
import spc_native
import spc_services

HZ = 1024000
START_CLOCKS = 3 * HZ
IDLE_CLOCKS = 65536
ACK_CLOCKS = 16384
CANARY = bytes.fromhex("20 8f 5a f6 8f a7 f7 2f fe")
ESCAPE = bytes.fromhex("20 8f 6c f2 8f 60 f3 8f 80 f1 5f c0 ff")
FF4_CODE_START = 0x0800
FF4_CODE_END = 0x19A9
FF4_CODE_SHA256 = "ab639a6db0f2bf02b6d9f2b0966c2b9f85ef9b8fe5f4442900e7584390d49d75"
PROVENANCE = {
    "ff6": "https://github.com/everything8215/ff6/blob/"
           "813013276c952fdd27edcf7b8b86f17291542cbf/src/spc/spc_main.asm",
    "kart": "https://github.com/MrL314/smk-spc700-disassembly/tree/"
            "d4b8226e9b7d75a9206f46eed9edf2a0d5a1fc07",
    "fox": "https://github.com/phonymike/starfox_spc_driver/blob/"
           "ffbde594d2bce3d34f98a2c366b47b790b4cc584/SGSOUND0.asm",
    "ff4": "https://github.com/everything8215/ff4/blob/"
           "a360e2ea7ddc0dc5223bea1db74ebd1a9967280b/notes/ff4-spc.asm",
}


def advance(emu, clocks: int) -> None:
    for start in range(0, clocks, accurate.CLOCKS_PER_FRAME):
        emu.frame(min(accurate.CLOCKS_PER_FRAME, clocks - start))


def begin(emu, start: int, max_sites: int) -> None:
    # Saved PCs can still be completing an upload using their saved port inputs.
    # Let that state resume before releasing stale commands.
    advance(emu, start)
    for port in range(4):
        emu.write_port(port, 0)
    advance(emu, IDLE_CLOCKS)
    emu.trace_start(max_sites)


class Inputs:
    def __init__(self, emu):
        self.emu = emu
        self.writes = []

    def write_port(self, port: int, value: int) -> None:
        self.writes.append([self.emu.elapsed_clocks, port, value])
        self.emu.write_port(port, value)


def wait(emu, expected: tuple[tuple[int, int], ...], phase: str,
         budget: int = ACK_CLOCKS) -> int:
    for elapsed in range(32, budget + 1, 32):
        emu.frame(32)
        if all(emu.read_port(port) == value for port, value in expected):
            return elapsed
    raise TimeoutError(f"{phase}: no acknowledgement within {budget} SPC clocks")


def header(inputs: Inputs, address: int, mode: int, token: int) -> None:
    for port, value in ((2, address & 255), (3, address >> 8), (1, mode), (0, token)):
        inputs.write_port(port, value)


def upload(inputs: Inputs, address: int, data: bytes, token: int) -> int:
    if not 0 < len(data) <= 256:
        raise ValueError("experiment upload blocks require 1..256 bytes")
    header(inputs, address, 1, token)
    wait(inputs.emu, ((0, token),), "block header")
    for index, value in enumerate(data):
        inputs.write_port(1, value)
        inputs.write_port(0, index)
        wait(inputs.emu, ((0, index),), f"block byte {index}")
    return (len(data) + 1) & 255 or 1


def executed(trace: dict, pc: int, code: bytes) -> bool:
    width = min(3, len(code))
    mask = (1 << (8 * width)) - 1
    return any(row[0] == pc and row[2] & mask == int.from_bytes(code[:width], "little")
               for row in trace["execution"])


def command_seen(trace: dict, pc: int, value: int) -> bool:
    return any(row[0:3] == [2, pc, 0xF4] and value in row[-1]
               for row in trace["sites"])


def real_ipl(emu, trace: dict) -> bool:
    return bool(emu.state()[0x1F1] & 0x80 and
                executed(trace, 0xFFC0, accurate.ipl_rom()))


def finish(result: dict) -> dict:
    dropped = sum(trace["dropped"] for trace in result["traces"].values())
    result["trace_dropped"] = dropped
    result["control_authorized"] = False
    if dropped:
        result["outcome"] = "truncated"
        result["reason"] = f"{dropped} trace observations discarded; no conclusion"
    return result


def transport(image: bytes, family: str, *, escape: bool, start: int,
              max_sites: int) -> dict:
    command = 0x1F if family == "kart" else 0xFF
    reader = {"ff6": 0x09E1, "kart": 0x08F7, "fox": 0x0503}[family]
    result = {"name": "stack-return-ipl" if escape else "native-upload-entry",
              "outcome": "rejected", "reason": "", "provenance": PROVENANCE[family],
              "metrics": {"command_clock": start + IDLE_CLOCKS},
              "traces": {}, "host_writes": []}
    metrics = result["metrics"]
    with accurate.Emulator(image) as emu:
        begin(emu, start, max_sites)
        inputs = Inputs(emu)
        try:
            initial = emu.state()
            metrics["pre_command_pc"] = int.from_bytes(initial[0x25:0x27], "little")
            if (initial[0x1F1] & 0x80 and metrics["pre_command_pc"] >= 0xFFC0 and
                    (emu.read_port(0), emu.read_port(1)) == (0xAA, 0xBB)):
                result.update(outcome="inconclusive", reason="already waiting in IPL before command")
            else:
                if family == "ff6":
                    inputs.write_port(1, 0xF0)
                inputs.write_port(0, command)
                metrics["ready_clocks"] = wait(
                    emu, ((0, 0xAA), (1, 0xBB)), "native uploader", HZ // 4)
                ready = emu.state()
                metrics["ready_pc"] = int.from_bytes(ready[0x25:0x27], "little")
                metrics["ready_rom_mapped"] = bool(ready[0x1F1] & 0x80)
                address, code = (0x0202, ESCAPE) if escape else (0x0200, CANARY)
                token = 0xCC
                if escape:
                    # Indirect writes to $F2/$F3 are hardware accesses, not plain RAM.
                    # Stop echo from corrupting the stub/stack while they are uploaded.
                    token = upload(inputs, 0x00F2, bytes([0x6C, 0x60]), token)
                    metrics["uploader_dsp_write_verified"] = (
                        emu.state()[0x1016C] & 0x60 == 0x60)
                    if not metrics["uploader_dsp_write_verified"]:
                        raise TimeoutError("native uploader did not mute/disable DSP echo")
                token = upload(inputs, address, code, token)
                if escape:
                    # The native upload loops do not use the stack until their final RET.
                    # A uniform page makes any return-word alignment lead to $0202.
                    token = upload(inputs, 0x0100, bytes([2]) * 256, token)
                header(inputs, address, 0, token)
                if escape:
                    metrics["escape_ready_clocks"] = wait(
                        emu, ((0, 0xAA), (1, 0xBB)), "escaped IPL")
                    metrics["real_ipl_seen"] = real_ipl(emu, emu.trace())
                    if not metrics["real_ipl_seen"]:
                        raise TimeoutError("AA/BB seen without mapped/executed real IPL")
                    token = upload(inputs, 0x0300, CANARY, 0xCC)
                    header(inputs, 0x0300, 0, token)
                advance(emu, 8192)
                trace = emu.trace()
                final = emu.state()
                entry = 0x0300 if escape else 0x0200
                metrics.update(
                    command_reader_seen=command_seen(trace, reader, command),
                    canary_bytes_match=final[0x100 + entry:0x100 + entry + len(CANARY)] == CANARY,
                    canary_executed=executed(trace, entry, CANARY),
                    canary_outputs_match=(emu.read_port(2), emu.read_port(3)) == (0x5A, 0xA7),
                    real_ipl_seen=real_ipl(emu, trace),
                    escape_executed=executed(trace, 0x0202, ESCAPE) if escape else None,
                    echo_disabled=bool(final[0x1016C] & 0x20),
                    dsp_muted=bool(final[0x1016C] & 0x40),
                    final_pc=int.from_bytes(final[0x25:0x27], "little"))
                checks = ("command_reader_seen", "canary_bytes_match", "canary_executed",
                          "canary_outputs_match")
                if escape:
                    checks += ("real_ipl_seen", "escape_executed", "echo_disabled", "dsp_muted",
                               "uploader_dsp_write_verified")
                supported = all(metrics[key] for key in checks)
                result.update(outcome="supported" if supported else "rejected",
                              reason=("bounded transport and uploaded-code execution observed"
                                      if supported else
                                      "missing evidence: " + ", ".join(k for k in checks
                                                                       if not metrics[k])))
        except TimeoutError as exc:
            result["reason"] = str(exc)
        emu.trace_stop()
        result["traces"]["command"] = emu.trace()
        result["host_writes"] = inputs.writes
    return finish(result)


def pcm_window(emu, clocks: int, *, volume_address: int = 0xA6,
               fade_rate_address: int | None = None) -> dict:
    count = power = peak = 0
    volumes = set()
    rates = set()
    for start in range(0, clocks, accurate.CLOCKS_PER_FRAME):
        pcm = array.array("h")
        pcm.frombytes(emu.frame_audio(min(accurate.CLOCKS_PER_FRAME, clocks - start)))
        count += len(pcm)
        power += sum(x * x for x in pcm)
        peak = max(peak, max(map(abs, pcm), default=0))
        state = emu.state()
        volumes.add(state[0x100 + volume_address])
        if fade_rate_address is not None:
            rates.add(int.from_bytes(state[0x100 + fade_rate_address:
                                           0x102 + fade_rate_address], "little"))
    result = {"sample_values": count, "power": power, "peak": peak,
              "rms_dbfs": 10 * math.log10(power / count / 32768**2) if power else None,
              "driver_volumes": sorted(volumes)}
    if fade_rate_address is not None:
        result["fade_rates"] = sorted(rates)
    return result


def evaluate_volume(measurements: list[dict]) -> tuple[str, str]:
    baseline, mute, half, full = measurements
    for row in (mute, half, full):
        if not row["acknowledged"] or not row["command_reader_seen"]:
            return "rejected", "native volume command was not independently acknowledged/read"
        if row["driver_volumes"] != [row["expected_volume"]]:
            return "rejected", "native volume was not sustained throughout the measured window"
    if baseline["rms_dbfs"] is None or baseline["rms_dbfs"] < -60:
        return "inconclusive", "paired baseline window is silent or below -60 dBFS"
    ratios = [row["power"] / row["sample_values"] /
              (baseline["power"] / baseline["sample_values"]) for row in (mute, half, full)]
    if ratios[0] > 10**(-12 / 10):
        return "rejected", "mute did not attenuate paired baseline by at least 12 dB"
    if not 0 < ratios[1] <= 10**(-3 / 10):
        return "rejected", "half gain was silent or did not attenuate paired baseline by 3 dB"
    if not 10**(-1 / 10) <= ratios[2] <= 10**(1 / 10):
        return "rejected", "full restore differs from paired baseline by more than 1 dB"
    return "supported", "native state and paired PCM satisfy bounded relative-gain checks"


def volume(image: bytes, adapter, *, start: int, max_sites: int) -> dict:
    result = {"name": "ff6-relative-volume", "outcome": "rejected", "reason": "",
              "provenance": PROVENANCE["ff6"],
              "metrics": {"command_clock": start + IDLE_CLOCKS, "measurements": []},
              "traces": {}, "host_writes": {}}
    for level in (None, 0, 8, 16):
        label = "baseline" if level is None else str(level)
        with accurate.Emulator(image) as emu:
            begin(emu, start, max_sites)
            inputs = Inputs(emu)
            acknowledged, elapsed = True, 0
            if level is not None:
                spc_native.set_volume(inputs, adapter, level)
                try:
                    elapsed = wait(emu, ((0, 0x81),), "native volume")
                except TimeoutError:
                    acknowledged, elapsed = False, ACK_CLOCKS
            # Every fresh run measures exactly the same post-command clock window.
            advance(emu, HZ // 2 - elapsed)
            measurement = pcm_window(emu, HZ // 2)
            emu.trace_stop()
            trace = emu.trace()
            measurement.update(level=level, acknowledged=acknowledged,
                               ack_clocks=elapsed if acknowledged and level is not None else None,
                               expected_volume=adapter.volume * level // 16
                               if level is not None else None,
                               command_reader_seen=command_seen(trace, 0x09E1, 0x81))
            result["metrics"]["measurements"].append(measurement)
            result["traces"][label] = trace
            result["host_writes"][label] = inputs.writes
    result["outcome"], result["reason"] = evaluate_volume(result["metrics"]["measurements"])
    return finish(result)


def ff4_reset(image: bytes, *, start: int, max_sites: int) -> dict:
    result = {"name": "ff4-native-reset-ipl", "outcome": "rejected", "reason": "",
              "provenance": PROVENANCE["ff4"], "metrics": {}, "traces": {}, "host_writes": []}
    metrics = result["metrics"]
    with accurate.Emulator(image) as emu:
        begin(emu, start, max_sites)
        inputs = Inputs(emu)
        try:
            inputs.write_port(0, 0xFF)
            metrics["ready_clocks"] = wait(emu, ((0, 0xAA), (1, 0xBB)), "FF4 reset", HZ // 4)
            ready = emu.state()
            metrics["ready_pc"] = int.from_bytes(ready[0x25:0x27], "little")
            metrics["ready_rom_mapped"] = bool(ready[0x1F1] & 0x80)
            # This source-verified receiver discards port-1 data; it has no address header.
            inputs.write_port(0, 0xCC)
            wait(emu, ((0, 0xCC),), "FF4 discard receiver")
            inputs.write_port(0, 0)
            wait(emu, ((0, 0),), "FF4 first discard token")
            before = emu.state()[0x400:0x400 + len(CANARY)]
            for index, value in enumerate(CANARY, 1):
                inputs.write_port(1, value)
                inputs.write_port(0, index)
                wait(emu, ((0, index),), f"FF4 discarded byte {index}")
            inputs.write_port(1, 0)
            inputs.write_port(0, len(CANARY) + 2)
            wait(emu, ((0, len(CANARY) + 2),), "FF4 end discard transfer")
            inputs.write_port(0, 0)
            wait(emu, ((0, 0), (1, 0)), "FF4 release reset")
            advance(emu, HZ)
            final = emu.state()
            trace = emu.trace()
            metrics.update(
                command_reader_seen=command_seen(trace, 0x13C2, 0xFF),
                stop_cleanup_executed=executed(trace, 0x17BD, bytes.fromhex("e8 00")),
                discarded_transfer_executed=executed(trace, 0x17AF, bytes.fromhex("e4 f5")),
                canary_destination_unchanged=final[0x400:0x400 + len(CANARY)] == before,
                canary_executed=executed(trace, 0x0300, CANARY),
                real_ipl_seen=real_ipl(emu, trace),
                sequence_pointers_cleared=final[0x102:0x122] == bytes(32),
                code_image_unchanged=hashlib.sha256(
                    final[0x100 + FF4_CODE_START:0x100 + FF4_CODE_END]).hexdigest() == FF4_CODE_SHA256)
            metrics["stopped_pcm"] = pcm_window(emu, HZ // 2, volume_address=0x43)
            stop_checks = ("command_reader_seen", "stop_cleanup_executed",
                           "discarded_transfer_executed", "canary_destination_unchanged",
                           "sequence_pointers_cleared", "code_image_unchanged")
            metrics["native_stop_verified"] = all(metrics[k] for k in stop_checks)
            result["reason"] = (
                "source-verified reset stops sequences and discards bytes; no real IPL or code upload"
                if metrics["native_stop_verified"] and not metrics["real_ipl_seen"] and
                not metrics["canary_executed"] else
                "reset-to-IPL hypothesis not established; inspect individual metrics")
        except TimeoutError as exc:
            result["reason"] = str(exc)
        emu.trace_stop()
        result["traces"]["command"] = emu.trace()
        result["host_writes"] = inputs.writes
    return finish(result)


def evaluate_ff4_volume(measurements: list[dict]) -> tuple[str, str]:
    baseline, fade, quarter, full = measurements
    if baseline["rms_dbfs"] is None or baseline["rms_dbfs"] < -60:
        return "inconclusive", "paired baseline window is silent or below -60 dBFS"
    for row in (fade, quarter, full):
        valid = (row["acknowledged"] and row["command_reader_seen"] and row["handler_seen"] and
                 row["driver_volumes"] == [row["expected_volume"]] and row["fade_rates"] == [0] and
                 row["code_image_unchanged"])
        ratio = row["power"] / row["sample_values"] / (
            baseline["power"] / baseline["sample_values"])
        row["power_ratio"] = ratio
        audio_ok = (ratio <= 10**(-12 / 10) if row is fade else
                    0 < ratio <= 10**(-6 / 10) if row is quarter else
                    10**(-1 / 10) <= ratio <= 10**(1 / 10))
        row["gain_check"] = "supported" if valid and audio_ok else "rejected"
    if all(row["gain_check"] == "supported" for row in (fade, quarter, full)):
        return "supported", "native fixed levels and paired PCM satisfy bounded attenuation checks"
    return "rejected", "native acknowledgement/state alone did not satisfy every paired PCM gain gate"


def ff4_volume(image: bytes, *, start: int, max_sites: int) -> dict:
    result = {"name": "ff4-fixed-volume", "outcome": "rejected", "reason": "",
              "provenance": PROVENANCE["ff4"], "metrics": {"measurements": []},
              "traces": {}, "host_writes": {}}
    for command, entry, target in ((None, None, None), (0x86, 0x16F9, 0),
                                    (0x8A, 0x1742, 0x40), (0x88, 0x1729, 0xFF)):
        label = "baseline" if command is None else f"{command:02x}"
        with accurate.Emulator(image) as emu:
            begin(emu, start, max_sites)
            inputs = Inputs(emu)
            acknowledged, elapsed = True, 0
            if command is not None:
                inputs.write_port(0, command)
                try:
                    elapsed = wait(emu, ((0, command),), "FF4 volume acknowledgement")
                    inputs.write_port(0, 0)
                    elapsed += wait(emu, ((0, 0),), "FF4 volume release")
                except TimeoutError:
                    acknowledged = False
                    elapsed = emu.elapsed_clocks - start - IDLE_CLOCKS
            # Even the fast fade needs to settle; compare identical absolute clock windows.
            advance(emu, 3 * HZ - elapsed)
            measurement = pcm_window(emu, HZ // 2, volume_address=0x43, fade_rate_address=0x46)
            final = emu.state()
            trace = emu.trace()
            emu.trace_stop()
            measurement.update(
                command=command, acknowledged=acknowledged, ack_clocks=elapsed,
                expected_volume=target, command_reader_seen=command_seen(trace, 0x13C2, command)
                if command is not None else False,
                handler_seen=executed(trace, entry, bytes.fromhex("d8 f4"))
                if entry is not None else False,
                code_image_unchanged=hashlib.sha256(
                    final[0x100 + FF4_CODE_START:0x100 + FF4_CODE_END]).hexdigest() == FF4_CODE_SHA256,
                final_echo_volumes=[final[0x1012C], final[0x1013C]])
            result["metrics"]["measurements"].append(measurement)
            result["traces"][label] = trace
            result["host_writes"][label] = inputs.writes
    result["outcome"], result["reason"] = evaluate_ff4_volume(result["metrics"]["measurements"])
    return finish(result)


def run(image: bytes, *, start: int = START_CLOCKS, max_sites: int = 20000) -> list[dict]:
    if start < 0:
        raise ValueError("probe start clocks must be nonnegative")
    ram = image[0x100:0x10100]
    if hashlib.sha256(ram[FF4_CODE_START:FF4_CODE_END]).hexdigest() == FF4_CODE_SHA256:
        return [ff4_reset(image, start=start, max_sites=max_sites),
                ff4_volume(image, start=start, max_sites=max_sites)]
    native = spc_native.identify(ram)
    profile = spc_services.identify(ram)
    family = ("ff6" if native and native.identifier == spc_native.FF6 else
              "kart" if profile and profile.name == "super-mario-kart-timer0" else
              "fox" if profile and profile.name == "star-fox-timer0" else None)
    if family is None:
        return [{"name": "native-controls", "outcome": "skipped",
                 "reason": "no allowlisted exact revision; no commands sent",
                 "metrics": {}, "host_writes": [], "traces": {},
                 "trace_dropped": 0, "control_authorized": False}]
    results = [transport(image, family, escape=False, start=start, max_sites=max_sites)]
    if family == "ff6":
        results.append(volume(image, native, start=start, max_sites=max_sites))
    else:
        results.append(transport(image, family, escape=True, start=start, max_sites=max_sites))
    return results
