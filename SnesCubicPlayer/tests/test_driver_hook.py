import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import spc_hook as hook  # noqa: E402

N, V, P, H, I, Z, C = 0x80, 0x40, 0x20, 0x08, 0x04, 0x02, 0x01


class Spc:
    """The few SPC700 instructions the hook uses, with the ports and the DSP."""

    def __init__(self, ram: bytearray):
        self.ram = ram
        self.a = self.x = self.y = 0
        self.psw = 0
        self.sp = 0xEF
        self.pc = 0
        self.ports_in = [0, 0, 0, 0]
        self.ports_out = [0, 0, 0, 0]
        self.dsp = bytearray(128)
        self.dsp_addr = 0
        self.f1 = None

    def read(self, addr: int) -> int:
        if addr == 0xF2:
            return self.dsp_addr
        if addr == 0xF3:
            return self.dsp[self.dsp_addr & 0x7F]
        if 0xF4 <= addr <= 0xF7:
            return self.ports_in[addr - 0xF4]
        return self.ram[addr]

    def write(self, addr: int, value: int) -> None:
        if addr == 0xF1:
            self.f1 = value
        elif addr == 0xF2:
            self.dsp_addr = value
        elif addr == 0xF3:
            if self.dsp_addr < 0x80:
                self.dsp[self.dsp_addr] = value
        elif 0xF4 <= addr <= 0xF7:
            self.ports_out[addr - 0xF4] = value
        else:
            self.ram[addr] = value

    def nz(self, value: int) -> int:
        self.psw = (self.psw & ~(N | Z)) | (N if value & 0x80 else 0) | (Z if value == 0 else 0)
        return value

    def push(self, value: int) -> None:
        self.ram[0x100 + self.sp] = value & 0xFF
        self.sp -= 1

    def pop(self) -> int:
        self.sp += 1
        return self.ram[0x100 + self.sp]

    def fetch(self) -> int:
        value = self.ram[self.pc]
        self.pc += 1
        return value

    def branch(self, taken: bool) -> None:
        rel = self.fetch()
        if taken:
            self.pc += rel - 256 if rel > 127 else rel

    def call(self, address: int, stop: set[int]) -> int:
        """Run from address as a subroutine; returns the address it ended at."""
        self.push(0xBE)
        self.push(0xEF)                          # return address $BEEF
        self.pc = address
        for _ in range(200):
            if self.pc in stop or self.pc == 0xBEEF:
                return self.pc
            op = self.fetch()
            if op == 0xF8:
                self.x = self.nz(self.read(self.fetch()))
            elif op == 0xE4:
                self.a = self.nz(self.read(self.fetch()))
            elif op == 0xC4:
                self.write(self.fetch(), self.a)
            elif op == 0xD8:
                self.write(self.fetch(), self.x)
            elif op == 0x8F:
                value = self.fetch()
                self.write(self.fetch(), value)
            elif op == 0x08:
                self.a = self.nz(self.a | self.fetch())
            elif op == 0xC8:
                value = self.fetch()
                self.psw = (self.psw & ~C) | (C if self.x >= value else 0)
                self.nz((self.x - value) & 0xFF)
            elif op == 0xF0:
                self.branch(bool(self.psw & Z))
            elif op == 0xD0:
                self.branch(not self.psw & Z)
            elif op == 0xB0:
                self.branch(bool(self.psw & C))
            elif op == 0x0D:
                self.push(self.psw)
            elif op == 0x8E:
                self.psw = self.pop()
            elif op == 0x2D:
                self.push(self.a)
            elif op == 0xAE:
                self.a = self.pop()
            elif op == 0x5F:
                self.pc = self.fetch() | self.fetch() << 8
            elif op == 0x6F:
                low = self.pop()
                self.pc = low | self.pop() << 8
            else:
                raise AssertionError(f"opcode {op:02X} at {self.pc - 1:04X}")
        raise AssertionError("hook did not finish")


def installed() -> tuple[bytearray, int, int]:
    """RAM with a driver and the hook; returns it with the entry and exchange addresses."""
    ram = bytearray(b"\xAA" * 0x10000)
    ram[hook.HOOK_POLL_ADDR:hook.HOOK_POLL_ADDR + 5] = hook.HOOK_SIG
    ram[0x4000:0x4000 + 120] = bytes(120)
    assert hook.install_driver_hook(ram) == hook.HOOK_FULL
    entry = ram[hook.HOOK_POLL_ADDR + 1] | ram[hook.HOOK_POLL_ADDR + 2] << 8
    return ram, entry, ram.find(hook.EXCHANGE)


