"""SPC700 hook for track switching and DSP register exchange, for any driver.

A driver that runs its own sequencer reads its ports all the time. The hook is a JMP over the
instructions at one of its hot port-0 reads. tools/spc_probe.py finds the sites by running the
driver offline. The hottest site in the accepted table (hook_sites.json, see tools/hook_verify.py)
that can take the hook is used. The hook is kept only when
the driver's DSP write stream stays the same (the probe hashes it), with the exchange's leftover
port values present (see below), so a hooked song plays the same notes as an unhooked one. The
JMP goes to a trampoline in RAM the driver never touched in that run, which does the following:

* port 0 = $A5: re-enter the IPL ROM so the next song can be uploaded.
* port 0 = 0 and port 3 >= $C0: a DSP register exchange (below), then the driver goes on.
* anything else: nothing.

Then the trampoline restores A, X, PSW and the DSP address register ($F2), runs the
instructions the JMP replaced, and jumps back to the driver.

EXCHANGE: the 65816 puts two DSP register numbers in ports 1 and 2, then a command byte in
port 3. The SPC writes the first register, reads both registers back into ports 1 and 2 and
echoes the command byte on port 3. The echo tells the 65816 that the values are valid.

The exchange does not use port 0, which the driver reads for its own game commands. It does
use ports 1-3, and it leaves its request bytes there. install_driver_hook keeps a hook only when
the driver's DSP stream is unchanged with those leftover values present.

By default the hook's own memory and port accesses are absolute, independent of the P flag.
The optional fast idle check is only for validated direct-page-zero scheduler entries.
"""

from __future__ import annotations

import hashlib
import json
from functools import lru_cache
from pathlib import Path

import spc700
import spc_accurate
import spc_probe

HOOK_MAGIC = 0xA5
EXCHANGE_BASE = 0xC0
IPL_ENTRY = 0xFFC0
PROBE_CYCLES = 368_640_000                       # 6 minutes of SPC time (1.024 MHz): the free-RAM test needs the later sections
MAX_TRIES = 4                                    # hot sites tried per song, hottest first (each try is one probe run)

# Accepted read sites: hook_sites.json maps site_key(...) to the accepted read and its notes.
SITE_TABLE = Path(__file__).resolve().parent / "hook_sites.json"
KEY_BEFORE, KEY_AFTER = 8, 16                     # code bytes around the read that identify the driver

# The trampoline goes into RAM the probe never touched in its run, outside the DSP echo buffer,
# the sample data and every instruction the walk reaches. WINDOW_LO keeps it off the zero page
# and the stack page.
WINDOW_LO = 0x0200
WINDOW_END = 0xFFC0

HOOK_NONE, HOOK_FULL = 0, 3

JMP = 0x5F                                        # JMP !abs
LINK = 3                                          # the JMP that joins two pieces of the trampoline
MIN_RUN = 8                                       # free runs shorter than this are not used

NO_HOOK_OPS = {0x0F, 0x1F, 0x3F, 0x4F, 0x5F, 0x6F, 0x7F, 0xEF, 0xFF}  # BRK JMP CALL PCALL JMP RET RETI SLEEP STOP
LINGER_PORTS = spc_accurate.LINGER_PORTS


def covered_instructions(ram, addr: int, targets: set[int]) -> list[tuple[int, int]] | None:
    """The instructions the JMP replaces at addr: at least 3 bytes, moved into the trampoline.

    Returns None when they cannot be moved: a call, return, jump or TCALL in the run, a branch
    that is not the last instruction, or a jump target inside the run (addr itself may be one).
    """
    run: list[tuple[int, int]] = []
    pc, size = addr, 0
    while size < 3:
        op = ram[pc]
        if op in NO_HOOK_OPS or (op & 0x0F) == 0x01:
            return None
        n = spc700.LENGTHS[op]
        run.append((pc, n))
        size += n
        pc = (pc + n) & 0xFFFF
        if size < 3 and (spc700.is_relative(op) or op == spc700.BRA):
            return None
    if any(start in targets for start, _ in run[1:]):
        return None
    return run


