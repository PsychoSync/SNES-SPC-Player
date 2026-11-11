import CryptoKit
import Foundation

/// Builds a read-only technical report for one `.spc` file.
///
/// Every value comes from the file header, the DSP registers, or RAM. Voice
/// and sample verdicts come from `SampleDirectory.analyze`, so the report
/// agrees with what the compiler does. Each problem is also listed as a
/// `WARN` or `FAIL` compliance check. The inspector never changes the file.
public enum SPCInspector {
    /// Returns the report as log lines. Throws the same errors as
    /// `SPCSnapshot.parse` when the file is not a usable `.spc` image.
    public static func report(fileName: String, data: Data) throws -> [String] {
        let snapshot = try SPCSnapshot.parse(data)
        var inspection = Inspection(
            fileName: fileName,
            image: data,
            snapshot: snapshot,
            analysis: SampleDirectory.analyze(snapshot)
        )
        return inspection.render()
    }
}

private enum Level: String {
    case pass = "PASS"
    case info = "INFO"
    case warn = "WARN"
    case fail = "FAIL"
}

private struct Check {
    let level: Level
    let message: String
}

private struct Inspection {
    let fileName: String
    let image: Data
    let snapshot: SPCSnapshot
    let analysis: SongAnalysis
    var body: [String] = []
    var checks: [Check] = []

    // MARK: - Byte access

    private func imageByte(_ i: Int) -> Int { Int(image[image.startIndex + i]) }
    private func ramByte(_ i: Int) -> Int { Int(snapshot.ram[snapshot.ram.startIndex + i]) }
    private func ramWord(_ i: Int) -> Int { ramByte(i) | (ramByte(i + 1) << 8) }
    private func dspByte(_ i: Int) -> Int { Int(snapshot.dsp[snapshot.dsp.startIndex + i]) }
    private var dirPage: Int { dspByte(SampleDirectory.dirRegister) }
    private var dirBase: Int { dirPage * 256 }
    private var echoStart: Int { dspByte(0x6D) * 256 }
    private var echoLength: Int {
        let edl = dspByte(0x7D) & 0x0F
        return edl == 0 ? 4 : edl * 2048
    }

    // MARK: - Formatting

