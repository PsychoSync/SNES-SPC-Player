"""Accurate SPC700 + S-DSP emulation through blargg's snes_spc (tools/snes_spc, LGPL 2.1).

This supplies a native SPC700/S-DSP implementation for scripted port tests. Differences between
this emulator and Mesen-based checks are treated as unresolved timing/protocol integration issues,
not as evidence of incorrect hardware behavior. Capture APIs are per-emulator; DSP timestamps are
absolute SPC clocks from load. Ordinary CPU RAM writes use native core access clocks; stack writes
are stamped at instruction completion. RAM deltas are frame-boundary observations.
"""

from __future__ import annotations

import ctypes
import json
import os
import subprocess
import uuid
from pathlib import Path

TOOLS = Path(__file__).resolve().parent
SOURCES = sorted((TOOLS / "snes_spc").glob("*.cpp")) + [TOOLS / "snes_spc_shim.cpp"]
SOURCES = [s for s in SOURCES if s.name not in ("spc.cpp", "dsp.cpp")]
HOOK_HEADER = TOOLS / "snes_spc_hook.h"
HEADERS = sorted((TOOLS / "snes_spc").glob("*.h")) + [HOOK_HEADER]
BUILD = TOOLS.parent / "build" / "spc_accurate"
LIBRARY = BUILD / "libspcx.dylib"
SPC_FILE_SIZE = 0x10200
RAM_SIZE = 0x10000
CLOCKS_PER_FRAME = 1024000 // 60                 # about 17067 SPC clocks at 60 Hz


def library() -> ctypes.CDLL:
    """The shim library, rebuilt when a source is newer than the binary."""
    newest = max(s.stat().st_mtime for s in SOURCES + HEADERS)
    if not LIBRARY.exists() or LIBRARY.stat().st_mtime < newest:
        BUILD.mkdir(parents=True, exist_ok=True)
        candidate = BUILD / f".libspcx-{os.getpid()}-{uuid.uuid4().hex}.dylib"
        cmd = ["c++", "-O2", "-shared", "-fPIC", "-I", str(TOOLS), "-include", str(HOOK_HEADER),
               *map(str, SOURCES), "-o", str(candidate)]
        try:
            result = subprocess.run(cmd, capture_output=True, text=True)
            if result.returncode != 0:
                raise RuntimeError(f"snes_spc build failed:\n{result.stderr}")
            os.replace(candidate, LIBRARY)
        finally:
            candidate.unlink(missing_ok=True)
    lib = ctypes.CDLL(str(LIBRARY))
    lib.spcx_new.restype = ctypes.c_void_p
    lib.spcx_delete.argtypes = [ctypes.c_void_p]
    lib.spcx_load.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long]
    lib.spcx_load.restype = ctypes.c_int
    lib.spcx_init_rom.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    lib.spcx_write_port.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]
    lib.spcx_read_port.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
    lib.spcx_read_port.restype = ctypes.c_int
    lib.spcx_end_frame.argtypes = [ctypes.c_void_p, ctypes.c_int]
    lib.spcx_end_frame.restype = ctypes.c_int
    lib.spcx_samples.argtypes = [ctypes.c_void_p]
    lib.spcx_samples.restype = ctypes.c_void_p
    lib.spcx_log_begin.argtypes = [ctypes.c_void_p, ctypes.c_long]
    lib.spcx_log_end.argtypes = [ctypes.c_void_p]
    lib.spcx_log_count.argtypes = [ctypes.c_void_p]
    lib.spcx_log_count.restype = ctypes.c_long
    lib.spcx_log_copy.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    lib.spcx_event_count.argtypes = [ctypes.c_void_p]
    lib.spcx_event_count.restype = ctypes.c_long
    lib.spcx_event_dropped.argtypes = [ctypes.c_void_p]
    lib.spcx_event_dropped.restype = ctypes.c_long
    lib.spcx_event_copy.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    lib.spcx_save.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    lib.spcx_exact_state.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_long]
    lib.spcx_exact_state.restype = ctypes.c_long
    lib.spcx_trace_begin.argtypes = [ctypes.c_void_p, ctypes.c_long]
    lib.spcx_trace_end.argtypes = [ctypes.c_void_p]
    lib.spcx_trace_json.argtypes = [ctypes.c_void_p]
    lib.spcx_trace_json.restype = ctypes.c_char_p
    lib.spcx_spectrum.argtypes = [ctypes.c_char_p, ctypes.c_long,
                                 ctypes.POINTER(ctypes.c_double), ctypes.c_int,
                                 ctypes.c_double, ctypes.c_double, ctypes.c_void_p]
    lib.spcx_spectrum.restype = ctypes.c_int
    lib.spcx_gain_reference.argtypes = [ctypes.c_void_p, ctypes.c_int]
    lib.spcx_gain_reference.restype = ctypes.c_int
    return lib


