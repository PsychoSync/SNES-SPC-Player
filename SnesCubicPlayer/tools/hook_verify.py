"""Verify driver read sites in Mesen and record the ones that pass in tools/hook_sites.json.

usage: hook_verify.py SONG.spc [SONG.spc ...] [--workers 4] [--max-candidates 4]

For each song: find the port-0 reads the driver reaches, keep the ones that can take the
trampoline, and run each in Mesen with a combined check:
  1. at frame 240 send a DSP exchange request (port 0 = 0, port 3 = $C0) and expect the echo $C0;
  2. from frame 244 send $A5 on port 0 every frame, for up to 30 frames, and expect the IPL ROM
     to switch on.
A site that passes both is added to the table, keyed by the code bytes around it (spc_hook.site_key).
The table is only written with the sites that pass; existing entries are kept.
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

TOOLS = Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
import spc_hook  # noqa: E402
import spc_probe  # noqa: E402

MESEN = os.environ.get("MESEN", "/Users/anthonygillis/Downloads/Mesen.app/Contents/MacOS/Mesen")
RUN_LIMIT_SECONDS = 180

LUA = """
local frames, xstart, istart, done = 0, nil, nil, false
emu.addEventCallback(function()
    -- Stopping is safe only with Mesen's rewind feature turned off; with it on, the stop aborts Mesen.
    -- Stopping twice aborts Mesen too, so the script stops once and ignores later frames.
    if done then return end
    frames = frames + 1
    if frames == 240 then
        emu.setState({["spc.cpuRegs[1]"] = 0x8C, ["spc.cpuRegs[2]"] = 0x00, ["spc.cpuRegs[3]"] = 0xC0, ["spc.cpuRegs[0]"] = 0x00})
        xstart = frames
    elseif xstart and frames == xstart + 4 then
        local s = emu.getState()
        print(string.format("VERIFY xchg echo=%02X", s["spc.outputReg[3]"]))
        istart = frames
    elseif istart and frames > istart and frames <= istart + 30 then
        -- Mesen consumes a port value once an SPC read takes it, and the driver may read port 0
        -- first, so $A5 is sent on every frame until the IPL ROM switches on.
        emu.setState({["spc.cpuRegs[0]"] = 0xA5})
        local s = emu.getState()
        if s["spc.romEnabled"] then
            print("VERIFY ipl rom=true")
            done = true
            emu.stop(0)
        end
    elseif istart and frames == istart + 31 then
        print("VERIFY ipl rom=false")
        done = true
        emu.stop(0)
    elseif frames == 1200 then
        print("VERIFY timeout")
        done = true
        emu.stop(0)
    end
end, emu.eventType.endFrame)
"""


def mesen_status(ram: bytearray, dsp: bytes, header: bytes, tail: bytes, tag: str, lua: Path) -> str:
    """"pass" when the exchange echoes $C0 and the IPL ROM switches on, "fail" when Mesen ran the
    check and a result was wrong, "noload" when Mesen printed nothing (it could not play the file)."""
    # Mesen refuses some files with an ID666 tag it cannot parse (exit 255, no output). The tag
    # only holds title and length text, so it is cleared here; the RAM, DSP and registers are not touched.
    untagged = bytearray(header[:0x100])
    untagged[0x23] = 0
    untagged[0x2E:0x100] = bytes(0x100 - 0x2E)
    with tempfile.NamedTemporaryFile(suffix=".spc", prefix=f"verify_{tag}_", delete=False) as fh:
        fh.write(bytes(untagged) + bytes(ram) + tail[:0x100])
        path = Path(fh.name)
    try:
        proc = subprocess.run([MESEN, "--testRunner", str(lua), str(path), "--timeout=60",
                               "--enableStdout", "--snes.disableFrameSkipping=true", "--doNotSaveSettings"],
                              capture_output=True, text=True, timeout=RUN_LIMIT_SECONDS)
        text = proc.stdout + proc.stderr
    except subprocess.TimeoutExpired:
        text = ""
    finally:
        path.unlink(missing_ok=True)
    if "VERIFY" not in text:
        return "noload"
    return "pass" if "VERIFY xchg echo=C0" in text and "VERIFY ipl rom=true" in text else "fail"


def run_mesen(ram: bytearray, dsp: bytes, header: bytes, tail: bytes, tag: str, lua: Path) -> bool:
    return mesen_status(ram, dsp, header, tail, tag, lua) == "pass"


def verify_song(song: Path, max_candidates: int, lua: Path) -> list[tuple[str, str]]:
    """(site_key, description) for the first read of this song that passes, or an empty list."""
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
        if spc_hook.install_driver_hook(trial, dsp, regs, site=addr, probe=probe) != spc_hook.HOOK_FULL:
            continue
        tried += 1
        if run_mesen(trial, dsp, header, tail, f"{song.stem}_{addr:04X}", lua):
            return [(spc_hook.site_key(ram, addr), f"${addr:04X} opcode {ram[addr]:02X} reads $F4 ({song.name})")]
        if tried >= max_candidates:
            break
    return []



def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("songs", nargs="+", type=Path)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--max-candidates", type=int, default=4)
    args = parser.parse_args()
    with tempfile.NamedTemporaryFile(suffix=".lua", delete=False, mode="w") as fh:
        fh.write(LUA)
        lua = Path(fh.name)
    table = dict(spc_hook.verified_sites())
    with ThreadPoolExecutor(args.workers) as pool:
        futures = {pool.submit(verify_song, s, args.max_candidates, lua): s for s in args.songs}
        for future in as_completed(futures):
            song = futures[future]
            passed = future.result()
            print(f"{song.name}: {len(passed)} verified site(s)", flush=True)
            for key, description in passed:
                table[key] = {"read": description, "verified": "Mesen: DSP exchange echo and IPL switch"}
            # Written after every song, so an interrupted run keeps its results.
            spc_hook.SITE_TABLE.write_text(json.dumps(table, indent=2, sort_keys=True) + "\n")
    lua.unlink()
    print(f"table now has {len(table)} entries")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
