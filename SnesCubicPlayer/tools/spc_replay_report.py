#!/usr/bin/env python3
"""Bounded in-memory capture and replay-feasibility report for an SFC ROM."""

from __future__ import annotations

import argparse
import array
import hashlib
import json
import sys
import time
from pathlib import Path

TOOLS = Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))

import rom_unpack  # noqa: E402
import spc_accurate as accurate  # noqa: E402
import spc_replay as replay  # noqa: E402


def _ranges(ranges: tuple[tuple[int, int], ...]) -> list[dict[str, int]]:
    return [{"start": start, "end": end, "bytes": end - start} for start, end in ranges]


def _validate_bounded_replay(spc: bytes, dsp_events: list[tuple[int, int, int]],
                             ram_events: list[tuple[int, str, int, int]],
                             reference_pcm: bytes, frames: int) -> tuple[dict, bytes | None]:
    limit = frames * accurate.CLOCKS_PER_FRAME
    dsp_prefix = [event for event in dsp_events if event[0] <= limit]
    ram_prefix = [event for event in ram_events if event[0] <= limit]
    assessment = replay.assess_static_samples(spc, dsp_prefix, ram_prefix)
    if assessment.status != "candidate":
        return ({"status": "rejected_dynamic_sample_memory", "reasons": list(assessment.reasons)}, None)
    log = replay.encode_log(dsp_prefix, duration_clocks=limit)
    origin = 0x0200
    code = replay.player_code(origin + 0x100, origin)
    region = replay.find_safe_region(spc, dsp_prefix, len(code) + len(log))
    if region is None:
        return ({"status": "rejected_no_safe_ram_region", "dsp_events": len(dsp_prefix),
                 "legacy_log_bytes": len(log)}, None)
    origin = region[0]
    code = replay.player_code(origin + len(code), origin)
    log_addr = origin + len(code)
    if len(code) + len(log) > region[1] - region[0]:
        return ({"status": "rejected_player_allocation_overflow"}, None)
    player_spc = bytearray(spc)
    player_spc[0x25:0x27] = origin.to_bytes(2, "little")
    player_spc[0x100 + origin:0x100 + origin + len(code)] = code
    player_spc[0x100 + log_addr:0x100 + log_addr + len(log)] = log
    actual_pcm = bytearray()
    with accurate.Emulator(bytes(player_spc)) as player:
        for _ in range(frames):
            actual_pcm.extend(player.frame_audio())
    sample_count = min(len(reference_pcm), len(actual_pcm)) // 2
    reference = array.array("h", reference_pcm[:sample_count * 2])
    actual = array.array("h", actual_pcm[:sample_count * 2])
    mismatches = sum(left != right for left, right in zip(reference, actual))
    exact = (len(reference_pcm) == len(actual_pcm) and mismatches == 0)
    result = {
        "status": "validated_pcm_exact" if exact else "rejected_pcm_mismatch",
        "frames": frames,
        "dsp_events": len(dsp_prefix),
        "legacy_log_bytes": len(log),
        "player_code_bytes": len(code),
        "safe_ram_region": {"start": region[0], "end": region[1]},
        "reference_pcm_bytes": len(reference_pcm),
        "player_pcm_bytes": len(actual_pcm),
        "compared_pcm_values": sample_count,
        "mismatched_pcm_values": mismatches,
        "max_absolute_sample_error": max((abs(a - b) for a, b in zip(reference, actual)), default=0),
        "comparison": "direct signed-16-bit PCM equality; not an RMS/correlation-only criterion",
    }
    return result, bytes(player_spc) if exact else None