_LIB: ctypes.CDLL | None = None
IPL_FILE = BUILD / "ipl_rom.hex"

def spectrum(pcm: bytes, edges: tuple[float, ...], full_scale: float, range_db: float) -> bytes:
    """29 independently measured stereo FFT bands, packed left-high/right-low."""
    if len(pcm) < 2048 * 4 or len(pcm) % 4 or len(edges) != 30:
        raise ValueError("spectrum requires at least 2048 stereo samples and 30 band edges")
    global _LIB
    if _LIB is None:
        _LIB = library()
    boundaries = (ctypes.c_double * len(edges))(*edges)
    output = ctypes.create_string_buffer(29)
    if _LIB.spcx_spectrum(pcm, len(pcm) // 4, boundaries, 29,
                          full_scale, range_db, output) != 0:
        raise ValueError("invalid FFT spectrum parameters")
    return output.raw


def ipl_rom() -> bytes:
    """Load the local 64-byte IPL fixture, kept out of git.

    Its provenance/licence has not been verified; do not redistribute it.
    """
    if not IPL_FILE.exists():
        raise FileNotFoundError(f"missing {IPL_FILE}: write the 64 boot ROM bytes there as hex")
    rom = bytes.fromhex(IPL_FILE.read_text().replace("\n", " "))
    if len(rom) != 64:
        raise ValueError(f"{IPL_FILE} holds {len(rom)} bytes, expected 64")
    return rom


