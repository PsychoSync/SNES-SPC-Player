"""SPC700 instruction lengths and a reachability walk over a saved SPC RAM image.

Lengths come from Anomie's SPC700 documentation (operand patterns): one opcode byte plus the
operand bytes. Relative branches always keep their displacement in the last byte.
"""

from __future__ import annotations

# One row per high opcode nibble (x0 .. xF), low nibble in order.
_ROWS = [
    [1, 1, 2, 3, 2, 3, 1, 2, 2, 3, 3, 2, 3, 1, 3, 1],
    [2, 1, 2, 3, 2, 3, 3, 2, 3, 1, 2, 2, 1, 1, 3, 3],
    [1, 1, 2, 3, 2, 3, 1, 2, 2, 3, 3, 2, 3, 1, 3, 2],
    [2, 1, 2, 3, 2, 3, 3, 2, 3, 1, 2, 2, 1, 1, 2, 3],
    [1, 1, 2, 3, 2, 3, 1, 2, 2, 3, 3, 2, 3, 1, 3, 2],
    [2, 1, 2, 3, 2, 3, 3, 2, 3, 1, 2, 2, 1, 1, 3, 3],
    [1, 1, 2, 3, 2, 3, 1, 2, 2, 3, 3, 2, 3, 1, 3, 1],
    [2, 1, 2, 3, 2, 3, 3, 2, 3, 1, 2, 2, 1, 1, 2, 1],
    [1, 1, 2, 3, 2, 3, 1, 2, 2, 3, 3, 2, 3, 2, 1, 3],
    [2, 1, 2, 3, 2, 3, 3, 2, 2, 2, 2, 2, 1, 1, 1, 1],
    [1, 1, 2, 3, 2, 3, 1, 2, 2, 3, 3, 2, 3, 2, 1, 1],
    [2, 1, 2, 3, 2, 3, 3, 2, 3, 1, 2, 2, 1, 1, 1, 1],
    [1, 1, 2, 3, 2, 3, 1, 2, 2, 3, 3, 2, 3, 2, 1, 1],
    [2, 1, 2, 3, 2, 3, 3, 2, 2, 2, 2, 2, 1, 1, 3, 1],
    [1, 1, 2, 3, 2, 3, 1, 2, 2, 3, 3, 2, 3, 1, 1, 1],
    [2, 1, 2, 3, 2, 3, 3, 2, 2, 2, 3, 2, 1, 1, 2, 1],
]
LENGTHS = [n for row in _ROWS for n in row]

COND_BRANCHES = {0x10, 0x30, 0x50, 0x70, 0x90, 0xB0, 0xD0, 0xF0}   # BPL, BMI, BVC, BVS, BCC, BCS, BNE, BEQ
CBNE_DBNZ = {0x2E, 0xDE, 0x6E, 0xFE}
BRA = 0x2F
CALL = 0x3F
PCALL = 0x4F
JMP_ABS = 0x5F
JMP_INDIRECT = 0x1F
RETURNS = {0x0F, 0x6F, 0x7F, 0xEF, 0xFF}      # BRK, RET, RETI, SLEEP, STOP

# Port-0 reads that copy the port into a register: MOV A,$F4 / MOV X,$F4 / MOV Y,$F4.
PORT0_READS = {0xE4: "A", 0xF8: "X", 0xEB: "Y"}
DISPATCH_WORDS = 16                               # entries followed in a JMP [!a+X] table


def is_relative(op: int) -> bool:
    """Conditional branches, BBS/BBC (low nibble 3), CBNE and DBNZ. The displacement is the last byte."""
    return op in COND_BRANCHES or op in CBNE_DBNZ or (op & 0x0F) == 0x03


def displacement_target(ram, pc: int, length: int) -> int:
    rel = ram[(pc + length - 1) & 0xFFFF]
    return (pc + length + (rel - 256 if rel > 127 else rel)) & 0xFFFF


def return_addresses(ram: bytes | bytearray, sp: int) -> list[int]:
    """Plausible return addresses on the saved stack: words that follow a CALL, PCALL or TCALL.

    The driver is usually saved inside a routine, so the main loop is reached through these.
    """
    found = []
    for addr in range(0x100 + ((sp + 1) & 0xFF), 0x200 - 1, 2):
        ret = ram[addr] | ram[addr + 1] << 8
        if ret < 3 or ret > 0xFFFF:
            continue
        if ram[ret - 3] == CALL or ram[ret - 2] == PCALL or (ram[ret - 1] & 0x0F) == 0x01:
            found.append(ret)
    return found


class Walk:
    """Instructions reachable from the entry points, following fall-through, branches, jumps and calls.

    starts: address -> length of each reached instruction
    targets: addresses that a reached instruction jumps, calls or branches to
    Indirect jumps (JMP [!a+X]) are followed through the first DISPATCH_WORDS entries of their
    table. Vectors used by TCALL are not read.
    """

    def __init__(self, ram: bytes | bytearray, entries: list[int]):
        self.ram = ram
        self.starts: dict[int, int] = {}
        self.targets: set[int] = set()
        self._run([e & 0xFFFF for e in entries])
        # Command dispatch tables: JMP [!a+X] jumps through the words at a (X is unknown, so
        # the first DISPATCH_WORDS entries are followed). Repeat until nothing new is reached.
        while True:
            seeds = [a for a in self._indirect_entries() if a not in self.starts]
            if not seeds:
                break
            self._run(seeds)

    def _indirect_entries(self) -> list[int]:
        found = []
        for addr in list(self.starts):
            if self.ram[addr] != JMP_INDIRECT:
                continue
            table = self.ram[(addr + 1) & 0xFFFF] | self.ram[(addr + 2) & 0xFFFF] << 8
            for k in range(0, 2 * DISPATCH_WORDS, 2):
                word = self.ram[(table + k) & 0xFFFF] | self.ram[(table + k + 1) & 0xFFFF] << 8
                if 0x0200 <= word < 0xFFC0:
                    self.targets.add(word)
                    found.append(word)
        return found

    def _run(self, entries: list[int]) -> None:
        ram = self.ram
        work = list(entries)
        while work:
            pc = work.pop()
            while pc not in self.starts:
                op = ram[pc]
                n = LENGTHS[op]
                if pc + n > 0x10000:
                    break
                self.starts[pc] = n
                if op in RETURNS or op == JMP_INDIRECT:
                    break
                if op == BRA:
                    self._follow(displacement_target(ram, pc, n), work)
                    break
                if op == JMP_ABS:
                    self._follow(ram[pc + 1] | ram[pc + 2] << 8, work)
                    break
                if op == CALL:
                    self._follow(ram[pc + 1] | ram[pc + 2] << 8, work)
                elif op == PCALL:
                    self._follow(0xFF00 | ram[pc + 1], work)
                elif is_relative(op):
                    self._follow(displacement_target(ram, pc, n), work)
                pc = (pc + n) & 0xFFFF

    def _follow(self, target: int, work: list[int]) -> None:
        self.targets.add(target)
        work.append(target)