class HookCode(unittest.TestCase):
    def run_hook(self, **ports):
        ram, entry, _ = installed()
        spc = Spc(ram)
        spc.a, spc.y, spc.psw, spc.dsp_addr = 0x5A, 0x33, C | P | H | N, 0x2C
        sp = spc.sp
        for index, value in ports.items():
            spc.ports_in[int(index[1])] = value
        return spc, sp, spc.call(entry, {hook.IPL_ENTRY, hook.ORIGINAL_PATH})

    def test_idle_poll_changes_nothing_but_x(self):
        spc, sp, end = self.run_hook()
        self.assertEqual(end, 0xBEEF)
        self.assertEqual((spc.a, spc.y, spc.dsp_addr), (0x5A, 0x33, 0x2C))
        self.assertEqual(spc.psw & ~(N | Z), (C | P | H | N) & ~(N | Z))
        self.assertEqual(spc.sp, sp)

    def test_stale_port_3_below_c0_is_ignored(self):
        spc, _, end = self.run_hook(p3=0x06)
        self.assertEqual(end, 0xBEEF)
        self.assertEqual(spc.ports_out, [0, 0, 0, 0])

    def test_exchange_reads_two_registers_and_restores_everything(self):
        ram, entry, _ = installed()
        spc = Spc(ram)
        spc.a, spc.y, spc.psw, spc.dsp_addr = 0x5A, 0x33, C | V | H, 0x2C
        spc.dsp[0x58], spc.dsp[0x1C] = 0x41, 0x7E
        spc.ports_in = [0, 0xD8, 0x9C, 0xC5]         # ENVX of voice 5, MVOLR
        sp = spc.sp
        end = spc.call(entry, set())
        self.assertEqual(end, 0xBEEF)
        self.assertEqual(spc.ports_out[1:], [0x41, 0x7E, 0xC5])
        self.assertEqual((spc.a, spc.y, spc.dsp_addr), (0x5A, 0x33, 0x2C))
        self.assertEqual(spc.psw & (C | V | H), C | V | H)
        self.assertEqual(spc.sp, sp)

    def test_exchange_writes_when_the_first_register_has_no_bit_7(self):
        ram, entry, _ = installed()
        spc = Spc(ram)
        spc.ports_in = [0, 0x0C, 0x50, 0xE0]         # MVOLL = $50
        spc.call(entry, set())
        self.assertEqual(spc.dsp[0x0C], 0x50)
        self.assertEqual(spc.ports_out[3], 0xE0)

    def test_second_register_is_never_written(self):
        ram, entry, _ = installed()
        spc = Spc(ram)
        spc.dsp[0x7C] = 0x11
        spc.ports_in = [0, 0x0C, 0x7C, 0xC1]         # a write followed by a dummy read
        spc.call(entry, set())
        self.assertEqual(spc.dsp[0x7C], 0x11)

    def test_a5_reenters_the_ipl(self):
        spc, _, end = self.run_hook(p0=hook.HOOK_MAGIC)
        self.assertEqual(end, hook.IPL_ENTRY)
        self.assertEqual(spc.f1, 0x80)

    def test_other_port_0_commands_go_to_the_driver(self):
        spc, sp, end = self.run_hook(p0=0x03)
        self.assertEqual(end, hook.ORIGINAL_PATH)
        self.assertEqual(spc.x, 0x03)                 # the driver's debounce compares X
        self.assertEqual(spc.psw & (C | P | H), C | P | H)
        self.assertEqual(spc.sp, sp - 2)

    def test_exchange_leaves_port_0_alone(self):
        spc, _, _ = self.run_hook(p1=0x88, p2=0x98, p3=0xC2)
        self.assertEqual(spc.ports_out[0], 0)


class HookPlacement(unittest.TestCase):
    def driver(self) -> bytearray:
        ram = bytearray(b"\x55" * 0x10000)
        ram[hook.HOOK_POLL_ADDR:hook.HOOK_POLL_ADDR + 5] = hook.HOOK_SIG
        return ram

    def test_patches_the_poll_site_with_a_jump_to_the_entry(self):
        ram, entry, exchange = installed()
        self.assertEqual(ram[0x0B96], 0x5F)
        self.assertEqual(ram[entry:entry + hook.DISPATCHER_LEN], hook.dispatcher(exchange))
        self.assertEqual(entry, exchange + len(hook.EXCHANGE))

    def test_code_sits_in_the_middle_of_the_longest_run(self):
        ram = self.driver()
        ram[0x4000:0x4000 + 100] = bytes(100)
        ram[0x5000:0x5000 + 200] = bytes(200)
        self.assertEqual(hook.install_driver_hook(ram), hook.HOOK_FULL)
        start = ram.find(hook.EXCHANGE)
        code_len = len(hook.EXCHANGE) + hook.DISPATCHER_LEN
        self.assertGreaterEqual(start, 0x5000)
        self.assertLessEqual(start + code_len, 0x5000 + 200)
        self.assertGreater(start, 0x5000)

    def test_short_gaps_are_not_used(self):
        ram = self.driver()
        ram[0x0100:0x0100 + 60] = bytes(60)
        ram[0x4000:0x4000 + hook.MIN_RUN - 1] = bytes(hook.MIN_RUN - 1)
        before = bytes(ram)
        self.assertEqual(hook.install_driver_hook(ram), hook.HOOK_NONE)
        self.assertEqual(bytes(ram), before)

    def test_echo_buffer_is_avoided(self):
        ram = self.driver()
        ram[0x4000:0x4000 + 300] = bytes(300)          # inside the echo buffer
        ram[0x8000:0x8000 + 80] = bytes(80)
        dsp = bytearray(128)
        dsp[0x6D], dsp[0x7D] = 0x40, 1                 # ESA $4000, EDL 1: 2 KB
        self.assertEqual(hook.install_driver_hook(ram, bytes(dsp)), hook.HOOK_FULL)
        self.assertGreaterEqual(ram.find(hook.EXCHANGE), 0x8000)

    def test_driver_without_the_poll_signature_is_left_alone(self):
        ram = bytearray(0x10000)
        before = bytes(ram)
        self.assertEqual(hook.install_driver_hook(ram), hook.HOOK_NONE)
        self.assertEqual(bytes(ram), before)


if __name__ == "__main__":
    unittest.main()
