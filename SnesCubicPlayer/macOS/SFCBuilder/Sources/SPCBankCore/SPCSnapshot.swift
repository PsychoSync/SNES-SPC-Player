import Foundation

/// Byte offsets for the SPC v0.30 file layout.
///
/// The file is a 0x100-byte header followed by the S-SMP state:
/// 64 KB of audio RAM, 128 bytes of DSP registers, and 64 bytes of
/// extra RAM (the IPL ROM area, which is not part of the song data).
public enum SPCLayout {
    /// The 33-byte signature at the start of every v0.30 file.
    public static let signature = "SNES-SPC700 Sound File Data v0.30"
    public static let headerSize = 0x100
    public static let ramSize = 0x10000
    public static let dspOffset = 0x10100
    public static let dspSize = 0x80
    public static let extraRAMOffset = 0x101C0
    public static let extraRAMSize = 0x40
    public static let fileSize = 0x10200
}

public enum SPCError: Error, Equatable, CustomStringConvertible {
    case wrongSize(Int)
    case badSignature

    public var description: String {
        switch self {
        case let .wrongSize(size):
            return "expected at least \(SPCLayout.fileSize) bytes, got \(size)"
        case .badSignature:
            return "missing SNES-SPC700 signature"
        }
    }
}

/// Parsed contents of one `.spc` file.
///
/// The original header is retained when requested; timing can be kept
/// separately from the descriptive ID666 fields.
public struct SPCSnapshot {
    public var title: String
    public var pc: UInt16
    public var a: UInt8
    public var x: UInt8
    public var y: UInt8
    public var psw: UInt8
    public var sp: UInt8
    public var ram: Data
    public var dsp: Data
    public var extraRAM: Data
    /// The raw 0x100-byte header, including ID666 text.
    public var header: Data

    /// ID666 playback length, not an estimate obtained by listening to the song.
    /// Text and binary ID666 layouts both store seconds at 0xA9.
    public var durationSeconds: Int? {
        guard header[0x23] == 0x1A else { return nil }
        let bytes = Array(header[0xA9..<0xAC])
        let digits = bytes.prefix { (48...57).contains($0) }
        let value: Int
        if !digits.isEmpty && bytes.dropFirst(digits.count).allSatisfy({ $0 == 0 || $0 == 32 }) {
            value = digits.reduce(0) { $0 * 10 + Int($1 - 48) }
        } else {
            value = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16
        }
        // The current SPC playback engine accepts lengths below 0x1FFF seconds.
        return (1..<0x1FFF).contains(value) ? value : nil
    }

    /// A minimal SPC header with only CPU state and timing, no descriptive tags.
    /// Reuses the existing compressed header field without changing the bank format.
    public var timingHeader: Data? {
        guard let seconds = durationSeconds else { return nil }
        var result = Data(count: SPCLayout.headerSize)
        result.replaceSubrange(0..<0x2E, with: header[0..<0x2E])
        result[0x23] = 0x1A
        if seconds <= 999 {
            result.replaceSubrange(0xA9..<0xAC, with: Data(String(format: "%03d", seconds).utf8))
        } else {
            result[0xA9] = UInt8(truncatingIfNeeded: seconds)
            result[0xAA] = UInt8(truncatingIfNeeded: seconds >> 8)
        }
        result.replaceSubrange(0xAC..<0xB1, with: header[0xAC..<0xB1])
        return result
    }

    /// Reads a `.spc` file image. Header bytes are validated, then the
    /// registers, RAM, DSP, and extra RAM are copied out.
    /// Files may be longer than the standard image. Some dumps append tag or
    /// extended-info data after it, so bytes past `fileSize` are ignored.
    public static func parse(_ file: Data) throws -> SPCSnapshot {
        guard file.count >= SPCLayout.fileSize else {
            throw SPCError.wrongSize(file.count)
        }
        let signature = String(decoding: file[0..<33], as: UTF8.self)
        guard signature == SPCLayout.signature else {
            throw SPCError.badSignature
        }

        let base = file.startIndex
        func byte(_ offset: Int) -> UInt8 { file[base + offset] }
        func word(_ offset: Int) -> UInt16 {
            UInt16(file[base + offset]) | (UInt16(file[base + offset + 1]) << 8)
        }

        let title = readTitle(file)
        return SPCSnapshot(
            title: title,
            pc: word(0x25),
            a: byte(0x27),
            x: byte(0x28),
            y: byte(0x29),
            psw: byte(0x2A),
            sp: byte(0x2B),
            ram: Data(file[(base + SPCLayout.headerSize)..<(base + SPCLayout.headerSize + SPCLayout.ramSize)]),
            dsp: Data(file[(base + SPCLayout.dspOffset)..<(base + SPCLayout.dspOffset + SPCLayout.dspSize)]),
            extraRAM: Data(file[(base + SPCLayout.extraRAMOffset)..<(base + SPCLayout.extraRAMOffset + SPCLayout.extraRAMSize)]),
            header: Data(file[base..<(base + SPCLayout.headerSize)])
        )
    }

    /// Reads the song title from the ID666 block at 0x2E. Text is returned
    /// as-is for display only.
    static func readTitle(_ file: Data) -> String {
        let base = file.startIndex
        let raw = file[(base + 0x2E)..<(base + 0x2E + 32)]
        let trimmed = raw.prefix { $0 != 0 }
        return String(decoding: trimmed, as: UTF8.self)
    }
}