def _song_report(rom: bytes, index: int, frames: int, max_events: int,
                 loop_probe_frames: int, validate_frames: int,
                 export_dir: Path | None) -> dict:
    record = rom[rom_unpack.REC_BASE + index * rom_unpack.REC_SIZE:
                 rom_unpack.REC_BASE + (index + 1) * rom_unpack.REC_SIZE]
    if len(record) != rom_unpack.REC_SIZE:
        raise ValueError(f"song index {index} is outside the ROM table")
    apu = rom_unpack.decode_song(rom, record)
    spc = rom_unpack.spc_file(record, apu)
    exact_states: list[bytes] = []
    probe_frames = []
    pcm_nonzero = 0
    pcm_peak = 0
    reference_pcm: list[bytes] = []
    wall_start = time.perf_counter()
    with accurate.Emulator(spc) as emu:
        emu.log_start(max_events)
        try:
            for frame in range(frames):
                audio = array.array("h", emu.frame_audio())
                reference_pcm.append(audio.tobytes())
                pcm_nonzero += sum(sample != 0 for sample in audio)
                if audio:
                    pcm_peak = max(pcm_peak, max(abs(sample) for sample in audio))
                if loop_probe_frames and (frame + 1) % loop_probe_frames == 0:
                    exact_states.append(emu.exact_state())
                    probe_frames.append(frame + 1)
        finally:
            emu.log_stop()
        events = emu.log_events()
        elapsed_clocks = emu.elapsed_clocks
        dropped = emu.log_dropped
    wall_seconds = time.perf_counter() - wall_start
    dsp_events = [(clock, address, value) for clock, kind, address, value in events if kind == "dsp"]
    ram_events = [(clock, kind, address, value) for clock, kind, address, value in events if kind != "dsp"]
    cpu_ram_writes = sum(kind == "ram-write" for _, kind, _, _ in events)
    ram_diffs = sum(kind == "ram-diff" for _, kind, _, _ in events)
    normalized = [(clock, kind, address, value) for clock, kind, address, value in events]
    packed = replay.encode_lossless_events(normalized)
    unpacked = replay.decode_lossless_events(packed)
    compression = replay.lossless_compression_stats(normalized)
    dsp_storage = replay.lossless_compression_stats(
        [(clock, "dsp", reg, value) for clock, reg, value in dsp_events])
    assessment = replay.assess_static_samples(spc, dsp_events, ram_events)
    legacy_log = replay.encode_log(dsp_events)
    if not dropped:
        bounded_validation, converted_spc = _validate_bounded_replay(
            spc, dsp_events, ram_events, b"".join(reference_pcm[:validate_frames]), validate_frames)
    else:
        bounded_validation, converted_spc = {"status": "rejected_capture_truncated"}, None
    export = None
    if (export_dir is not None and converted_spc is not None and not dropped
            and assessment.status == "candidate"):
        export_dir.mkdir(parents=True, exist_ok=True)
        name = f"{index:03d}_replay_{validate_frames}f.spc"
        target = export_dir / name
        target.write_bytes(converted_spc)
        export = {"path": str(target), "bytes": len(converted_spc),
                  "sha256": hashlib.sha256(converted_spc).hexdigest(),
                  "validated_frames": validate_frames}
    origin = 0x0200
    code = replay.player_code(origin + 0x100, origin)
    region = replay.find_safe_region(spc, dsp_events, len(code) + len(legacy_log))
    if dropped:
        fallback_status = "rejected_capture_truncated"
    elif assessment.status != "candidate":
        fallback_status = "rejected_dynamic_sample_memory"
    elif bounded_validation["status"] != "validated_pcm_exact":
        fallback_status = bounded_validation["status"]
    else:
        fallback_status = "bounded_static_sample_pcm_exact"
    loop = replay.exact_loop_period(exact_states)
    if loop is not None:
        start_state, end_state = loop
        loop_report = {
            "detected": True,
            "start_frame": probe_frames[start_state],
            "end_frame": probe_frames[end_state],
            "period_frames": probe_frames[end_state] - probe_frames[start_state],
            "comparison": "byte-identical full native state at equal frame boundaries",
        }
    else:
        loop_report = {
            "detected": False,
            "comparison": "byte-identical full native state at equal frame boundaries",
            "probe_frames": probe_frames,
            "limitation": "a loop may be shorter than the probe interval or outside the bounded capture",
        }
    seconds = elapsed_clocks / 1_024_000
    total_events = len(events)
    return {
        "index": index,
        "title": rom_unpack.text(record[8:40]),
        "capture": {
            "frames": frames,
            "elapsed_clocks": elapsed_clocks,
            "emulated_seconds": round(seconds, 6),
            "wall_seconds": round(wall_seconds, 6),
            "all_events": total_events,
            "dsp_writes": len(dsp_events),
            "cpu_ram_writes": cpu_ram_writes,
            "frame_boundary_ram_deltas": ram_diffs,
            "dropped_events": dropped,
            "events_per_emulated_second": round(total_events / seconds, 3) if seconds else 0,
            "events_per_wall_second": round(total_events / wall_seconds, 3) if wall_seconds else 0,
            "pcm_nonzero_values": pcm_nonzero,
            "pcm_peak": pcm_peak,
        },
        "lossless_event_storage": {
            **compression,
            "raw_fixed_records_bytes": total_events * 12,
            "round_trip_exact": unpacked == normalized and not dropped,
            "captured_event_round_trip_exact": unpacked == normalized,
            "capture_complete": dropped == 0,
            "replay_payload_is_cycle_exact": False,
            "notes": "delta-varint and zlib retain each recorded event; RAM deltas are frame observations and stack writes are instruction-boundary timestamps",
        },
        "dsp_only_lossless_storage": {
            **dsp_storage,
            "legacy_player_log_bytes": len(legacy_log),
            "notes": "DSP-only data is what the current fallback player consumes; DSP timestamps remain exact only in this offline encoding",
        },
        "sample_memory": {
            "observed_status": assessment.status,
            "directory_ranges": _ranges(assessment.directory_ranges),
            "brr_ranges": _ranges(assessment.sample_ranges),
            "reasons": list(assessment.reasons),
            "cpu_write_instrumentation": "optional local snes_spc hook records all CPU RAM stores including stack and IPL shadow; stack clocks are instruction boundaries",
            "cpu_capture_complete": dropped == 0,
            "absence_of_transient_dsp_echo_write_certified": False,
        },
        "fallback": {
            "status": fallback_status,
            "legacy_player_log_bytes": len(legacy_log),
            "bounded_export_log_bytes": bounded_validation.get("legacy_log_bytes"),
            "player_code_bytes": len(code),
            "safe_ram_region": (bounded_validation.get("safe_ram_region")
                                if bounded_validation.get("status") == "validated_pcm_exact"
                                else {"start": region[0], "end": region[1]} if region else None),
            "timing_resolution": "legacy log floors to 1024-clock (about 1 ms) ticks",
            "offline_validation": bounded_validation,
            "export": export,
            "limits": [
                "playable export covers only the PCM-validated initial window",
                "frame-boundary RAM diffs cannot detect DSP/echo writes that change and revert within a frame",
                "CPU stack writes are captured at instruction boundaries, not exact bus cycles",
                "legacy player scheduling is millisecond-quantized and is not lossless",
                "an external MVOLL/MVOLR write overrides subsequent logged writes to that channel until stop, rather than rescaling song volume automation",
            ],
        },
        "loop_detection": loop_report,
        "streaming": {
            "native_capture_throughput_events_per_wall_second":
                round(total_events / wall_seconds, 3) if wall_seconds else 0,
            "measured_spc_player_decode_throughput": False,
            "projected_lossless_delta_bytes_per_minute":
                round((compression["encoded_bytes"] / seconds) * 60) if seconds else 0,
            "projected_zlib_bytes_per_minute":
                round((compression["zlib_bytes"] / seconds) * 60) if seconds else 0,
            "interpretation": "host capture rate is measured; SPC-side streaming/decode rate is not inferred from it",
        },
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rom", type=Path,
                        default=Path.home() / "Desktop" / "OCP_SPC-Player.sfc",
                        help="source SFC ROM (decoded in memory; no songs are written)")
    parser.add_argument("--songs", default="0,7,30",
                        help="comma-separated representative zero-based song indices (default: 0,7,30)")
    parser.add_argument("--frames", type=int, default=180,
                        help="bounded capture length per song (default: 180 frames)")
    parser.add_argument("--max-events", type=int, default=1_000_000,
                        help="per-song capture event ceiling; overflow rejects fallback")
    parser.add_argument("--loop-probe-frames", type=int, default=60,
                        help="exact-state sampling interval; 0 disables loop checks")
    parser.add_argument("--validate-frames", type=int, default=3,
                        help="bounded initial PCM validation window (default: 3 frames)")
    parser.add_argument("--output", type=Path, default=Path("build/spc_replay_report.json"),
                        help="persistent JSON report path")
    parser.add_argument("--export-dir", type=Path,
                        help="optional directory for RAM-only SPCs that pass bounded PCM and safety checks")
    args = parser.parse_args(argv)
    if (args.frames <= 0 or args.max_events <= 0 or args.loop_probe_frames < 0
            or args.validate_frames <= 0 or args.validate_frames > args.frames):
        parser.error("frames/max-events/validate-frames must be positive; validate-frames <= frames")
    try:
        indices = [int(part, 0) for part in args.songs.split(",") if part.strip()]
    except ValueError:
        parser.error("--songs must be a comma-separated list of integer indices")
    if not indices:
        parser.error("--songs must select at least one song")
    rom = args.rom.read_bytes()
    count = rom_unpack.song_count(rom)
    if any(index < 0 or index >= count for index in indices):
        parser.error(f"song indices must be between 0 and {count - 1}")
    report = {
        "schema_version": 1,
        "tool": "spc_replay_report",
        "rom": {"path": str(args.rom), "bytes": len(rom), "sha256": hashlib.sha256(rom).hexdigest()},
        "capture_configuration": {
            "song_indices": indices,
            "frames_per_song": args.frames,
            "max_events_per_song": args.max_events,
            "loop_probe_frames": args.loop_probe_frames,
            "validate_frames": args.validate_frames,
            "clock_rate": 1_024_000,
            "capture_clock_semantics": "absolute SPC clocks from snapshot load, accumulated across emulated frames",
        },
        "songs": [_song_report(rom, i, args.frames, args.max_events,
                               args.loop_probe_frames, args.validate_frames, args.export_dir)
                  for i in indices],
        "global_limits": [
            "no universal driver compatibility claim",
            "CPU RAM writes are instrumented; stack clocks are instruction-boundary, DSP/echo RAM diffs are frame-boundary only",
            "RMS/correlation is not used as a losslessness claim",
            "representative bounded sample only; not a full-ROM workload",
        ],
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print(f"wrote {len(indices)}-song bounded replay report to {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
