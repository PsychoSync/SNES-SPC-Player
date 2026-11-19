"""Conservative, read-only SNES driver identification, not a control adapter.

Altered Python adaptation of scanner signatures and classification data from
VGMTrans, pinned at UPSTREAM_COMMIT. Original work: The VGMTrans Team.
See docs/spc-families.md for sources, scope and the retained zlib notice.

Copyright (c) 2002-2025 The VGMTrans Team

This software is provided 'as-is', without any express or implied
warranty. In no event will the authors be held liable for any damages
arising from the use of this software.

Permission is granted to anyone to use this software for any purpose,
including commercial applications, and to alter it and redistribute it
freely, subject to the following restrictions:

    1. The origin of this software must not be misrepresented; you must not
    claim that you wrote the original software. If you use this software
    in a product, an acknowledgment in the product documentation would be
    appreciated but is not required.

    2. Altered source versions must be plainly marked as such, and must not be
    misrepresented as being the original software.

    3. This notice may not be removed or altered from any source
    distribution.
"""

from __future__ import annotations

from dataclasses import dataclass
import re

UPSTREAM_COMMIT = "00aa7fff8c0307a4d6d3f5611b25e6d6656091e4"
UPSTREAM_BASE = f"https://github.com/vgmtrans/vgmtrans/blob/{UPSTREAM_COMMIT}"


@dataclass(frozen=True)
class Family:
    family: str
    revisions: tuple[str, ...]
    decodes: tuple[str, ...]
    detector_scope: str = "catalogue only"

    @property
    def sources(self) -> tuple[str, ...]:
        stem = f"{UPSTREAM_BASE}/src/main/formats/{self.family}/{self.family}"
        return (stem + "Scanner.cpp", stem + "Format.h")


_SEQ = ("sequence events",)
_BANK = ("sequence events", "instrument parameters", "BRR sample banks")

# Revision labels mirror upstream enums/profiles, not marketing titles or ROM regions.
CATALOGUE = (
    Family("AkaoSnes", ("V1/FF4", "V2/RS1", "V3/FF5", "V3/SD2", "V3/FFMQ",
                       "V4/RS2", "V4/LAL", "V4/FF6", "V4/FM", "V4/CT",
                       "V4/RS3", "V4/GH", "V4/BSGAME"), _BANK,
           "V1/V3/V4 signatures; exact upstream FF4, SD2, FF6 and CT format variants"),
    Family("AsciiShuichiSnes", ("unversioned",), _BANK),
    Family("CapcomSnes", ("V1_BGM_IN_LIST", "V2_BGM_USUALLY_AT_FIXED_LOCATION",
                         "V3_BGM_FIXED_LOCATION"), _BANK),
    Family("ChunSnes", ("SUMMER_V2", "WINTER_V1", "WINTER_V2", "WINTER_V3"), _BANK),
    Family("CompileSnes", ("ALESTE", "JAKICRUSH", "SUPERPUYO", "STANDARD"), _BANK),
    Family("FalcomSnes", ("YS5",), _BANK),
    Family("GraphResSnes", ("STANDARD",), _BANK),
    Family("HeartBeatSnes", ("STANDARD",), _BANK),
    Family("HudsonSnes", ("V0", "V1", "V2"), _BANK),
    Family("ItikitiSnes", ("unversioned",), _BANK),
    Family("KonamiSnes", ("V1", "V2", "V3", "V4", "V5", "V6"), _BANK),
    Family("MoriSnes", ("STANDARD",), _BANK),
    Family("NamcoSnes", ("STANDARD",), _BANK),
    Family("NeverlandSnes", ("SFC", "S2C"), _SEQ),
    Family("NinSnes", ("Earlier", "Standard", "Rd1", "Rd2", "Hal", "Konami",
                      "Lemmings", "IntelliFe3", "IntelliTa", "IntelliFe4", "Human",
                      "Tose", "QuintetActR", "QuintetActR2", "QuintetIog",
                      "QuintetTs", "FalcomYs4"), _BANK,
           "standard-compatible signatures only; no exact derived profile"),
    Family("PandoraBoxSnes", ("V1", "V2"), _BANK),
    Family("PrismSnes", ("CGV", "DO", "DO2"), _BANK),
    Family("RareSnes", ("DKC", "KI", "DKC2", "WNRN"), _BANK,
           "DKC and DKC2-style loaders/dispatch; upstream command-slot split"),
    Family("SoftCreatSnes", ("V1", "V2", "V3", "V4", "V5"), _SEQ),
    Family("SuzukiSnes", ("SD3", "BL", "SMR"), _BANK),
)