class Emulator:
    """One SPC700 + DSP instance. Times are SPC clocks from the start of the current frame."""

    def __init__(self, spc_file: bytes):
        global _LIB
        if _LIB is None:
            _LIB = library()
        self._lib = _LIB
        self._h = ctypes.c_void_p(_LIB.spcx_new())
        if _LIB.spcx_load(self._h, spc_file, len(spc_file)) != 0:
            raise ValueError("snes_spc rejected the SPC file")
        self._elapsed_clocks = 0
        ipl = ipl_rom()
        _LIB.spcx_init_rom(self._h, ipl)

    def close(self) -> None:
        if self._h:
            self._lib.spcx_delete(self._h)
            self._h = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def write_port(self, port: int, value: int, time: int = 0) -> None:
        self._lib.spcx_write_port(self._h, time, port, value & 0xFF)

    def read_port(self, port: int) -> int:
        """The value the SPC last wrote to output port `port` (read at the end of the frame)."""
        return self._lib.spcx_read_port(self._h, 0, port)

    def frame(self, clocks: int = CLOCKS_PER_FRAME) -> int:
        """Runs one frame and returns how many 16-bit PCM values (stereo interleaved) it produced."""
        if clocks < 0:
            raise ValueError("frame clocks must be non-negative")
        count = self._lib.spcx_end_frame(self._h, clocks)
        self._elapsed_clocks += clocks
        return count

    def frame_audio(self, clocks: int = CLOCKS_PER_FRAME) -> bytes:
        count = self.frame(clocks)
        return ctypes.string_at(self._lib.spcx_samples(self._h), count * 2)

    def gain_reference(self, level: int) -> None:
        """Research oracle: scale signed native MVOL/EVOL writes without SPC CPU overhead."""
        if not 0 <= level <= 16:
            raise ValueError("reference gain level must be in 0..16")
        if self._lib.spcx_gain_reference(self._h, level) != 0:
            raise RuntimeError("native DSP gain reference rejected the level")

    def log_dsp(self) -> list[tuple[int, int, int]]:
        """Return captured DSP writes as (absolute_clock, register, value), oldest first.

        Call log_start() before the desired capture window. Repeated calls do not clear the log.
        """
        return [(clock, address, value) for clock, kind, address, value in self.log_events()
                if kind == "dsp"]

    def log_start(self, max_events: int = 2_000_000) -> None:
        """Start a bounded capture, clearing this emulator's prior captured events."""
        if max_events <= 0:
            raise ValueError("max_events must be positive")
        self._lib.spcx_log_begin(self._h, max_events)

    def log_stop(self) -> None:
        self._lib.spcx_log_end(self._h)

    def trace_start(self, max_sites: int = 20000) -> None:
        """Start bounded aggregated execution/I/O evidence, independent of event capture."""
        if not 1 <= max_sites <= 1_000_000:
            raise ValueError("max_sites must be in 1..1000000")
        self._lib.spcx_trace_begin(self._h, max_sites)

    def trace_stop(self) -> None:
        self._lib.spcx_trace_end(self._h)

    def trace(self) -> dict:
        """Return observed instruction windows, accesses and call/return edges.

        See spc_archive.py for the versioned row schema. Context entries are dynamically
        observed CALL targets, not proven function boundaries. Overflow is explicit.
        """
        return json.loads(self._lib.spcx_trace_json(self._h))

    def log_events(self) -> list[tuple[int, str, int, int]]:
        """Return (absolute_clock, kind, address, value) capture events.

        Kinds are ``dsp`` for DSP writes, ``ram-write`` for CPU writes (stack write times
        are instruction-boundary), and ``ram-diff`` for values observed to differ at a frame
        boundary. RAM diffs include CPU and DSP/echo changes and cannot expose transients.
        """
        count = self._lib.spcx_event_count(self._h)
        buf = ctypes.create_string_buffer(count * 12)
        self._lib.spcx_event_copy(self._h, buf)
        raw = buf.raw
        names = {0: "dsp", 1: "ram-write", 2: "ram-diff"}
        events = []
        for i in range(0, len(raw), 12):
            events.append((int.from_bytes(raw[i:i + 8], "little"),
                           names.get(raw[i + 11], f"kind-{raw[i + 11]}"),
                           int.from_bytes(raw[i + 8:i + 10], "little"), raw[i + 10]))
        return events

    @property
    def log_dropped(self) -> int:
        """Number of events omitted after reaching the configured cap."""
        return self._lib.spcx_event_dropped(self._h)

    @property
    def elapsed_clocks(self) -> int:
        """Host-side total clocks passed to frame(), independent of frame rebasing."""
        return self._elapsed_clocks

    def exact_state(self) -> bytes:
        """Return core-serialized RAM, CPU, timers, and hidden DSP state for exact comparisons."""
        capacity = 1 << 20
        buf = ctypes.create_string_buffer(capacity)
        size = self._lib.spcx_exact_state(self._h, buf, capacity)
        if size < 0:
            raise RuntimeError(f"exact emulator state exceeds {capacity} bytes")
        return buf.raw[:size]

    def state(self) -> bytes:
        """The full state as an SPC file: RAM, DSP registers and CPU registers."""
        out = ctypes.create_string_buffer(SPC_FILE_SIZE)
        self._lib.spcx_save(self._h, out)
        return bytes(out.raw)


EXCHANGES = 40
MAX_BAD = 2
WARMUP_FRAMES = 240
ECHO_WINDOW = 8                                   # frames a request may take to echo
REQUESTS = ((0x8C, 0x9C), (0x88, 0x98), (0x0C, 0x40), (0x82, 0x83))


