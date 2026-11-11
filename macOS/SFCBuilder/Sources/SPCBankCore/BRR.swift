import Foundation

/// BRR (Bit Rate Reduction) sample scanning.
///
/// BRR data is a chain of 9-byte blocks: one header byte and 8 bytes of
/// 4-bit samples. Header bit 0 marks the final block, and bit 1 marks
/// the block as a loop point. A sample is only valid if its chain ends
/// with the end flag before the RAM space runs out.
public enum BRR {
    public static let blockSize = 9

    public struct Scan: Equatable {
        /// Length of the chain in bytes, including the end block.
        public let length: Int
        /// Whether the end block also has the loop flag set.
        public let loops: Bool
    }

    /// Walks BRR blocks starting at `start` in `ram` and returns the chain
    /// length. A single silent (all-zero) lead-in block is valid BRR and does
    /// not end the chain, but only when real data follows it. A longer silent
    /// run is empty RAM, not a sample. Returns nil if the chain never reaches
    /// an end block inside the RAM.
    public static func scan(_ ram: Data, from start: Int) -> Scan? {
        guard start >= 0, start + blockSize <= ram.count else { return nil }

        if isSilentBlock(ram, at: start) {
            let next = start + blockSize
            guard next + blockSize <= ram.count, !isSilentBlock(ram, at: next) else { return nil }
        }

        var offset = start
        while offset + blockSize <= ram.count {
            let header = ram[ram.startIndex + offset]
            offset += blockSize
            if header & 0x01 != 0 {
                let loops = header & 0x02 != 0
                return Scan(length: offset - start, loops: loops)
            }
        }
        return nil
    }

    private static func isSilentBlock(_ ram: Data, at offset: Int) -> Bool {
        let base = ram.startIndex + offset
        return ram[base ..< base + blockSize].allSatisfy { $0 == 0 }
    }
}