@dataclass(frozen=True)
class Evidence:
    signature: str
    offset: int
    detail: str
    source: str


@dataclass(frozen=True)
class Detection:
    family: str = "unknown"
    revision: str | None = None
    evidence: tuple[Evidence, ...] = ()
    reason: str = ""
    control_capability: str = "unverified"


@dataclass(frozen=True)
class _Pattern:
    name: str
    tokens: str
    family: str
    source_file: str = "Scanner.cpp"

    def offsets(self, ram: bytes) -> list[int]:
        pattern = b"".join(b"." if t == "??" else re.escape(bytes.fromhex(t))
                           for t in self.tokens.split())
        # Overlapping occurrences count too; never silently select the first hit.
        return [m.start() for m in re.finditer(b"(?=" + pattern + b")", ram, re.DOTALL)]

    def evidence(self, offset: int, detail: str = "") -> Evidence:
        path = f"src/main/formats/{self.family}/{self.family}{self.source_file}"
        return Evidence(self.name, offset, detail, f"{UPSTREAM_BASE}/{path}")


_PATTERNS = (
    _Pattern("ptnReadNoteLengthV1", "CD 0F 8D 00 9E F8 ?? F6 ?? ??", "AkaoSnes"),
    _Pattern("ptnReadNoteLengthV2", "8D 00 CD 0F 9E F8 ?? F6 ?? ??", "AkaoSnes"),
    _Pattern("ptnReadNoteLengthV4", "CD 0E 9E F8 ?? F6 ?? ??", "AkaoSnes"),
    _Pattern("ptnVCmdExecFF4", "A8 ?? 1C FD F6 ?? ?? 2D F6 ?? ?? 2D DD 5C FD F6 ?? ?? ?? ??",
             "AkaoSnes"),
    _Pattern("ptnVCmdExecRS3", "A8 ?? C4 ?? 1C FD F6 ?? ?? 2D F6 ?? ?? 2D EB ?? F6 ?? ?? ?? ??",
             "AkaoSnes"),
    _Pattern("ptnReadSeqHeaderV4", "E5 ?? ?? C4 ?? E5 ?? ?? C4 ?? E8 ?? 8D ?? 9A ?? DA ??",
             "AkaoSnes"),
    _Pattern("ptnReadSeqHeaderV1",
             "8D 01 CB ?? CD 00 F5 ?? ?? D4 ?? F5 ?? ?? D4 ?? F0 ?? DB ??", "AkaoSnes"),
    _Pattern("ptnIncSectionPtr", "8D 00 F7 ?? 3A ?? 2D F7 ?? 3A ?? FD AE",
             "NinSnes", "ScannerPatterns.cpp"),
    _Pattern("makeInitSectionPtrPattern", "F5 ?? ?? FD F5 ?? ?? DA ??",
             "NinSnes", "ScannerPatterns.cpp"),
    _Pattern("makeInitSectionPtrYIPattern",
             "1C 5D F5 ?? ?? FD D0 03 C4 ?? 6F F5 ?? ?? DA ??",
             "NinSnes", "ScannerPatterns.cpp"),
    _Pattern("ptnJumpToVcmd", "1C FD F6 ?? ?? 2D F6 ?? ?? 2D DD 5C FD F6 ?? ??",
             "NinSnes", "ScannerPatterns.cpp"),
    _Pattern("ptnBranchForVcmd", "68 ?? 90 05 3F ?? ?? 2F ??",
             "NinSnes", "ScannerPatterns.cpp"),
    _Pattern("ptnSongLoadDKC",
             "E8 01 D4 ?? D5 ?? ?? F6 ?? ?? D4 ?? F6 ?? ?? D4 ??", "RareSnes"),
    _Pattern("ptnSongLoadDKC2", "E8 01 D4 ?? D5 ?? ?? F7 ?? D4 ?? FC F7 ?? D4 ??", "RareSnes"),
    _Pattern("ptnVCmdExecDKC", "8D 00 F7 ?? 68 00 30 06 4D 1C 5D 1F ?? ??", "RareSnes"),
    _Pattern("ptnVCmdExecDKC2", "8D 00 F7 ?? 30 06 4D 1C 5D 1F ?? ??", "RareSnes"),
    _Pattern("ptnReadSRCNTable", "4D F7 ?? 5D F5 ?? ?? CE", "RareSnes"),
    _Pattern("ptnLoadDIR", "8F 5D F2 8F ?? F3", "RareSnes"),
)

