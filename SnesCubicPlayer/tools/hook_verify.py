"""Accept driver hook sites with the accurate SPC emulator and record them in tools/hook_sites.json.

usage: hook_verify.py SONG.spc [SONG.spc ...] [--workers 8] [--max-candidates 1]

For each song: the probe finds the hot port-0 reads, and each candidate that installs (see
spc_hook.install_driver_hook, site=...) is run through spc_accurate.accept:
  1. 40 DSP exchanges. Each request uses a different command byte, and the driver must echo it on
     port 3 within 8 frames. A driver that stalls after an exchange (its PC enters song data and
     hits STOP) stops echoing, so a stall fails here.
  2. the IPL handshake (AA BB) after $A5 is sent on port 0. A snapshot with the IPL already mapped
     is rejected, since it cannot show a switch.
  3. the control registers match the unhooked song's over 60 s of playback (spc_accurate.transparent).
     A hook can change a driver's timing even when it still echoes.
A site that passes both is added to the table, keyed by the code bytes around it
(spc_hook.site_key). The table is only written with passing sites; existing entries are kept.
"""

import argparse
import json
import sys
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

TOOLS = Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
import spc_accurate  # noqa: E402
import spc_hook  # noqa: E402
import spc_probe  # noqa: E402


def verify_song(song: Path, max_candidates: int) -> list[tuple[str, dict]]:
    """[(site_key, entry)] for the first candidate of this song that passes, or an empty list."""
    data = song.read_bytes()
    regs = bytes(data[0x25:0x2C])
    dsp = bytes(data[0x10100:0x10180])
    header, tail = data[:0x100], data[0x10100:]
    ram = bytearray(data[0x100:0x10100])
    ram[0xFFC0:0x10000] = data[0x101C0:0x10200]
    probe = spc_probe.run(spc_probe.image_from_parts(bytes(ram), dsp, regs), spc_hook.PROBE_CYCLES)
    if probe["halted"]:
        return []
    tried = 0
    for addr in spc_hook.port0_read_sites(ram, probe):
        trial = bytearray(ram)
        if spc_hook.install_driver_hook(trial, dsp, regs, probe=probe, site=addr) != spc_hook.HOOK_FULL:
            continue
        tried += 1
        untagged = bytearray(header)
        untagged[0x23] = 0
        untagged[0x2E:0x100] = bytes(0x100 - 0x2E)
        plain = bytes(untagged) + bytes(ram) + tail[:0x100]
        hooked = bytes(untagged) + bytes(trial) + tail[:0x100]
        result = spc_accurate.accept(hooked)
        if result["passed"] and spc_accurate.transparent(plain, hooked):
            entry = {"read": f"${addr:04X} ({song.name})",
                     "verified": f"accurate emulator: {spc_accurate.EXCHANGES} DSP exchanges echoed, "
                                 f"IPL handshake, control registers unchanged over 60 s"}
            return [(spc_hook.site_key(ram, addr), entry)]
        if tried >= max_candidates:
            break
    return []


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("songs", nargs="+", type=Path)
    parser.add_argument("--workers", type=int, default=8)
    parser.add_argument("--max-candidates", type=int, default=1)
    args = parser.parse_args()
    table = dict(spc_hook.verified_sites())
    with ThreadPoolExecutor(args.workers) as pool:
        futures = {pool.submit(verify_song, s, args.max_candidates): s for s in args.songs}
        for future in as_completed(futures):
            song = futures[future]
            passed = future.result()
            print(f"{song.name}: {len(passed)} accepted site(s)", flush=True)
            for key, entry in passed:
                table[key] = entry
            # Written after every song, so an interrupted run keeps its results.
            spc_hook.SITE_TABLE.write_text(json.dumps(table, indent=2, sort_keys=True) + "\n")
    print(f"table now has {len(table)} entries")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