def port0_read_sites(ram, probe: dict) -> list[int]:
    """Instructions that read port 0 ($F4) and that the probe executed, hottest first.

    Only port 0 is used: the exchange (see the module docstring) writes ports 1-3 and would
    otherwise reach a driver's command reads on those ports.
    """
    hits = []
    for pc, total in probe.get("port_sites", []):
        size = spc700.LENGTHS[ram[pc]]
        operand = [ram[(pc + i) & 0xFFFF] for i in range(1, size)]
        direct = size == 2 and operand == [0xF4]
        absolute = size == 3 and operand == [0xF4, 0x00]
        if direct or absolute:
            hits.append((pc, total))
    return [pc for pc, _ in sorted(hits, key=lambda hit: (-hit[1], hit[0]))]


def _sample_ranges(ram, dsp: bytes | None) -> set[int]:
    """Bytes the DSP reads that the CPU never does: the sample directory and every BRR block in it."""
    used: set[int] = set()
    if dsp is None:
        return used
    directory = dsp[0x5D] << 8
    used.update((directory + i) & 0xFFFF for i in range(0x400))
    for entry in range(256):
        base = (directory + 4 * entry) & 0xFFFF
        for addr in (ram[base] | ram[(base + 1) & 0xFFFF] << 8,
                     ram[(base + 2) & 0xFFFF] | ram[(base + 3) & 0xFFFF] << 8):
            while addr not in used:
                used.update((addr + i) & 0xFFFF for i in range(9))
                if ram[addr] & 0x01:                 # END flag: the sample ends in this block
                    break
                addr = (addr + 9) & 0xFFFF
    return used


def _reserved(ram, dsp: bytes | None, walk) -> set[int]:
    """Bytes the trampoline must not use: code the walk reaches, sample data and the echo buffer."""
    reserved = set()
    for start, length in walk.starts.items():
        reserved.update(range(start, start + length))
    reserved |= _sample_ranges(ram, dsp)
    if dsp is not None:
        echo = dsp[0x6D] << 8
        length = max((dsp[0x7D] & 0x0F) * 2048, 4)
        reserved.update((echo + i) & 0xFFFF for i in range(length))
    return reserved


def _free_runs(ram, reserved: set[int], untouched: list) -> list[tuple[int, int]]:
    """(start, length) runs of RAM that the probe never touched and that are not reserved.

    The probe's untouched runs cover six minutes of playback. Any byte value is allowed, since
    a driver's tables are often non-zero; the hook's transparency check catches a driver that
    reads a run later.
    """
    free = bytearray(0x10000)
    for start, length in untouched:
        free[start:start + length] = b"\x01" * length
    runs: list[tuple[int, int]] = []
    start = None
    for i in range(WINDOW_LO, WINDOW_END + 1):
        ok = i < WINDOW_END and free[i] and i not in reserved
        if ok and start is None:
            start = i
        elif not ok and start is not None:
            runs.append((start, i - start))
            start = None
    return runs


def hot_sites(ram, probe: dict) -> list[int]:
    """Every instruction the probe executed, most frequent first. The experimental (audio) policy
    tries these, so a driver without a port-0 read in its loop can still be hooked."""
    return [pc for pc, _ in sorted(probe.get("exec_sites", []), key=lambda hit: (-hit[1], hit[0]))]


def site_key(ram, addr: int) -> str:
    """Identifies a driver by the code bytes around one of its port-0 reads."""
    chunk = bytes(ram[(addr - KEY_BEFORE + i) & 0xFFFF] for i in range(KEY_BEFORE + KEY_AFTER))
    return hashlib.md5(chunk).hexdigest()


@lru_cache(maxsize=1)
def verified_sites() -> dict[str, dict]:
    """The accepted table: site_key -> {"read": ..., "verified": ...}. Empty when the file is missing."""
    if not SITE_TABLE.exists():
        return {}
    return json.loads(SITE_TABLE.read_text())