    private func hex8(_ v: Int) -> String { String(format: "%02X", UInt32(v & 0xFF)) }
    private func hex16(_ v: Int) -> String { String(format: "%04X", UInt32(v & 0xFFFF)) }
    private func fixed(_ v: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", v) }
    private func kb(_ bytes: Int) -> String { fixed(Double(bytes) / 1024, 2) }
    private func yesNo(_ flag: Bool) -> String { flag ? "yes" : "no" }

    private func signed(_ v: Int) -> String {
        let s = Int(Int8(truncatingIfNeeded: v))
        return s >= 0 ? "+\(s)" : "\(s)"
    }

    private func voiceList(_ mask: Int) -> String {
        let voices = (0..<8).filter { mask & (1 << $0) != 0 }
        return voices.isEmpty ? "none" : voices.map { String($0) }.joined(separator: ",")
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads a fixed-width ID666 text field. Stops at the first NUL and
    /// replaces non-printable bytes with dots.
    private func text(_ offset: Int, _ length: Int) -> String {
        let start = image.startIndex + offset
        let bytes = image[start..<(start + length)].prefix { $0 != 0 }
        let chars = bytes.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : Character(".") }
        let trimmed = String(chars).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "(empty)" : trimmed
    }

    // MARK: - Output helpers

    mutating func line(_ text: String = "") {
        body.append(text)
    }

    mutating func heading(_ title: String) {
        line()
        line("== \(title) ==")
    }

    mutating func check(_ level: Level, _ message: String) {
        checks.append(Check(level: level, message: message))
    }

    private func count(_ level: Level) -> Int {
        checks.filter { $0.level == level }.count
    }

    // MARK: - Rendering

    mutating func render() -> [String] {
        fileSection()
        headerSection()
        tagSection()
        globalSection()
        dspDumpSection()
        extraRAMSection()
        voiceSection()
        directorySection()
        sampleSection()
        echoSection()
        ramMapSection()
        complianceSection()

        let result = "RESULT: \(count(.fail)) FAIL, \(count(.warn)) WARN, \(count(.info)) INFO, \(count(.pass)) PASS"
        return ["SPC INSPECTION: \(fileName)", result] + body
    }

    private mutating func fileSection() {
        heading("FILE")
        line("Name: \(fileName)")
        line("Size: \(image.count) bytes (\(kb(image.count)) KB)")
        line("Standard image: \(SPCLayout.fileSize) bytes = header \(SPCLayout.headerSize) + RAM \(SPCLayout.ramSize) + DSP \(SPCLayout.dspSize) + extra RAM \(SPCLayout.extraRAMSize)")
        let trailing = image.count - SPCLayout.fileSize
        if trailing > 0 {
            let nonzero = image[(image.startIndex + SPCLayout.fileSize)...].filter { $0 != 0 }.count
            line("Trailing bytes after image: \(trailing) (\(nonzero) nonzero, ignored by the compiler)")
            check(.info, "\(trailing) trailing bytes past the \(SPCLayout.fileSize)-byte image are ignored")
        }
        line("SHA-256 (whole file): \(sha256(image))")
    }

    private mutating func headerSection() {
        heading("HEADER")
        line("Signature: \(SPCLayout.signature)")
        line("Bytes 0x21-0x22: \(hex8(imageByte(0x21))) \(hex8(imageByte(0x22)))")
        let tagFlag = imageByte(0x23)
        line("Tag flag (0x23): $\(hex8(tagFlag)) (\(tagFlagText(tagFlag)))")
        let version = imageByte(0x24)
        line("Version minor (0x24): \(version)\(version == 30 ? " (v0.30)" : "")")
        line("PC $\(hex16(Int(snapshot.pc)))  A $\(hex8(Int(snapshot.a)))  X $\(hex8(Int(snapshot.x)))  Y $\(hex8(Int(snapshot.y)))  SP $\(hex8(Int(snapshot.sp)))")
        line("PSW $\(hex8(Int(snapshot.psw)))  flags \(pswFlags(Int(snapshot.psw)))")

        if imageByte(0x21) == 0x1A && imageByte(0x22) == 0x1A {
            check(.pass, "Bytes 0x21-0x22 are 1A 1A")
        } else {
            check(.warn, "Bytes 0x21-0x22 should be 1A 1A, found \(hex8(imageByte(0x21))) \(hex8(imageByte(0x22)))")
        }
        if version == 30 {
            check(.pass, "Format version is v0.30")
        } else {
            check(.warn, "Format version byte is \(version), expected 30 (v0.30)")
        }
        switch tagFlag {
        case 0x1A: check(.pass, "Tag flag 1A: ID666 tags present")
        case 0x1B: check(.info, "Tag flag 1B: no ID666 tags")
        default: check(.warn, "Tag flag $\(hex8(tagFlag)) is neither 1A (tags) nor 1B (no tags)")
        }

        let pc = Int(snapshot.pc)
        if pc < 0x0200 {
            check(.warn, "PC $\(hex16(pc)) points into the direct page or stack")
        } else if pc >= 0xFFC0 {
            check(.warn, "PC $\(hex16(pc)) points into the IPL ROM window")
        } else {
            check(.pass, "PC $\(hex16(pc)) is in main RAM")
        }
    }

    private func tagFlagText(_ flag: Int) -> String {
        switch flag {
        case 0x1A: return "tags present"
        case 0x1B: return "no tags"
        default: return "unknown"
        }
    }

    private func pswFlags(_ psw: Int) -> String {
        let names = ["N", "V", "P", "B", "H", "I", "Z", "C"]
        return names.enumerated().map { index, name in
            (psw >> (7 - index)) & 1 == 1 ? name : "."
        }.joined()
    }

    private mutating func tagSection() {
        heading("ID666 TAGS (text format)")
        let tagFlag = imageByte(0x23)
        if tagFlag != 0x1A {
            line("Note: tag flag is not 1A, so these fields may not be valid.")
        }
        line("Title (0x2E, 32): \(text(0x2E, 32))")
        line("Game (0x4E, 32): \(text(0x4E, 32))")
        line("Dumper (0x6E, 16): \(text(0x6E, 16))")
        line("Comments (0x7E, 32): \(text(0x7E, 32))")
        line("Dump date (0x9E, 11): \(text(0x9E, 11))")
        line("Song length (0xA9, 3, seconds): \(text(0xA9, 3))")
        line("Fade length (0xAC, 5, ms): \(text(0xAC, 5))")
        line("Artist (0xB1, 32): \(text(0xB1, 32))")

        let disabled = imageByte(0xD1)
        line("Channels disabled in dump (0xD1): $\(hex8(disabled)) voices \(voiceList(disabled))")
        let emulator = imageByte(0xD2)
        let emulatorName = ["unknown", "ZSNES", "Snes9x"]
        line("Emulator (0xD2): \(emulator) (\(emulator < emulatorName.count ? emulatorName[emulator] : "unrecognized"))")
    }

    private mutating func globalSection() {
        heading("DSP GLOBAL REGISTERS")
        line("MVOL  L $0C = \(signed(dspByte(0x0C)))  R $1C = \(signed(dspByte(0x1C)))")
        line("EVOL  L $2C = \(signed(dspByte(0x2C)))  R $3C = \(signed(dspByte(0x3C)))")
        line("EFB   $0D = \(signed(dspByte(0x0D)))")
        let firTaps = stride(from: 0x0F, to: 0x80, by: 0x10).map { signed(dspByte($0)) }
        line("FIR   $0F,$1F..$7F = \(firTaps.joined(separator: " "))")

        let kon = dspByte(0x4C), koff = dspByte(0x5C), endx = dspByte(0x7C)
        let pmon = dspByte(0x2D), non = dspByte(0x3D), eon = dspByte(0x4D)
        let flg = dspByte(0x6C)
        line("KON   $4C = \(hex8(kon))  voices \(voiceList(kon))")
        line("KOFF  $5C = \(hex8(koff))  voices \(voiceList(koff))")
        line("ENDX  $7C = \(hex8(endx))  voices \(voiceList(endx))")
        line("PMON  $2D = \(hex8(pmon))  voices \(voiceList(pmon))")
        line("NON   $3D = \(hex8(non))  voices \(voiceList(non))")
        line("EON   $4D = \(hex8(eon))  voices \(voiceList(eon))")
        line("FLG   $6C = \(hex8(flg))  soft-reset \(yesNo(flg & 0x80 != 0)), mute \(yesNo(flg & 0x40 != 0)), echo-write-disabled \(yesNo(flg & 0x20 != 0)), noise clock \(flg & 0x1F)")
        line("DIR   $5D = \(hex8(dirPage))  directory at $\(hex16(dirBase))")
        line("ESA   $6D = \(hex8(dspByte(0x6D)))  echo buffer at $\(hex16(echoStart))")
        line("EDL   $7D = \(hex8(dspByte(0x7D)))  echo length \(echoLength) bytes")

        if flg & 0x80 != 0 {
            check(.warn, "FLG soft-reset bit is set, so the DSP is held in reset in this dump")
        }
        if flg & 0x40 != 0 {
            check(.info, "FLG mute bit is set, so the dump is silent")
        }
    }

    private mutating func dspDumpSection() {
        heading("DSP REGISTERS (all 128 bytes, offset: values)")
        for row in 0..<8 {
            let values = (0..<16).map { hex8(dspByte(row * 16 + $0)) }
            line("\(hex8(row * 16)): \(values.joined(separator: " "))")
        }
    }

    private mutating func extraRAMSection() {
        heading("EXTRA RAM (IPL window, $FFC0-$FFFF in the dump)")
        let extra = snapshot.extraRAM
        for row in 0..<(extra.count / 16) {
            let values = (0..<16).map { i -> String in
                hex8(Int(extra[extra.startIndex + row * 16 + i]))
            }
            line("\(hex16(0xFFC0 + row * 16)): \(values.joined(separator: " "))")
        }
    }

    private func unresolvedReason(srcn: Int) -> String {
        let entry = dirBase + srcn * 4
        if entry + 4 > SPCLayout.ramSize {
            return "directory entry $\(hex16(entry)) lies outside RAM"
        }
        let start = ramWord(entry)
        if start + BRR.blockSize > SPCLayout.ramSize {
            return "start $\(hex16(start)) leaves no room for a BRR block"
        }
        if (start..<SPCLayout.ramSize).allSatisfy({ ramByte($0) == 0 }) {
            return "zero from $\(hex16(start)) to the end of RAM (no BRR data)"
        }
        return "no end block (header bit 0) found from $\(hex16(start)) to the end of RAM"
    }

    /// Fingerprint of the first 256 bytes at an unresolved voice's start address,
    /// so identical unresolved data can be matched across songs.
    private func unresolvedFingerprint(srcn: Int) -> String? {
        let entry = dirBase + srcn * 4
        guard entry + 4 <= SPCLayout.ramSize else { return nil }
        let start = ramWord(entry)
        guard start < SPCLayout.ramSize else { return nil }
        let length = min(256, SPCLayout.ramSize - start)
        let window = Data((0..<length).map { UInt8(ramByte(start + $0)) })
        let nonzero = window.filter { $0 != 0 }.count
        return "window $\(hex16(start))+\(length): \(nonzero) nonzero byte(s), sha256 \(sha256(window).prefix(16))"
    }

    private mutating func voiceSection() {
        heading("VOICES")
        var firstVoiceFor: [Int: Int] = [:]
        var unresolvedCount = 0

        for v in 0..<8 {
            let base = v * 0x10
            let srcn = dspByte(base + 0x04)
            let pitch = ((dspByte(base + 0x03) & 0x3F) << 8) | dspByte(base + 0x02)
            let ratio = Double(pitch) / 4096
            let adsr1 = dspByte(base + 0x05), adsr2 = dspByte(base + 0x06), gain = dspByte(base + 0x07)

            line("Voice \(v): VOLL \(signed(dspByte(base))) VOLR \(signed(dspByte(base + 1)))  PITCH $\(hex16(pitch)) (x\(fixed(ratio, 3)), ~\(fixed(ratio * 32000, 0)) Hz)")
            line("  SRCN $\(hex8(srcn))  ADSR1 $\(hex8(adsr1))  ADSR2 $\(hex8(adsr2))  GAIN $\(hex8(gain))  \(envelopeText(adsr1: adsr1, adsr2: adsr2, gain: gain))")
            line("  ENVX $\(hex8(dspByte(base + 0x08)))  OUTX $\(hex8(dspByte(base + 0x09)))  keyed \(yesNo((dspByte(0x4C) >> v) & 1 == 1))  key-off \(yesNo((dspByte(0x5C) >> v) & 1 == 1))  ended \(yesNo((dspByte(0x7C) >> v) & 1 == 1))")

            let firstVoice = firstVoiceFor[srcn]
            if firstVoice == nil { firstVoiceFor[srcn] = v }
            let shared = firstVoice.map { " (same SRCN as voice \($0))" } ?? ""

            if let sample = analysis.samples.first(where: { Int($0.srcn) == srcn }) {
                let loopText = sample.loops ? "loop yes" : "loop no"
                line("  Sample: RESOLVED start $\(hex16(sample.start)), \(sample.data.count) bytes, \(loopText)\(shared)")
                if firstVoice != nil {
                    check(.info, "Voices \(firstVoice ?? v) and \(v) share SRCN $\(hex8(srcn))")
                }
            } else if analysis.unresolvedVoices.contains(UInt8(srcn)) {
                let reason = unresolvedReason(srcn: srcn)
                let fingerprint = unresolvedFingerprint(srcn: srcn).map { " | \($0)" } ?? ""
                line("  Sample: UNRESOLVED, \(reason)\(fingerprint)\(shared)")
                if firstVoice == nil {
                    unresolvedCount += 1
                    check(.warn, "Voice \(v) (SRCN $\(hex8(srcn))) is unresolved: \(reason)")
                }
            } else {
                line("  Sample: UNUSED (directory entry for SRCN $\(hex8(srcn)) is zero)\(shared)")
            }
        }

        if unresolvedCount == 0 {
            check(.pass, "All voices resolve to valid BRR or are unused")
        } else {
            check(.info, "\(unresolvedCount) unresolved voice(s). The compiler keeps their RAM bytes as-is, and they are not deduplicated.")
        }
    }

    private func envelopeText(adsr1: Int, adsr2: Int, gain: Int) -> String {
        if adsr1 & 0x80 != 0 {
            return "ADSR attack \(adsr1 & 0x0F), decay \((adsr1 >> 4) & 0x07), sustain rate \(adsr2 & 0x1F), sustain level \((adsr2 >> 5) & 0x07)"
        }
        if gain & 0x80 == 0 {
            return "GAIN direct level \(gain & 0x7F)"
        }
        let modes = ["linear decrease", "exponential decrease", "linear increase", "bent increase"]
        return "GAIN \(modes[(gain >> 5) & 0x03]), rate \(gain & 0x1F)"
    }

    private mutating func directorySection() {
        heading("SOURCE DIRECTORY")
        let tableEnd = dirBase + 1024
        line("DIR $\(hex8(dirPage)): table $\(hex16(dirBase)) to $\(hex16(tableEnd - 1)) (1024 bytes)")
        if tableEnd > SPCLayout.ramSize {
            check(.fail, "Source directory table at $\(hex16(dirBase)) extends past the end of RAM")
        }

        var populated = 0
        for srcn in 0..<256 {
            let entry = dirBase + srcn * 4
            guard entry + 4 <= SPCLayout.ramSize else { continue }
            let start = ramWord(entry)
            let loop = ramWord(entry + 2)
            if start == 0 && loop == 0 { continue }
            populated += 1
            let users = (0..<8).filter { dspByte($0 * 0x10 + 0x04) == srcn }.map { String($0) }
            let usage = users.isEmpty ? "not used by any voice" : "voices \(users.joined(separator: ","))"
            line("SRCN $\(hex8(srcn)) @ $\(hex16(entry)): start $\(hex16(start)) loop $\(hex16(loop))  \(usage)")
        }
        line("Populated entries: \(populated) of 256")
    }

    private mutating func sampleSection() {
        let totalBytes = analysis.samples.reduce(0) { $0 + $1.data.count }
        heading("SAMPLES (\(analysis.samples.count) resolved, \(totalBytes) BRR bytes)")
        if analysis.samples.isEmpty {
            check(.info, "No resolvable samples in this file")
        }

        for sample in analysis.samples {
            let srcn = Int(sample.srcn)
            let blocks = sample.data.count / BRR.blockSize
            let end = sample.start + sample.data.count - 1
            line()
            line("SRCN $\(hex8(srcn)): dir $\(hex16(sample.directoryAddress)), start $\(hex16(sample.start)), end $\(hex16(end)), \(sample.data.count) bytes, \(blocks) blocks")

            if sample.loops, let offset = sample.loopOffset {
                let loopAddress = sample.start + offset
                line("  loop: yes, loop address $\(hex16(loopAddress)), offset \(offset) bytes (block \(offset / BRR.blockSize))")
                if offset < 0 || offset >= sample.data.count {
                    check(.warn, "SRCN $\(hex8(srcn)): loop offset \(offset) is outside the scanned sample range (0..<\(sample.data.count) bytes)")
                }
                if offset % BRR.blockSize != 0 {
                    check(.warn, "SRCN $\(hex8(srcn)): loop offset \(offset) is not aligned to a \(BRR.blockSize)-byte BRR block boundary relative to the sample start")
                }
            } else {
                line("  loop: no")
            }
            line("  SHA-256: \(sha256(sample.data))")

            var filters = [0, 0, 0, 0]
            var highShift = 0
            var headers: [String] = []
            for b in 0..<blocks {
                let header = Int(sample.data[sample.data.startIndex + b * BRR.blockSize])
                filters[(header >> 2) & 0x03] += 1
                if header >> 4 > 12 { highShift += 1 }
                headers.append(hex8(header))
            }
            line("  filters 0:\(filters[0]) 1:\(filters[1]) 2:\(filters[2]) 3:\(filters[3]), shift 13-15 blocks: \(highShift)")
            line("  block headers:")
            for chunk in stride(from: 0, to: headers.count, by: 16) {
                line("    " + headers[chunk..<min(chunk + 16, headers.count)].joined(separator: " "))
            }
            if highShift > 0 {
                check(.warn, "SRCN $\(hex8(srcn)): \(highShift) block(s) use shift 13-15, which encoders normally do not produce")
            }

            let directoryRange = dirBase..<(dirBase + 1024)
            if sample.start < directoryRange.upperBound && end >= directoryRange.lowerBound {
                check(.warn, "SRCN $\(hex8(srcn)) sample data overlaps the source directory table")
            }
        }
    }

    private func samplesOverlapping(_ range: Range<Int>) -> [Int] {
        analysis.samples.filter {
            $0.start < range.upperBound && $0.start + $0.data.count > range.lowerBound
        }.map { Int($0.srcn) }
    }

    private mutating func echoSection() {
        heading("ECHO")
        let eon = dspByte(0x4D)
        let echoEnd = echoStart + echoLength
        line("Echo buffer $\(hex16(echoStart))-$\(hex16(echoEnd - 1)) (\(echoLength) bytes), enabled voices \(voiceList(eon))")

        guard eon != 0 else {
            check(.info, "Echo is not enabled on any voice")
            return
        }
        if echoEnd > SPCLayout.ramSize {
            check(.warn, "Echo buffer runs past the end of RAM and wraps")
        }
        let overlaps = samplesOverlapping(echoStart..<min(echoEnd, SPCLayout.ramSize))
        if !overlaps.isEmpty {
            let list = overlaps.map { "$\(hex8($0))" }.joined(separator: ", ")
            check(.warn, "Echo buffer overlaps sample data for SRCN \(list)")
        }
    }

    private mutating func ramMapSection() {
        heading("RAM MAP (each cell = 256 bytes; # = nonzero, . = all zero)")
        for row in 0..<16 {
            var cells = ""
            for cell in 0..<16 {
                let base = row * 0x1000 + cell * 0x100
                let nonzero = (base..<(base + 0x100)).contains { ramByte($0) != 0 }
                cells.append(nonzero ? "#" : ".")
            }
            line("$\(hex16(row * 0x1000)) \(cells)")
        }

        let regions: [(String, Range<Int>)] = [
            ("Direct page", 0x0000..<0x0100),
            ("Stack page", 0x0100..<0x0200),
            ("Main RAM", 0x0200..<0xFFC0),
            ("IPL window", 0xFFC0..<0x10000),
        ]
        for (name, range) in regions {
            let nonzero = range.filter { ramByte($0) != 0 }.count
            line("\(name) $\(hex16(range.lowerBound))-$\(hex16(range.upperBound - 1)): \(nonzero) nonzero of \(range.count) bytes")
        }
    }

    private mutating func complianceSection() {
        heading("COMPLIANCE CHECKS")
        for item in checks {
            line("[\(item.level.rawValue)] \(item.message)")
        }
    }
}
