"""A deliberately small, validating SPC700 assembler for the replay player."""

from __future__ import annotations

import re

OPCODES = {
    ("mov", "a,#i"): 0xE8, ("mov", "a,d"): 0xE4, ("mov", "a,!a"): 0xE5,
    ("mov", "d,a"): 0xC4, ("mov", "!a,a"): 0xC5, ("mov", "a,[d]+y"): 0xF7,
    ("mov", "[d]+y,a"): 0xD7, ("mov", "y,#i"): 0x8D, ("mov", "x,#i"): 0xCD,
    ("mov", "d,#i"): 0x8F, ("mov", "a,x"): 0x7D, ("mov", "a,y"): 0xDD,
    ("inc", "a"): 0xBC, ("dec", "a"): 0x9C, ("inc", "d"): 0xAB, ("dec", "d"): 0x8B,
    ("inc", "y"): 0xFC, ("dec", "y"): 0xDC, ("inc", "x"): 0x3D, ("dec", "x"): 0x1D,
    ("incw", "d"): 0x3A, ("decw", "d"): 0x1A,
    ("cmp", "a,#i"): 0x68, ("cmp", "a,d"): 0x64, ("cmp", "a,!a"): 0x65,
    ("adc", "a,#i"): 0x88, ("and", "a,#i"): 0x28,
    ("or", "a,#i"): 0x08, ("clrc", ""): 0x60, ("setc", ""): 0x80,
    ("nop", ""): 0x00, ("clrp", ""): 0x20, ("setp", ""): 0x40,
    ("push", "a"): 0x2D, ("pop", "a"): 0xAE,
    ("bne", "r"): 0xD0, ("beq", "r"): 0xF0, ("bcc", "r"): 0x90,
    ("bcs", "r"): 0xB0, ("bmi", "r"): 0x30, ("bpl", "r"): 0x10,
    ("bra", "r"): 0x2F, ("dbnz", "d,r"): 0x6E,
    ("jmp", "!a"): 0x5F, ("call", "!a"): 0x3F, ("ret", ""): 0x6F,
}

_LABEL = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*):\s*$")
_IDENTIFIER = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_BRANCHES = {"bne", "beq", "bcc", "bcs", "bmi", "bpl", "bra"}


def _value(text: str, labels: dict[str, int]) -> int:
    text = text.strip()
    if text.startswith("$"):
        try:
            return int(text[1:], 16)
        except ValueError as exc:
            raise ValueError(f"invalid hexadecimal value: {text}") from exc
    if _IDENTIFIER.fullmatch(text):
        if text not in labels:
            raise ValueError(f"unknown label: {text}")
        return labels[text]
    try:
        return int(text, 0)
    except ValueError as exc:
        raise ValueError(f"invalid operand value: {text}") from exc


def _operand_kind(op: str) -> str:
    op = op.strip().lower()
    if op in ("a", "x", "y"):
        return op
    if op.startswith("#"):
        return "#i"
    if op.startswith("[") and op.endswith("]+y"):
        return "[d]+y"
    if op.startswith("!"):
        return "!a"
    return "d"


def _parse(line: str) -> tuple[str, str, list[str]]:
    parts = line.split(None, 1)
    mnem = parts[0].lower()
    ops = [o.strip() for o in parts[1].split(",")] if len(parts) > 1 else []
    if any(not op for op in ops):
        raise ValueError(f"empty operand in: {line}")
    kinds = [_operand_kind(o) for o in ops]
    if mnem in _BRANCHES:
        pattern = "r"
    elif mnem == "dbnz":
        pattern = "d,r"
    elif mnem in ("jmp", "call"):
        pattern = "!a"
    else:
        pattern = ",".join(kinds)
        if mnem == "mov" and pattern == "d,a":
            pattern = "d,a"
    if (mnem, pattern) not in OPCODES:
        raise ValueError(f"unsupported instruction or operands: {mnem} {','.join(ops)}")
    return mnem, pattern, ops


def _size(mnem: str, pattern: str, ops: list[str], pc: int, labels: dict[str, int]) -> int:
    if pattern in ("", "a", "x", "y", "a,x", "a,y"):
        return 1
    if pattern in ("!a", "a,!a", "!a,a", "d,r"):
        return 3
    if pattern == "d,#i":
        return 3
    if mnem in ("mov", "inc", "dec", "incw", "decw", "cmp") and pattern in ("a,d", "d,a", "d", "a,[d]+y", "[d]+y,a"):
        operand = ops[1] if pattern in ("a,d", "a,[d]+y") else ops[0]
        if pattern in ("a,[d]+y", "[d]+y,a"):
            operand = operand[operand.index("[") + 1:operand.index("]")]
        if pattern == "a,d" and operand.startswith("!"):
            return 3
        if pattern in ("a,d", "d,a", "d"):
            try:
                address = _value(operand.lstrip("!"), labels)
            except ValueError as exc:
                if str(exc).startswith("unknown label:"):
                    return 2
                raise
            if address > 0xFF:
                return 3
        return 2
    return 2


def _byte(value: int, description: str) -> int:
    if not 0 <= value <= 0xFF:
        raise ValueError(f"{description} out of byte range: {value}")
    return value


def _word(value: int, description: str) -> int:
    if not 0 <= value <= 0xFFFF:
        raise ValueError(f"{description} out of address range: {value}")
    return value


