import Foundation

/// Errors raised while reading or writing binary formats.
public enum FormatError: Error, Equatable, CustomStringConvertible {
    case truncated(needed: Int, available: Int)
    case badMagic(String)
    case unsupportedVersion(UInt16)
    case invalid(String)

    public var description: String {
        switch self {
        case let .truncated(needed, available):
            return "truncated data: needed \(needed) bytes, \(available) available"
        case let .badMagic(found):
            return "bad magic: \(found)"
        case let .unsupportedVersion(version):
            return "unsupported version \(version)"
        case let .invalid(reason):
            return "invalid data: \(reason)"
        }
    }
}

/// Lowercase hex string for a byte sequence, used for SHA-256 digests in logs.
public func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    bytes.map { String(format: "%02x", $0) }.joined()
}

/// Little-endian binary writer that appends to an in-memory buffer.
public struct ByteWriter {
    public private(set) var data = Data()

    public init() {}

    public mutating func u8(_ value: UInt8) {
        data.append(value)
    }

    public mutating func u16(_ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8(value >> 8))
    }

    public mutating func u32(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) {
            data.append(UInt8((value >> UInt32(shift)) & 0xFF))
        }
    }

    public mutating func bytes(_ value: Data) {
        data.append(value)
    }

    /// Writes a UTF-8 string preceded by a u16 byte count.
    public mutating func string(_ value: String) throws {
        let encoded = Data(value.utf8)
        guard encoded.count <= Int(UInt16.max) else {
            throw FormatError.invalid("string longer than 65535 bytes")
        }
        u16(UInt16(encoded.count))
        data.append(encoded)
    }
}

/// Bounds-checked little-endian reader over a byte buffer.
public struct ByteReader {
    private let data: Data
    public private(set) var offset: Int

    public init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    public var remaining: Int { data.endIndex - offset }

    public mutating func u8() throws -> UInt8 {
        try require(1)
        defer { offset += 1 }
        return data[offset]
    }

    public mutating func u16() throws -> UInt16 {
        try require(2)
        let lo = UInt16(data[offset])
        let hi = UInt16(data[offset + 1])
        offset += 2
        return lo | (hi << 8)
    }

    public mutating func u32() throws -> UInt32 {
        try require(4)
        var value: UInt32 = 0
        for i in 0..<4 {
            value |= UInt32(data[offset + i]) << UInt32(8 * i)
        }
        offset += 4
        return value
    }

    public mutating func bytes(_ count: Int) throws -> Data {
        try require(count)
        let slice = data[offset..<(offset + count)]
        offset += count
        return Data(slice)
    }

    public mutating func string() throws -> String {
        let count = Int(try u16())
        let raw = try bytes(count)
        guard let text = String(data: raw, encoding: .utf8) else {
            throw FormatError.invalid("string is not valid UTF-8")
        }
        return text
    }

    private func require(_ count: Int) throws {
        if count > remaining {
            throw FormatError.truncated(needed: count, available: remaining)
        }
    }
}