def _walk(ram, pc: int, sp: int | None) -> spc700.Walk:
    """Code the driver reaches from its saved PC and from the return addresses on its stack."""
    entries = [pc] + (spc700.return_addresses(ram, sp) if sp is not None else [])
    return spc700.Walk(ram, entries)


class _Asm:
    """Trampoline builder. Its units are laid out later, possibly across several free runs (_place).

    A unit is a label (no bytes), raw bytes, a 3-byte instruction with an absolute operand (an
    address, or a label name), or a sequence of units that must stay together.
    """

    def __init__(self):
        self.units: list = []

    def label(self, name: str) -> None:
        self.units.append(("label", name))

    def raw(self, *values) -> None:
        data = bytearray()
        for value in values:
            data.extend(value if isinstance(value, (bytes, bytearray)) else [value & 0xFF])
        self.units.append(("raw", bytes(data)))

    def ins(self, opcode: int, operand: int | str) -> None:
        self.units.append(("abs", opcode, operand))

    def branch(self, opcode: int, name: str) -> None:
        """A conditional branch to name, as the inverted branch over a JMP so the target can be far."""
        self.units.append(("seq", [("raw", bytes([opcode ^ 0x20, 3])), ("abs", JMP, name)]))


def _unit_size(unit) -> int:
    kind = unit[0]
    if kind == "label":
        return 0
    if kind == "raw":
        return len(unit[1])
    if kind == "abs":
        return 3
    return sum(_unit_size(sub) for sub in unit[1])


def _unit_bytes(unit, labels: dict[str, int]) -> bytes:
    kind = unit[0]
    if kind == "raw":
        return unit[1]
    if kind == "abs":
        target = unit[2] if isinstance(unit[2], int) else labels[unit[2]]
        return bytes([unit[1]]) + (target & 0xFFFF).to_bytes(2, "little")
    if kind == "seq":
        return b"".join(_unit_bytes(sub, labels) for sub in unit[1])
    return b""


