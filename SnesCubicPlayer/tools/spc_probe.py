"""Runs a driver offline in the SPC700 probe (tools/spc_probe.c) and returns where it uses the DSP and ports.

The probe emulates the SPC700 core, its timers and the DSP register file, but not the audio. It
answers "which instructions write the DSP" and "which instructions read the SNES ports", for a
song's own driver, so that the track-switching hook can be placed on code that really runs.
"""

from __future__ import annotations

import json
import os

import shutil
import subprocess
import tempfile
from pathlib import Path

SOURCE = Path(__file__).resolve().parent / "spc_probe.c"
BINARY = Path(__file__).resolve().parent.parent / "build" / "probe" / "spc_probe"

RAM_SIZE = 0x10000
DSP_OFFSET = 0x10100
EXTRA_RAM_OFFSET = 0x101C0                          # the 64 bytes under the IPL ROM
IMAGE_SIZE = RAM_SIZE + 128 + 8 + 4
SPC_SIG = b"SNES-SPC700 Sound File Data"


class ProbeError(RuntimeError):
    pass


def binary() -> Path:
    """The compiled probe, rebuilt when the C source is newer."""
    bundled = os.environ.get("SSPB_SPC_PROBE")
    if bundled:
        return Path(bundled)
    if BINARY.exists() and BINARY.stat().st_mtime >= SOURCE.stat().st_mtime:
        return BINARY
    compiler = shutil.which("cc") or shutil.which("gcc") or shutil.which("clang")
    if compiler is None:
        raise ProbeError("no C compiler found to build spc_probe")
    BINARY.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BINARY.parent) as temp:
        output = Path(temp) / BINARY.name
        result = subprocess.run([compiler, "-std=c99", "-O2", "-o", str(output), str(SOURCE)],
                                capture_output=True, text=True)
        if result.returncode != 0:
            raise ProbeError(f"spc_probe build failed:\n{result.stderr}")
        output.replace(BINARY)
    return BINARY


def image_from_parts(ram: bytes, dsp: bytes | None, regs: bytes) -> bytes:
    """The probe image from RAM (64 KB, IPL bytes included), the DSP registers and the SPC header
    registers regs = PCl PCh A X Y PSW SP (bytes 0x25..0x2B of an SPC file)."""
    if len(ram) != RAM_SIZE or len(regs) < 7:
        raise ProbeError("bad RAM or register block")
    dsp = bytes(dsp) if dsp is not None else bytes(128)
    if len(dsp) != 128:
        raise ProbeError("the DSP block must be 128 bytes")
    probe_regs = bytes([regs[0], regs[1], regs[2], regs[3], regs[4], regs[6], regs[5], 0])
    image = bytes(ram) + dsp + probe_regs + bytes(4)
    assert len(image) == IMAGE_SIZE
    return image


def image_from_spc(data: bytes) -> bytes:
    """The probe image for an SPC file: RAM (with the IPL bytes), DSP, registers and port latches."""
    if len(data) < EXTRA_RAM_OFFSET + 64 or not data.startswith(SPC_SIG):
        raise ProbeError("not a valid SPC file")
    ram = bytearray(data[0x100:0x100 + RAM_SIZE])
    ram[0xFFC0:0x10000] = data[EXTRA_RAM_OFFSET:EXTRA_RAM_OFFSET + 64]
    return image_from_parts(bytes(ram), data[DSP_OFFSET:DSP_OFFSET + 128], data[0x25:0x2C])


def run(image: bytes, cycles: int, pokes: dict[int, int] | None = None, run_more: int = 0,
        timeout: float = 60.0) -> dict:
    """Run the image for cycles, set the SNES->SPC port latches from pokes, run run_more more.

    Returns the probe's JSON: ipl (the IPL ROM was entered), dsp_sites [pc, total, late],
    port_sites [pc, reads],
    targets, latch_out (SPC->SNES ports) and the final registers.
    """
    exe = binary()
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "image.bin"
        path.write_bytes(image)
        args = [str(exe), str(path), str(cycles)]
        for port, value in sorted((pokes or {}).items()):
            args.append(f"port{port}={value:02x}")
        if run_more:
            args.append(f"run={run_more}")
        try:
            result = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        except subprocess.TimeoutExpired as exc:
            raise ProbeError("spc_probe timed out") from exc
    if result.returncode != 0:
        raise ProbeError(result.stderr.strip() or "spc_probe failed")
    return json.loads(result.stdout)


def probe_file(path: Path, cycles: int = 3_072_000) -> dict:
    """Probe one SPC file for three simulated seconds."""
    return run(image_from_spc(Path(path).read_bytes()), cycles)
