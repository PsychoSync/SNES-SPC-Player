"""SPC700 hook for drivers that poll port 0 (Chrono Trigger's does).

The driver CALLs HOOK_POLL_ADDR from its main loop, about 24,000 times a
second. The hook replaces the start of that routine with a JMP to a few bytes
of code placed in a long zero run of SPC RAM. It handles two commands and
passes everything else to the driver:

* $A5 on port 0: re-enter the IPL ROM so the next song can be uploaded.
* $C0-$FF on port 3: a DSP register exchange (below).

The exchange must not use port 0: the driver also reads that port from its
own timer routine and would take the exchange for a game command.

EXCHANGE: the 65816 puts two DSP register numbers in ports 1 and 2, then a
command byte in port 3. The SPC reads the two registers (or writes one, see
EXCHANGE), puts their values in ports 1 and 2 and finally echoes the command
byte on port 3. The echo tells the 65816 that the values are valid.
"""

from __future__ import annotations

HOOK_POLL_ADDR = 0x0B96
HOOK_SIG = bytes([0xF8, 0xF4, 0xD0, 0x03, 0x6F])     # MOV X,$F4; BNE +3; RET
HOOK_MAGIC = 0xA5
EXCHANGE_BASE = 0xC0
ORIGINAL_PATH = 0x0B9D                               # driver code for other commands
IPL_ENTRY = 0xFFC0

# The hook goes into a long run of zeros outside the DSP echo buffer. Short
# gaps are not safe: some are live driver variables (page 1 of Chrono Trigger
# songs has tables with zero entries that are written later).
WINDOW_LO = 0x0200
WINDOW_END = 0xFFC0
MIN_RUN = 64

HOOK_NONE, HOOK_FULL = 0, 3

# Entered with PSW pushed and X = the command from port 3. The driver may
# call the poll with live registers, so everything the exchange touches
# (A, PSW and the DSP address register) is restored.
# Ports 1 and 2 carry two register numbers (bit 7 set makes the access a read)
# and return their values. A first register number without bit 7 is a write of
# the value in port 2 instead; the second read then returns a dummy.
EXCHANGE = bytes([
    0x2D,                    # PUSH A
    0xE4, 0xF2,              # MOV A,$F2
    0x2D,                    # PUSH A         DSP address the driver had selected
    0xE4, 0xF5,              # MOV A,$F5      first register number
    0xC4, 0xF2,              # MOV $F2,A
    0xE4, 0xF6,              # MOV A,$F6      value to write
    0xC4, 0xF3,              # MOV $F3,A      (ignored for registers >= $80)
    0xE4, 0xF3,              # MOV A,$F3      read the register back
    0xC4, 0xF5,              # MOV $F5,A
    0xE4, 0xF6,              # MOV A,$F6      second register number
    0x08, 0x80,              # OR A,#$80      always a read
    0xC4, 0xF2,              # MOV $F2,A
    0xE4, 0xF3,              # MOV A,$F3
    0xC4, 0xF6,              # MOV $F6,A
    0xD8, 0xF7,              # MOV $F7,X      echo the command
    0xAE,                    # POP A
    0xC4, 0xF2,              # MOV $F2,A
    0xAE,                    # POP A
    0x8E,                    # POP PSW
    0x6F,                    # RET
])


def dispatcher(exchange: int) -> bytes:
    """Entry code: port 0 command $A5 or driver command, port 3 exchange, else return."""
    return bytes([
        0x0D,                    # PUSH PSW       the poll must leave the flags alone
        0xF8, 0xF4,              # MOV X,$F4
        0xD0, 0x0B,              # BNE cmd
        0xF8, 0xF7,              # MOV X,$F7
        0xC8, EXCHANGE_BASE,     # CMP X,#$C0
        0xB0, 0x02,              # BCS ex
        0x8E,                    # POP PSW
        0x6F,                    # RET
        0x5F, exchange & 0xFF, exchange >> 8,   # ex: JMP exchange
        0xC8, HOOK_MAGIC,        # cmd: CMP X,#magic
        0xD0, 0x06,              # BNE original
        0x8F, 0x80, 0xF1,        # MOV $F1,#$80 (IPL ROM on)
        0x5F, IPL_ENTRY & 0xFF, IPL_ENTRY >> 8,
        0x8E,                    # original: POP PSW
        0x5F, ORIGINAL_PATH & 0xFF, ORIGINAL_PATH >> 8,
    ])


DISPATCHER_LEN = len(dispatcher(0))


def _echo_range(dsp: bytes | None) -> tuple[int, int]:
    """RAM range the DSP writes its echo buffer to (empty when unknown)."""
    if dsp is None:
        return 0, 0
    start = dsp[0x6D] << 8
    return start, start + max(dsp[0x7D] * 2048, 4)


def _zero_runs(ram: bytes | bytearray, dsp: bytes | None) -> list[tuple[int, int]]:
    """(start, length) of each zero run of at least MIN_RUN bytes outside the echo buffer."""
    echo_lo, echo_hi = _echo_range(dsp)
    runs: list[tuple[int, int]] = []
    start = None
    for i in range(WINDOW_LO, WINDOW_END + 1):
        zero = i < WINDOW_END and ram[i] == 0 and not echo_lo <= i < echo_hi
        if zero and start is None:
            start = i
        elif not zero and start is not None:
            if i - start >= MIN_RUN:
                runs.append((start, i - start))
            start = None
    return runs


def install_driver_hook(ram: bytearray, dsp: bytes | None = None) -> int:
    """Patch the poll site and put the hook code in a long zero run of ``ram``.

    ``dsp`` (the 128 DSP registers) keeps the code out of the echo buffer.
    Returns HOOK_FULL (song switching and DSP exchange) or HOOK_NONE; ``ram``
    is only modified when the hook is installed.
    """
    poll = HOOK_POLL_ADDR
    if bytes(ram[poll:poll + len(HOOK_SIG)]) != HOOK_SIG:
        return HOOK_NONE
    runs = _zero_runs(ram, dsp)
    if not runs:
        return HOOK_NONE
    start, length = max(runs, key=lambda r: r[1])
    code_len = len(EXCHANGE) + DISPATCHER_LEN
    base = start + (length - code_len) // 2     # the middle of the run, away from live edges
    exchange = base
    entry = base + len(EXCHANGE)
    ram[exchange:exchange + len(EXCHANGE)] = EXCHANGE
    code = dispatcher(exchange)
    ram[entry:entry + len(code)] = code
    ram[poll:poll + 3] = bytes([0x5F, entry & 0xFF, entry >> 8])
    return HOOK_FULL