def _trampoline(ram, covered: list[tuple[int, int]], fast_idle: bool = False) -> list:
    """The trampoline units for a hook over the covered instructions (see _place for the layout)."""
    a = _Asm()
    for name in ("save_a", "save_x", "save_p", "save_dsp"):     # scratch: A, X, PSW, the DSP address
        a.label(name)
        a.raw(0)

    # Exchange: entered with X = the command, A free. Restores $F2 from the scratch byte.
    a.label("exchange")
    a.ins(0xE5, 0x00F2)                                      # MOV A,!$F2
    a.ins(0xC5, "save_dsp")                                  # MOV !save_dsp,A
    a.ins(0xE5, 0xF5)                                        # first register number (bit 7 = read)
    a.ins(0xC5, 0xF2)                                        # MOV !$F2,A: sets the DSP address
    a.branch(0x30, "xread")                                  # BMI: a read leaves the DSP data alone
    a.ins(0xE5, 0xF6)                                        # a write: the value on port 2 ...
    a.ins(0xC5, 0xF3)                                        # ... goes to that register
    a.label("xread")
    a.ins(0xE5, 0xF3)                                        # read the register back ...
    a.ins(0xC5, 0xF5)                                        # ... into port 1
    a.ins(0xE5, 0xF6)                                        # second register number
    a.raw(0x08, 0x80)                                        # OR A,#$80: always a read
    a.ins(0xC5, 0xF2)
    a.ins(0xE5, 0xF3)
    a.ins(0xC5, 0xF6)                                        # ... into port 2
    a.ins(0xC9, 0x00F7)                                      # MOV !$F7,X: echo the command
    a.ins(0xE5, "save_dsp")
    a.ins(0xC5, 0x00F2)
    a.ins(JMP, "restore")

    # Service: port 0 = 0 with port 3 >= $C0 is an exchange; port 0 = $A5 switches the IPL on.
    a.label("tramp")
    if fast_idle:
        # Bit branches preserve flags and all registers on the frequent idle path.
        for opcode, port, target in ((0xF3, 0xF4, "service"),
                                     (0xE3, 0xF7, "displaced"),
                                     (0xC3, 0xF7, "displaced")):
            a.units.append(("seq", [("raw", bytes((opcode, port, 3))),
                                    ("abs", JMP, target)]))
    a.label("service")
    a.ins(0xC5, "save_a")                                    # MOV !save_a,A
    a.ins(0xC9, "save_x")                                    # MOV !save_x,X
    a.raw(0x0D, 0xAE)                                        # PUSH PSW; POP A
    a.ins(0xC5, "save_p")                                    # the driver's flags
    a.ins(0xE5, 0x00F4)                                      # MOV A,!$F4
    a.branch(0xD0, "nonzero")                                # BNE: port 0 is not 0
    a.ins(0xE9, 0x00F7)                                      # MOV X,!$F7
    a.raw(0xC8, EXCHANGE_BASE)                               # CMP X,#$C0
    a.branch(0x90, "restore")                                # BCC: not an exchange command
    a.ins(JMP, "exchange")
    a.label("nonzero")
    a.raw(0x68, HOOK_MAGIC)                                  # CMP A,#$A5
    a.branch(0xD0, "restore")                                # BNE: any other value goes on
    a.ins(JMP, "ipl")

    a.label("restore")
    a.ins(0xE5, "save_p")                                    # MOV A,!save_p
    a.raw(0x2D)                                              # PUSH A (the flags)
    a.ins(0xE5, "save_a")
    a.ins(0xE9, "save_x")
    a.raw(0x8E)                                              # POP PSW

    a.label("displaced")
    # The covered instructions, moved here. A relative branch goes last and its taken path
    # jumps on to the target; its not-taken path goes on to the instruction after the run.
    for start, n in covered[:-1]:
        a.raw(bytes(ram[(start + i) & 0xFFFF] for i in range(n)))
    start, n = covered[-1]
    body = bytes(ram[(start + i) & 0xFFFF] for i in range(n))
    fall = (start + n) & 0xFFFF
    if body[0] == spc700.BRA:
        a.ins(JMP, spc700.displacement_target(ram, start, n))
    elif spc700.is_relative(body[0]):
        # The branch with displacement +3 jumps over the first JMP to the second one.
        a.units.append(("seq", [("raw", body[:-1] + bytes([3])),
                                ("abs", JMP, fall),
                                ("abs", JMP, spc700.displacement_target(ram, start, n))]))
    else:
        a.raw(body)
        a.ins(JMP, fall)

    a.label("ipl")
    # Silence the old DSP before IPL takes over and its sample RAM is replaced.
    a.raw(0x20, 0x8F, 0x6C, 0xF2, 0x8F, 0x60, 0xF3)          # CLRP; FLG = mute/echo-disabled
    a.raw(0xE8, 0x80)                                        # MOV A,#$80
    a.ins(0xC5, 0x00F1)                                      # MOV !$F1,A: IPL ROM on
    a.ins(JMP, IPL_ENTRY)
    return a.units


def _place(units: list, runs: list[tuple[int, int]], *,
           addresses: dict[str, int] | None = None) -> tuple[list[tuple[int, bytes]], int] | None:
    """Lay the units out across the runs, in order, joining the pieces with JMPs.

    Returns ([(address, bytes)], the address of the "tramp" label), or None when the runs are too small.
    """
    labels: dict[str, int] = {}
    pieces: list[tuple[int, list]] = []
    run = iter(runs)
    base, cap = next(run, (0, 0))
    if cap == 0:
        return None
    used, current, link = 0, [], 0
    for unit in units:
        if unit[0] == "label":
            labels[unit[1]] = base + used
            current.append(unit)
            continue
        size = _unit_size(unit)
        if used + size + LINK > cap:
            name = f"link{link}"
            link += 1
            current.append(("abs", JMP, name))
            pieces.append((base, current))
            base, cap = next(run, (0, 0))
            if cap == 0:
                return None
            labels[name] = base
            used, current = 0, []
        if size + LINK > cap:
            return None
        current.append(unit)
        used += size
    pieces.append((base, current))
    placed = [(addr, b"".join(_unit_bytes(unit, labels) for unit in chunk)) for addr, chunk in pieces]
    if addresses is not None:
        addresses.update(labels)
    return placed, labels["tramp"]