_BY_NAME = {p.name: p for p in _PATTERNS}

# Operand counts (D2..FF for V1/V3, C4..FF for V4), not song bytes.
# Source: AkaoSnesScanner.cpp *_VCMD_LEN_TABLE.
_FF4_LENGTHS = bytes.fromhex(
    "03 03 01 02 03 03 03 03 01 01 01 01 "
    "01 01 01 00 00 00 00 00 00 00 00 00 "
    "00 00 00 00 00 00 00 00 03 03 02 03 "
    "00 00 00 00 00 00 00 00 00 00"
)
_SD2_LENGTHS = bytes.fromhex(
    "01 02 01 02 02 03 00 03 00 02 00 01 "
    "00 00 00 00 00 00 01 00 00 01 01 01 "
    "01 01 01 01 01 00 01 00 00 01 02 01 "
    "02 02 01 03 02 02 00 01 00 00"
)
_FF6_LENGTHS = bytes.fromhex(
    "01 02 01 02 02 03 00 03 00 02 00 01 00 00 00 "
    "00 00 00 01 00 00 01 01 01 01 01 01 01 01 00 "
    "01 00 00 00 00 00 01 01 01 00 00 00 00 00 01 "
    "02 01 02 01 03 02 02 02 00 00 00 02 00 00 00"
)
_FM_LENGTHS = bytes.fromhex(
    "01 02 01 02 02 03 00 03 00 02 00 01 00 00 00 "
    "00 00 00 01 00 00 01 01 01 01 01 01 01 01 00 "
    "01 00 00 00 00 00 01 01 01 00 00 00 00 00 01 "
    "02 01 02 01 03 02 02 02 01 03 00 00 01 00 00"
)


def _word(ram: bytes, offset: int) -> int:
    return int.from_bytes(ram[offset:offset + 2], "little")


def _span(address: int, size: int) -> bool:
    return 0x100 <= address and address + size <= 0x10000


