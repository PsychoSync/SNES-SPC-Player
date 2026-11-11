import CryptoKit
import Foundation

/// Location of one sample inside the packed pool.
public struct SampleSlot: Equatable {
    public let offset: Int
    public let length: Int
}

/// A unique BRR sample. `index` is also its slot index in the packed pool.
public struct LibrarySample: Equatable {
    public let index: Int
    public let data: Data
}

/// Master pool of unique BRR samples.
///
/// Samples are keyed by SHA-256 digest, and the candidates in a digest bucket
/// are compared byte-for-byte. A hash collision therefore cannot merge two
/// different samples.
public struct SampleLibrary {
    public private(set) var samples: [LibrarySample] = []
    /// Total number of sample uses handed to `intern`, before deduplication.
    public private(set) var scannedCount = 0
    private var buckets: [Data: [Int]] = [:]

    public init() {}

    /// Adds `data` to the pool if it is new and returns its index.
    @discardableResult
    public mutating func intern(_ data: Data) -> Int {
        scannedCount += 1
        let digest = Data(SHA256.hash(data: data))
        for candidate in buckets[digest, default: []] where samples[candidate].data == data {
            return candidate
        }
        let index = samples.count
        samples.append(LibrarySample(index: index, data: data))
        buckets[digest, default: []].append(index)
        return index
    }

    /// Concatenates the unique samples in index order. Every BRR chain is a
    /// whole number of 9-byte blocks, so each slot starts on a block boundary.
    public func layout() -> (pool: Data, slots: [SampleSlot]) {
        var pool = Data()
        var slots: [SampleSlot] = []
        slots.reserveCapacity(samples.count)
        for sample in samples {
            slots.append(SampleSlot(offset: pool.count, length: sample.data.count))
            pool.append(sample.data)
        }
        return (pool, slots)
    }
}