def _encode(mnem: str, pattern: str, ops: list[str], pc: int, labels: dict[str, int]) -> bytes:
    opcode = OPCODES[(mnem, pattern)]
    if pattern == "r":
        target = _word(_value(ops[0], labels), "branch target")
        rel = target - (pc + 2)
        if not -128 <= rel <= 127:
            raise ValueError(f"branch to {ops[0]} out of range ({rel})")
        return bytes((opcode, rel & 0xFF))
    if pattern == "d,r":
        dp = _byte(_value(ops[0], labels), "direct-page address")
        target = _word(_value(ops[1], labels), "branch target")
        rel = target - (pc + 3)
        if not -128 <= rel <= 127:
            raise ValueError(f"dbnz to {ops[1]} out of range ({rel})")
        return bytes((opcode, dp, rel & 0xFF))
    if pattern in ("", "a", "x", "y"):
        return bytes((opcode,))
    if pattern in ("a,x", "a,y"):
        return bytes((opcode,))
    if pattern in ("a,#i", "y,#i", "x,#i"):
        return bytes((opcode, _byte(_value(ops[1][1:], labels), "immediate")))
    if pattern == "d,#i":
        dp = _byte(_value(ops[0], labels), "direct-page address")
        imm = _byte(_value(ops[1][1:], labels), "immediate")
        return bytes((opcode, imm, dp))
    if pattern in ("!a", "a,!a", "!a,a"):
        operand = ops[0] if pattern == "!a" else ops[1] if pattern == "a,!a" else ops[0]
        addr = _word(_value(operand.lstrip("!"), labels), "absolute address")
        return bytes((opcode, addr & 0xFF, addr >> 8))
    if mnem == "cmp" and pattern == "a,d":
        operand = ops[1]
        force_absolute = operand.startswith("!")
        addr = _word(_value(operand.lstrip("!"), labels), "memory address")
        if force_absolute or addr > 0xFF:
            return bytes((0x65, addr & 0xFF, addr >> 8))
        return bytes((0x64, addr))
    if pattern in ("a,d", "d,a"):
        operand = ops[1] if pattern == "a,d" else ops[0]
        force_absolute = operand.startswith("!")
        addr = _word(_value(operand.lstrip("!"), labels), "memory address")
        if force_absolute or addr > 0xFF:
            absolute_opcode = 0xE5 if pattern == "a,d" else 0xC5
            return bytes((absolute_opcode, addr & 0xFF, addr >> 8))
        return bytes((opcode, addr))
    if pattern in ("a,[d]+y", "[d]+y,a"):
        op = ops[1] if pattern == "a,[d]+y" else ops[0]
        dp = _byte(_value(op[op.index("[") + 1:op.index("]")], labels), "direct-page address")
        return bytes((opcode, dp))
    if pattern in ("d", "a,d") and mnem in ("inc", "dec", "incw", "decw"):
        return bytes((opcode, _byte(_value(ops[0], labels), "direct-page address")))
    if pattern == "a,#i" and mnem in ("cmp", "adc", "and", "or"):
        return bytes((opcode, _byte(_value(ops[1][1:], labels), "immediate")))
    raise ValueError(f"unsupported instruction: {mnem} {','.join(ops)}")


def assemble(source: str, origin: int, labels: dict[str, int] | None = None) -> tuple[bytes, dict[str, int]]:
    """Assemble supported SPC700 instructions at *origin* with strict range checks."""
    if not 0 <= origin <= 0xFFFF:
        raise ValueError(f"origin out of address range: {origin}")
    declarations: list[tuple[str, object]] = []
    known = dict(labels or {})
    for raw in source.splitlines():
        line = raw.split(";", 1)[0].strip()
        if not line:
            continue
        label = _LABEL.fullmatch(line)
        if label:
            name = label.group(1)
            if name in known or any(kind == "label" and value == name for kind, value in declarations):
                raise ValueError(f"duplicate label: {name}")
            declarations.append(("label", name))
            continue
        declarations.append(("instruction", _parse(line)))

    sizes = [None] * sum(kind == "instruction" for kind, _ in declarations)
    previous_labels = dict(known)
    for _ in range(len(sizes) + 2):
        table = dict(previous_labels)
        items: list[tuple[int, str, str, list[str]]] = []
        next_sizes = []
        pc = origin
        for kind, value in declarations:
            if kind == "label":
                table[value] = pc
                continue
            mnem, pattern, ops = value
            size = _size(mnem, pattern, ops, pc, table)
            items.append((pc, mnem, pattern, ops))
            next_sizes.append(size)
            pc += size
            if pc > 0x10000:
                raise ValueError("assembled code crosses the end of SPC RAM")
        if next_sizes == sizes and table == previous_labels:
            break
        sizes = next_sizes
        previous_labels = table
    else:
        raise ValueError("instruction sizes did not converge")
    output = bytearray()
    for addr, mnem, pattern, ops in items:
        encoded = _encode(mnem, pattern, ops, addr, table)
        expected = _size(mnem, pattern, ops, addr, table)
        if len(encoded) != expected:
            raise ValueError(f"size mismatch for {mnem} {ops}: {len(encoded)} != {expected}")
        output.extend(encoded)
    return bytes(output), table