def _transparent(plain_ram: bytes, hooked_ram: bytes, dsp: bytes | None, regs: bytes) -> bool:
    """True when the hooked song's control registers match the unhooked song's over a minute of
    playback, with a read exchange's leftover port values in the hooked run (spc_accurate.transparent).
    The probe's DSP stream is not enough: it missed a hook that silenced a song in the accurate emulator."""
    return spc_accurate.transparent(spc_accurate.file_from_parts(plain_ram, dsp, regs),
                                    spc_accurate.file_from_parts(hooked_ram, dsp, regs))


def install_driver_hook(ram: bytearray, dsp: bytes | None = None, regs: bytes | None = None,
                        probe: dict | None = None, site: int | None = None,
                        gate=None, table: dict | None = None, sites: str = "port0",
                        fast_idle: bool = False) -> int:
    """Hook a driver at an accepted port-0 read, if the hook leaves its DSP stream unchanged.

    ``regs`` are the SPC header registers (PCl PCh A X Y PSW SP, bytes 0x25..0x2B). ``dsp``
    (the 128 DSP registers) keeps the trampoline out of sample data and the echo buffer.
    ``probe`` is a spc_probe.run result for this RAM; without it the driver is run here.

    ``sites`` picks the candidate order: "port0" (the port-0 reads, hottest first) or "hot" (any
    executed instruction, see hot_sites). Only sites whose code is in ``table`` (default: the
    accepted hook_sites.json, see site_key) are tried, up to MAX_TRIES. ``site`` tries that address
    whatever the table says; the verifier uses it for candidates. A site is kept only when its
    trampoline fits in untouched RAM and ``gate(plain_ram, hooked_ram, dsp, regs)`` accepts it
    (default: the accurate emulator shows the same control registers over a minute of playback,
    see _transparent). Returns HOOK_FULL (song switching and DSP exchange) or HOOK_NONE;
    ``ram`` is only modified when the hook is installed.
    """
    if regs is None:
        return HOOK_NONE
    if probe is None:
        probe = spc_probe.run(spc_probe.image_from_parts(bytes(ram), dsp, regs), PROBE_CYCLES)
    if probe["halted"]:
        return HOOK_NONE
    walk = _walk(ram, regs[0] | regs[1] << 8, regs[6])
    targets = set(walk.targets) | set(probe["targets"])
    free = None
    if site is not None:
        candidates = [site]
    else:
        table = verified_sites() if table is None else table
        ordered = hot_sites(ram, probe) if sites == "hot" else port0_read_sites(ram, probe)
        candidates = [a for a in ordered if site_key(ram, a) in table][:MAX_TRIES]
    for addr in candidates:
        covered = covered_instructions(ram, addr, targets)
        if covered is None:
            continue
        if free is None:
            free = sorted(_free_runs(ram, _reserved(ram, dsp, walk), probe.get("free", [])),
                          key=lambda run: -run[1])
        placed = _place(_trampoline(ram, covered, fast_idle),
                        [run for run in free if run[1] >= MIN_RUN])
        if placed is None:
            continue
        pieces, entry = placed
        trial = bytearray(ram)
        for base, data in pieces:
            trial[base:base + len(data)] = data
        trial[addr:addr + 3] = bytes([JMP, entry & 0xFF, entry >> 8])
        if not (gate or _transparent)(bytes(ram), bytes(trial), dsp, regs):
            continue
        ram[:] = trial
        return HOOK_FULL
    return HOOK_NONE
