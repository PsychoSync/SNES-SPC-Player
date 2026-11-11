import Foundation

/// Byte-oriented LZSS codec used for the sample pool and song records.
///
/// Stream layout: a u32 little-endian uncompressed size, then groups of
/// 8 tokens. Each group starts with a flag byte, where bit i = 1 means token
/// i is a literal byte and bit i = 0 means token i is a 2-byte match:
///   byte 0: low 8 bits of (distance - 1)
///   byte 1: high 4 bits of (distance - 1) in bits 4-7, length - 3 in bits 0-3
/// Distances reach 4096 bytes back, and lengths run from 3 to 18.
public enum LZSS {
    static let windowSize = 4096
    static let minMatch = 3
    static let maxMatch = 18
    static let maxChain = 32

    public static func compress(_ input: Data) -> Data {
        let src = [UInt8](input)
        var body: [UInt8] = []
        body.reserveCapacity(src.count / 2 + 16)

        var head = [Int](repeating: -1, count: 1 << 16)
        var prev = [Int](repeating: -1, count: src.count)

        func hash(_ p: Int) -> Int {
            (Int(src[p]) << 8 ^ Int(src[p + 1]) << 4 ^ Int(src[p + 2])) & 0xFFFF
        }
        func insert(_ p: Int) {
            guard p + 2 < src.count else { return }
            let h = hash(p)
            prev[p] = head[h]
            head[h] = p
        }

        var flagPos = 0
        var tokensInGroup = 8
        var pos = 0
        while pos < src.count {
            if tokensInGroup == 8 {
                flagPos = body.count
                body.append(0)
                tokensInGroup = 0
            }

            var bestLen = 0
            var bestDist = 0
            if pos + minMatch <= src.count {
                let maxLen = min(maxMatch, src.count - pos)
                var candidate = head[hash(pos)]
                var chain = 0
                while candidate >= 0, pos - candidate <= windowSize, chain < maxChain {
                    var len = 0
                    while len < maxLen && src[candidate + len] == src[pos + len] {
                        len += 1
                    }
                    if len > bestLen {
                        bestLen = len
                        bestDist = pos - candidate
                        if len == maxLen { break }
                    }
                    candidate = prev[candidate]
                    chain += 1
                }
            }

            if bestLen >= minMatch {
                let value = bestDist - 1
                body.append(UInt8(value & 0xFF))
                body.append(UInt8(((value >> 8) << 4) | (bestLen - minMatch)))
                for p in pos..<(pos + bestLen) { insert(p) }
                pos += bestLen
            } else {
                body[flagPos] |= UInt8(1 << tokensInGroup)
                body.append(src[pos])
                insert(pos)
                pos += 1
            }
            tokensInGroup += 1
        }

        var out = ByteWriter()
        out.u32(UInt32(src.count))
        out.bytes(Data(body))
        return out.data
    }

    public static func decompress(_ data: Data) throws -> Data {
        var reader = ByteReader(data)
        let size = Int(try reader.u32())
        let src = [UInt8](try reader.bytes(reader.remaining))

        var out: [UInt8] = []
        out.reserveCapacity(size)
        var i = 0
        while out.count < size {
            guard i < src.count else { throw FormatError.truncated(needed: 1, available: 0) }
            let flags = src[i]
            i += 1
            for bit in 0..<8 where out.count < size {
                if flags & (1 << bit) != 0 {
                    guard i < src.count else { throw FormatError.truncated(needed: 1, available: 0) }
                    out.append(src[i])
                    i += 1
                } else {
                    guard i + 1 < src.count else { throw FormatError.truncated(needed: 2, available: src.count - i) }
                    let b0 = Int(src[i])
                    let b1 = Int(src[i + 1])
                    i += 2
                    let distance = (((b1 >> 4) << 8) | b0) + 1
                    let length = (b1 & 0x0F) + minMatch
                    guard distance <= out.count else { throw FormatError.invalid("LZSS distance past start") }
                    guard out.count + length <= size else { throw FormatError.invalid("LZSS match overruns output") }
                    let start = out.count - distance
                    for k in 0..<length {
                        out.append(out[start + k])
                    }
                }
            }
        }
        return Data(out)
    }
}