def _akao(ram: bytes, hit: dict[str, list[int]]) -> Detection | None:
    note_names = ("ptnReadNoteLengthV1", "ptnReadNoteLengthV2", "ptnReadNoteLengthV4")
    header_names = ("ptnReadSeqHeaderV1", "ptnReadSeqHeaderV4")
    notes = [(n, a) for n in note_names for a in hit[n]]
    headers = [(n, a) for n in header_names for a in hit[n]]
    dispatch = hit["ptnVCmdExecFF4"] + hit["ptnVCmdExecRS3"]
    if len(notes) != 1 or len(headers) != 1 or len(dispatch) != 1:
        return None
    (note_name, note), (header_name, header) = notes[0], headers[0]
    use_rs3 = bool(hit["ptnVCmdExecRS3"])
    name = "ptnVCmdExecRS3" if use_rs3 else "ptnVCmdExecFF4"
    cmd = dispatch[0]
    first = ram[cmd + 1]
    major = {
        ("ptnReadNoteLengthV1", "ptnReadSeqHeaderV1", 0xD2): "AKAOSNES_V1",
        ("ptnReadNoteLengthV2", "ptnReadSeqHeaderV4", 0xD2): "AKAOSNES_V3",
        ("ptnReadNoteLengthV4", "ptnReadSeqHeaderV4", 0xC4): "AKAOSNES_V4",
    }.get((note_name, header_name, first))
    if major is None:
        return None
    high, low, lengths = ((7, 11, 17) if use_rs3 else (5, 9, 16))
    table, length_table = _word(ram, cmd + low), _word(ram, cmd + lengths)
    header_low, header_high = (7, 12) if major == "AKAOSNES_V1" else (1, 6)
    seq_header = _word(ram, header + header_low)
    note_table = _word(ram, note + (6 if major == "AKAOSNES_V4" else 8))
    commands = 0x100 - first
    if (_word(ram, cmd + high) != table + 1
            or _word(ram, header + header_high) != seq_header + 1
            or not all((_span(table, commands * 2), _span(length_table, commands),
                        _span(seq_header, 16 if major == "AKAOSNES_V1" else 36),
                        _span(note_table, 14 if major == "AKAOSNES_V4" else 15)))):
        return None
    names = (note_name, header_name)
    evidence = [_BY_NAME[n].evidence(hit[n][0]) for n in (*names, name)]
    evidence.append(_BY_NAME[name].evidence(
        cmd, f"first command ${first:02X}; dispatch=${table:04X}; lengths=${length_table:04X}; "
             f"sequence header=${seq_header:04X}"))
    counts = ram[length_table:length_table + commands]
    revision = major
    early = {
        "AKAOSNES_V1": (_FF4_LENGTHS, "AKAOSNES_V1_FF4", "FF4_VCMD_LEN_TABLE"),
        "AKAOSNES_V3": (_SD2_LENGTHS, "AKAOSNES_V3_SD2", "SD2_VCMD_LEN_TABLE"),
    }.get(major)
    if early is not None and counts == early[0]:
        revision = early[1]
        evidence.append(Evidence(early[2], length_table, f"all {commands} bytes",
                                 _BY_NAME[name].evidence(cmd).source))
    elif major == "AKAOSNES_V4" and counts == _FF6_LENGTHS:
        revision = "AKAOSNES_V4_FF6"
        evidence.append(Evidence("FF6_VCMD_LEN_TABLE", length_table, "all 60 bytes",
                                 _BY_NAME[name].evidence(cmd).source))
    elif major == "AKAOSNES_V4" and counts == _FM_LENGTHS:
        f9 = _word(ram, table + 53 * 2)
        if _span(f9, 5) and ram[f9:f9 + 3] == b"\x28\x0f\xc4" and ram[f9 + 4] == 0x6F:
            revision = "AKAOSNES_V4_CT"
            evidence.append(Evidence("FM_VCMD_LEN_TABLE", length_table, "all 60 bytes",
                                     _BY_NAME[name].evidence(cmd).source))
            evidence.append(Evidence("ptnVCmdF9CT", f9, "entry 53: 28 0F C4 ?? 6F",
                                     _BY_NAME[name].evidence(cmd).source))
        # A nonmatching/missing F9 handler is not positive proof of Front Mission.
    return Detection("AkaoSnes", revision, tuple(evidence))