def accept(spc_file: bytes) -> dict:
    """The acceptance check of tools/hook_verify.py, run on the accurate emulator.

    After a warm-up, EXCHANGES DSP exchanges are sent, each with a distinct command byte that the
    driver must echo on port 3 within ECHO_WINDOW frames. The request is re-sent every frame, as
    the Mesen check does. Then $A5 is sent on port 0 and the IPL handshake (AA on port 0, BB on
    port 1) must appear. A snapshot whose $F1 has the IPL ROM bit set cannot show a switch, so
    it is rejected.
    """
    if spc_file[0x100 + 0xF1] & 0x80:
        return {"ok": 0, "bad": 0, "ipl": False, "passed": False, "reason": "IPL mapped in snapshot"}
    with Emulator(spc_file) as emu:
        for _ in range(WARMUP_FRAMES):
            emu.frame()
        ok = bad = 0
        for k in range(EXCHANGES):
            cmd = 0xC0 + (k % 64)
            first, second = REQUESTS[k % len(REQUESTS)]
            echoed = False
            for _ in range(ECHO_WINDOW):
                emu.write_port(0, 0)
                emu.write_port(1, first)
                emu.write_port(2, second)
                emu.write_port(3, cmd)
                emu.frame()
                if emu.read_port(3) == cmd:
                    echoed = True
                    break
            if echoed:
                ok += 1
            else:
                bad += 1
            emu.write_port(3, 0)
            if bad > MAX_BAD:
                break
        ipl = False
        for _ in range(120):
            emu.write_port(0, 0xA5)
            emu.frame()
            if emu.read_port(0) == 0xAA and emu.read_port(1) == 0xBB:
                ipl = True
                break
    return {"ok": ok, "bad": bad, "ipl": ipl, "passed": ok >= EXCHANGES - MAX_BAD and bad <= MAX_BAD and ipl}


TRANSPARENCY_FRAMES = 3600                        # 60 s of playback
LINGER_PORTS = {0: 0x00, 1: 0x8C, 2: 0x9C, 3: 0x00}   # what a read exchange leaves on the ports
SKIP_CONTROL = (0x08, 0x09)                       # ENVX and OUTX of each voice: sample-level readouts
SKIP_REGISTERS = {0x7C}                           # ENDX: sample-end flags move with a few clocks of timing
SIGNATURE = b"SNES-SPC700 Sound File Data v0.30\x1a\x1a"


def file_from_parts(ram: bytes, dsp: bytes | None, regs: bytes) -> bytes:
    """An SPC file for the emulator, from RAM (64 KB), DSP registers and the SPC header registers
    regs = PCl PCh A X Y PSW SP. The IPL bytes are the RAM bytes under the boot ROM."""
    header = bytearray(0x100)
    header[0:len(SIGNATURE)] = SIGNATURE
    header[0x25:0x2C] = bytes(regs[:7])
    dsp = bytes(dsp) if dsp is not None else bytes(128)
    return bytes(header) + bytes(ram) + dsp + bytes(0x40) + bytes(ram[0xFFC0:0x10000])


def transparent(plain: bytes, hooked: bytes, frames: int = TRANSPARENCY_FRAMES) -> bool:
    """True when the hooked song's control registers match the plain song's in every frame.

    The hooked copy also gets the leftover values of a read exchange (LINGER_PORTS) from the
    middle of the run, because the exchange writes ports 1-3. ENVX, OUTX and ENDX are skipped,
    since they move with the sample phase when a hook shifts timing by a few clocks.
    """
    linger_at = frames // 2
    with Emulator(plain) as a, Emulator(hooked) as b:
        for i in range(frames):
            if i == linger_at:
                for port, value in LINGER_PORTS.items():
                    b.write_port(port, value)
            a.frame()
            b.frame()
            da = a.state()[0x10100:0x10180]
            db = b.state()[0x10100:0x10180]
            for reg in range(128):
                if (reg & 0x0F) in SKIP_CONTROL or reg in SKIP_REGISTERS:
                    continue
                if da[reg] != db[reg]:
                    return False
    return True
