"""SPC700 hook for track switching and DSP register exchange, for any driver.

A driver that runs its own sequencer writes the DSP and reads its ports all the time. The hook
is a JMP over the instructions at one such hot site. tools/spc_probe.py finds the site by
running the driver offline, and the site is only used when its code is in the verified table
(hook_sites.json). The JMP goes to a trampoline in a free run of SPC RAM, which does the
following:

* port 0 = $A5: re-enter the IPL ROM so the next song can be uploaded.
* port 0 = 0 and port 3 >= $C0: a DSP register exchange (below), then the driver goes on.
* anything else: nothing.

Then the trampoline restores A, X, PSW and the DSP address register ($F2), runs the
instructions the JMP replaced, and jumps back to the driver.

EXCHANGE: the 65816 puts two DSP register numbers in ports 1 and 2, then a command byte in
port 3. The SPC writes the first register, reads both registers back into ports 1 and 2 and
echoes the command byte on port 3. The echo tells the 65816 that the values are valid.

The exchange does not use port 0 as a command: the driver reads that port for its own game
commands.

All the hook's own memory and port accesses are absolute, so the driver's P flag (direct page
1) does not change what they touch.
"""

from __future__ import annotations

import hashlib
import json
from bisect import bisect_right as _bisect_right
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path

import spc700
import spc_probe

HOOK_MAGIC = 0xA5
EXCHANGE_BASE = 0xC0
IPL_ENTRY = 0xFFC0
PROBE_CYCLES = 368_640_000                       # 6 minutes of SPC time (1.024 MHz): the free-RAM test needs the later sections

# Verified read sites: hook_sites.json maps site_key(...) to the read address and its notes.
SITE_TABLE = Path(__file__).resolve().parent / "hook_sites.json"
KEY_BEFORE, KEY_AFTER = 8, 16                     # code bytes around the read that identify the driver

# The trampoline goes into a long run of zeros outside the DSP echo buffer and outside every
# instruction the walk reaches. Short gaps are not safe: some are live driver variables.
WINDOW_LO = 0x0200
WINDOW_END = 0xFFC0

HOOK_NONE, HOOK_FULL = 0, 3

JMP = 0x5F                                        # JMP !abs
LINK = 3                                          # the JMP that joins two pieces of the trampoline
MIN_RUN = 8                                       # free runs shorter than this are not used


NO_HOOK_OPS = {0x0F, 0x1F, 0x3F, 0x4F, 0x5F, 0x6F, 0x7F, 0xEF, 0xFF}  # BRK JMP CALL PCALL JMP RET RETI SLEEP STOP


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

    The trampoline runs the original instruction unchanged, so any form that addresses $00F4
    (direct or absolute) can take the hook. Only the verifier decides whether it is the idle poll.
    """
    hits = []
    for pc, total in probe.get("port_sites", []):
        size = spc700.LENGTHS[ram[pc]]
        operand = [ram[(pc + i) & 0xFFFF] for i in range(1, size)]
        if (size == 2 and operand == [0xF4]) or (size == 3 and operand == [0xF4, 0x00]):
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
    """(start, length) runs of zero bytes that the probe never touched and that are not reserved."""
    free = bytearray(0x10000)
    for start, length in untouched:
        free[start:start + length] = b"\x01" * length
    runs: list[tuple[int, int]] = []
    start = None
    for i in range(WINDOW_LO, WINDOW_END + 1):
        ok = i < WINDOW_END and free[i] and ram[i] == 0 and i not in reserved
        if ok and start is None:
            start = i
        elif not ok and start is not None:
            runs.append((start, i - start))
            start = None
    return runs


def site_key(ram, addr: int) -> str:
    """Identifies a driver by the code bytes around one of its port-0 reads."""
    chunk = bytes(ram[(addr - KEY_BEFORE + i) & 0xFFFF] for i in range(KEY_BEFORE + KEY_AFTER))
    return hashlib.md5(chunk).hexdigest()


@lru_cache(maxsize=1)
def verified_sites() -> dict[str, dict]:
    """The verified table: site_key -> {"addr": int, ...}. Empty when the file is missing."""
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


def _trampoline(ram, covered: list[tuple[int, int]]) -> list:
    """The trampoline units for a hook over the covered instructions (see _place for the layout)."""
    a = _Asm()
    for name in ("save_a", "save_x", "save_p", "save_dsp"):     # scratch: A, X, PSW, the DSP address
        a.label(name)
        a.raw(0)

    # Exchange: entered with X = the command, A free. Restores $F2 from the scratch byte.
    a.label("exchange")
    a.ins(0xE5, 0x00F2)                                      # MOV A,!$F2
    a.ins(0xC5, "save_dsp")                                  # MOV !save_dsp,A
    for src, dst in ((0xF5, 0xF2), (0xF6, 0xF3)):            # register number to $F2, value to $F3
        a.ins(0xE5, src)
        a.ins(0xC5, dst)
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
    a.raw(0xE8, 0x80)                                        # MOV A,#$80
    a.ins(0xC5, 0x00F1)                                      # MOV !$F1,A: IPL ROM on
    a.ins(JMP, IPL_ENTRY)
    return a.units


def _place(units: list, runs: list[tuple[int, int]]) -> tuple[list[tuple[int, bytes]], int] | None:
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
    return placed, labels["tramp"]


def install_driver_hook(ram: bytearray, dsp: bytes | None = None, regs: bytes | None = None,
                        site: int | None = None, probe: dict | None = None) -> int:
    """Hook a driver at a hot site and put the trampoline in free RAM.

    ``regs`` are the SPC header registers (PCl PCh A X Y PSW SP, bytes 0x25..0x2B). ``dsp``
    (the 128 DSP registers) keeps the trampoline out of sample data and the echo buffer.
    ``probe`` is a spc_probe.run result for this RAM; without it the driver is run here.

    Without ``site`` the hot sites the probe finds are tried, hottest first, and only those whose
    code is in the verified table (hook_sites.json, see site_key) are hooked. ``site`` installs at
    that address whatever the table says; the verification tool uses it to test candidates.
    Returns HOOK_FULL (song switching and DSP exchange) or HOOK_NONE; ``ram`` is only modified
    when the hook is installed.
    """
    if regs is None:
        return HOOK_NONE
    if probe is None:
        probe = spc_probe.run(spc_probe.image_from_parts(ram, dsp, regs), PROBE_CYCLES)
    if probe["halted"]:
        return HOOK_NONE
    walk = _walk(ram, regs[0] | regs[1] << 8, regs[6])
    targets = set(walk.targets) | set(probe["targets"])
    if site is not None:
        candidates = [site]
    else:
        table = verified_sites()
        candidates = [a for a in port0_read_sites(ram, probe) if site_key(ram, a) in table]
    free = None
    for addr in candidates:
        covered = covered_instructions(ram, addr, targets)
        if covered is None:
            continue
        if free is None:
            free = sorted(_free_runs(ram, _reserved(ram, dsp, walk), probe.get("free", [])),
                          key=lambda run: -run[1])
        placed = _place(_trampoline(ram, covered), [run for run in free if run[1] >= MIN_RUN])
        if placed is None:
            continue
        pieces, entry = placed
        for base, data in pieces:
            ram[base:base + len(data)] = data
        ram[addr:addr + 3] = bytes([JMP, entry & 0xFF, entry >> 8])
        return HOOK_FULL
    return HOOK_NONE
