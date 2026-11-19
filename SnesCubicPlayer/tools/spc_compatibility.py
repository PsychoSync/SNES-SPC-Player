"""Audit family identity and optional scheduler services without changing source songs."""

from __future__ import annotations

import argparse
from dataclasses import asdict
import json
from pathlib import Path

import hook_audio
import spc_accurate
import spc_families
import spc_hook
import spc_native
from spc_native_report import sources
import spc_services


def audit(name: str, data: bytes, seconds: int = 0) -> dict:
    if len(data) < 0x10200 or not data.startswith(b"SNES-SPC700 Sound File Data"):
        raise ValueError(f"{name}: not a complete SPC snapshot")
    ram = bytearray(data[0x100:0x10100])
    ram[0xFFC0:] = data[0x101C0:0x10200]
    family = spc_families.detect(bytes(ram))
    native = spc_native.identify(bytes(ram))
    scheduler = spc_services.identify(bytes(ram))
    result = {"song": name, "detection": asdict(family),
              "native": asdict(native) if native else None,
              "scheduler": scheduler.name if scheduler else None}
    if seconds and scheduler:
        dsp, regs = data[0x10100:0x10180], data[0x25:0x2C]
        measured = {"placed": False}

        def gate(plain, patched, dsp, regs):
            measured["placed"] = True
            measured["audio"] = spc_services.measure_active(plain, patched, dsp, regs, seconds)
            measured["commands"] = spc_accurate.accept(
                spc_accurate.file_from_parts(patched, dsp, regs))
            measured["accepted"] = (measured["audio"]["unacknowledged_requests"] == 0 and
                                    hook_audio.verdict(measured["audio"]) and
                                    measured["commands"]["passed"])
            return measured["accepted"]

        installed = spc_services.install(ram, dsp, regs, gate=gate)
        measured["installed"] = installed == spc_hook.HOOK_FULL
        result["service_check"] = measured
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--service-seconds", type=int, default=0,
                        help="0: identify only; otherwise audio/command check known schedulers")
    args = parser.parse_args()
    if not 0 <= args.service_seconds <= 600:
        parser.error("--service-seconds must be in 0..600")
    checks = [audit(name, data, args.service_seconds) for name, data in sources(args.source)]
    result = {"upstream": spc_families.UPSTREAM_COMMIT, "songs": len(checks),
              "checks": checks,
              "limits": ["family detection does not authorize control or conversion",
                         "scheduler audio-envelope similarity is not bit-exact fidelity",
                         "unobserved future RAM usage remains possible",
                         "native, conversion and replay checks are separate"] }
    args.out.write_text(json.dumps(result, indent=2) + "\n")
    print(f"Audited {len(checks)} snapshots: {args.out}")


if __name__ == "__main__":
    main()
