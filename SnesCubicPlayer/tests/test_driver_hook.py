import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import build_rom as br  # noqa: E402


def driver_ram(window_free: bool = True) -> bytearray:
    ram = bytearray(0x10000)
    ram[br.HOOK_POLL_ADDR:br.HOOK_POLL_ADDR + 5] = br.HOOK_SIG
    if not window_free:
        ram[0x0180] = 0x01
    return ram


class DriverHook(unittest.TestCase):
    def test_trampoline_is_18_bytes_and_ends_with_jmp_ffc0(self):
        self.assertEqual(len(br.HOOK_TRAMPOLINE), 18)
        self.assertEqual(br.HOOK_TRAMPOLINE[-3:], bytes([0x5F, 0xC0, 0xFF]))

    def test_installs_jmp_and_trampoline_in_first_free_window(self):
        ram = driver_ram()
        self.assertTrue(br.install_driver_hook(ram))
        self.assertEqual(ram[0x0B96:0x0B99], bytes([0x5F, 0x80, 0x01]))
        self.assertEqual(ram[0x0180:0x0192], br.HOOK_TRAMPOLINE)

    def test_skips_window_that_is_not_free(self):
        ram = driver_ram(window_free=False)
        self.assertTrue(br.install_driver_hook(ram))
        self.assertEqual(ram[0x0B96:0x0B99], bytes([0x5F, 0x81, 0x01]))
        self.assertEqual(ram[0x0181:0x0193], br.HOOK_TRAMPOLINE)

    def test_rejects_driver_without_signature(self):
        ram = bytearray(0x10000)
        before = bytes(ram)
        self.assertFalse(br.install_driver_hook(ram))
        self.assertEqual(bytes(ram), before)

    def test_rejects_driver_without_free_window(self):
        ram = driver_ram()
        for a in range(br.HOOK_WINDOW_LO, br.HOOK_WINDOW_END):
            ram[a] = 0x55
        self.assertFalse(br.install_driver_hook(ram))
        self.assertEqual(ram[0x0B96:0x0B99], bytes(br.HOOK_SIG[:3]))

    def test_window_stays_below_stack_zone(self):
        ram = driver_ram()
        br.install_driver_hook(ram)
        window = ram[0x0B97] | (ram[0x0B98] << 8)
        self.assertEqual(window, 0x0180)
        self.assertLessEqual(window + len(br.HOOK_TRAMPOLINE), br.HOOK_WINDOW_END)


if __name__ == "__main__":
    unittest.main()
