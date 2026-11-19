"""Revision-locked native controls; family recognition alone never enables commands.

FF6 protocol reference (CheckInterrupts, Interrupt_81, Interrupt_ff):
https://github.com/everything8215/ff6/blob/813013276c952fdd27edcf7b8b86f17291542cbf/src/spc/spc_main.asm
"""

from __future__ import annotations

import hashlib
from dataclasses import dataclass

NONE = 0
FF6 = 1
KART = 2
FOX = 3
FF4_SERVICE = 4  # Record capability marker; reset/telemetry use the service, gain is fixed.
FF4_GAIN = 5     # Opt-in snapshot-gated service; signed MVOL/EVOL gain commands.
FF6_CODE_START = 0x0200
FF6_CODE_END = 0x19B7
FF6_CODE_SHA256 = "f3f122801400b1ff9c5c7e8a0fc4e2848ff21a154b8eebe933cb636640611d4d"


@dataclass(frozen=True)
class Adapter:
    identifier: int
    revision: str
    volume: int


def identify(ram: bytes, *, experimental: bool = False) -> Adapter | None:
    """Match the complete validated code/table image, not a game tag or short signature."""
    if len(ram) != 0x10000:
        raise ValueError("native adapter identification requires 65536 RAM bytes")
    digest = hashlib.sha256(ram[FF6_CODE_START:FF6_CODE_END]).hexdigest()
    if digest == FF6_CODE_SHA256:
        return Adapter(FF6, "akao-ff6-0200-19b6", ram[0xA6])
    if experimental:
        import spc_services
        profile = spc_services.identify(ram)
        if profile:
            identifier = {"super-mario-kart-timer0": KART,
                          "star-fox-timer0": FOX}.get(profile.name)
            if identifier:
                return Adapter(identifier, profile.name, 0)
    return None


def reset(emu, adapter: Adapter, frames: int = 120) -> int:
    """Return frames to IPL handshake or raise; no private-hook commands are sent."""
    if adapter.identifier != FF6:
        raise ValueError(f"unsupported native adapter {adapter.identifier}")
    emu.write_port(1, 0xF0)
    emu.write_port(0, 0xFF)
    for frame in range(1, frames + 1):
        emu.frame()
        if emu.read_port(0) == 0xAA and emu.read_port(1) == 0xBB:
            return frame
    raise TimeoutError("FF6 native reset did not reach the IPL handshake")


def set_volume(emu, adapter: Adapter, level: int) -> None:
    """Set native music volume, 0..16, relative to the snapshot's initial value.

    This sets the driver's music-volume envelope; it is not an independent gain
    stage and subsequent sequence fades may change it. Echo decays naturally.
    """
    if adapter.identifier != FF6:
        raise ValueError(f"unsupported native adapter {adapter.identifier}")
    if not 0 <= level <= 16:
        raise ValueError("volume level must be in 0..16")
    emu.write_port(1, 0)
    emu.write_port(2, adapter.volume * level // 16)
    emu.write_port(0, 0x81)


def set_pause(emu, adapter: Adapter, paused: bool) -> int:
    """Native F5 preserves sequence position, not hidden DSP sample/envelope state."""
    if adapter.identifier != FF6:
        raise ValueError(f"unsupported native adapter {adapter.identifier}")
    spent = 0
    emu.write_port(0, 0)
    try:
        while emu.read_port(0) == 0xF5 and spent < 16384:
            emu.frame(32)
            spent += 32
        if emu.read_port(0) == 0xF5:
            raise TimeoutError("FF6 pause did not release its previous acknowledgement")
        emu.write_port(1, int(paused))
        emu.write_port(0, 0xF5)
        while spent < 16384:
            emu.frame(32)
            spent += 32
            if emu.read_port(0) == 0xF5:
                return spent
        raise TimeoutError("FF6 pause was not acknowledged within 16384 clocks")
    finally:
        emu.write_port(0, 0)