def _nintendo(ram: bytes, hit: dict[str, list[int]]) -> Detection | None:
    names = ("ptnIncSectionPtr", "ptnJumpToVcmd", "ptnBranchForVcmd")
    if any(len(hit[n]) != 1 for n in names):
        return None
    inc, jump, branch = (hit[n][0] for n in names)
    dp = ram[inc + 3]
    if dp == 0xFF or any(ram[inc + i] != dp for i in (5, 8, 10)):
        return None
    init_names = ("makeInitSectionPtrPattern", "makeInitSectionPtrYIPattern")
    inits = [(n, a) for n in init_names for a in hit[n]
             if ram[a + (8 if n == init_names[0] else 15)] == dp]
    if len(inits) != 1:
        return None
    name, init = inits[0]
    low, high = (5, 1) if name == init_names[0] else (12, 3)
    song_table = _word(ram, init + low)
    if _word(ram, init + high) != song_table + 1:
        return None
    first = ram[branch + 1]
    table = _word(ram, jump + 7) + ((first * 2) & 0xFF)
    lengths = _word(ram, jump + 14) + (first & 0x7F)
    if (first != 0xE0 or _word(ram, branch + 5) != jump
            or _word(ram, jump + 3) != _word(ram, jump + 7) + 1
            or not all((_span(song_table, 2), _span(table, 64), _span(lengths, 32)))):
        return None
    evidence = tuple(_BY_NAME[n].evidence(hit[n][0]) for n in names)
    evidence += (_BY_NAME[name].evidence(init, f"shared section pointer=${dp:02X}; "
                                             f"song list=${song_table:04X}"),)
    return Detection("NinSnes", "standard-compatible", evidence,
                     "Derived N-SPC profile is deliberately unclassified.")


def _rare(ram: bytes, hit: dict[str, list[int]]) -> Detection | None:
    loaders = hit["ptnSongLoadDKC"] + hit["ptnSongLoadDKC2"]
    dispatch = hit["ptnVCmdExecDKC"] + hit["ptnVCmdExecDKC2"]
    if (len(loaders) != 1 or len(dispatch) != 1
            or len(hit["ptnReadSRCNTable"]) != 1 or len(hit["ptnLoadDIR"]) != 1):
        return None
    dkc2 = bool(hit["ptnVCmdExecDKC2"])
    load_name = "ptnSongLoadDKC2" if dkc2 else "ptnSongLoadDKC"
    cmd_name = "ptnVCmdExecDKC2" if dkc2 else "ptnVCmdExecDKC"
    if len(hit[load_name]) != 1:
        return None
    loader, cmd = hit[load_name][0], hit[cmd_name][0]
    table = _word(ram, cmd + (10 if dkc2 else 12))
    srcn = _word(ram, hit["ptnReadSRCNTable"][0] + 5)
    if not _span(table, 0x24) or not _span(srcn, 256):
        return None
    if dkc2:
        dp = ram[loader + 8]
        if dp == 0xFF or ram[loader + 13] != dp:
            return None
        header = _word(ram, dp)
        revision = ("RARESNES_KI" if _word(ram, table + 0x0C * 2) == 0 else
                    "RARESNES_DKC2" if _word(ram, table + 0x11 * 2) == 0 else
                    "RARESNES_WNRN")
    else:
        header = _word(ram, loader + 8)
        if _word(ram, loader + 13) != header + 1:
            return None
        revision = "RARESNES_DKC"
    if not _span(header, 16):
        return None
    names = (load_name, cmd_name, "ptnReadSRCNTable", "ptnLoadDIR")
    evidence = tuple(_BY_NAME[n].evidence(hit[n][0]) for n in names)
    evidence += (_BY_NAME[cmd_name].evidence(cmd, f"dispatch=${table:04X}; "
                                                f"sequence header=${header:04X}; SRCN=${srcn:04X}"),)
    return Detection("RareSnes", revision, evidence)


def detect(ram: bytes) -> Detection:
    """Identify a bounded set of driver formats in exactly 64 KiB of SPC ARAM.

    Pass SPC file bytes [0x100:0x10100], not its header or DSP state. No titles,
    file names, mutable global state, execution, RAM writes or control claims.
    Unknown includes unsupported, truncated, contradictory and ambiguous input.
    """
    if len(ram) != 0x10000:
        return Detection(reason="Expected exactly 65536 ARAM bytes (not an SPC file).")
    hit = {p.name: p.offsets(ram) for p in _PATTERNS}
    candidates = [result for detector in (_akao, _nintendo, _rare)
                  if (result := detector(ram, hit)) is not None]
    if len(candidates) == 1:
        return candidates[0]
    evidence = tuple(e for result in candidates for e in result.evidence)
    return Detection(evidence=evidence, reason=(
        "Ambiguous: multiple supported families match." if candidates else
        "No unique, structurally consistent supported signature combination."))
