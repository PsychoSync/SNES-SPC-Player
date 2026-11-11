import Foundation

/// Compression used for the sample pool and each song record.
///
/// The codec's raw value is written to the `.ssb` header (the reserved u16),
/// so a bank always decodes with the codec it was built with.
public enum PackCodec: UInt16, CaseIterable, Identifiable, Sendable {
    /// Built-in LZSS. No external tools are needed.
    case lzss = 0
    /// Exomizer in raw mode, run through the `exomizer` command-line tool.
    case exomizer = 1

    public var id: UInt16 { rawValue }

    public var title: String {
        switch self {
        case .lzss: return "LZSS (built-in)"
        case .exomizer: return "Exomizer"
        }
    }
}

/// Errors from the external Exomizer step.
public enum PackError: Error, CustomStringConvertible {
    case toolNotFound
    case toolFailed(String)

    public var description: String {
        switch self {
        case .toolNotFound:
            return "Exomizer was not found in the app bundle or on this Mac. Build the app with scripts/build-app.sh, or install it with: brew install exomizer"
        case let .toolFailed(message):
            return "exomizer failed: \(message)"
        }
    }
}

/// Packs and unpacks blobs with one codec.
///
/// The Exomizer binary is resolved once when the packer is created, so a bank
/// with many songs does not search the file system for every blob.
///
/// Exomizer blobs are framed as a u32 unpacked size followed by the raw stream.
/// An empty input is stored as size 0 with no stream, which avoids running the tool.
struct Packer {
    let codec: PackCodec
    private let exomizer: URL?

    init(codec: PackCodec, exomizer: URL? = ExomizerTool.locate()) throws {
        self.codec = codec
        self.exomizer = exomizer
        if codec == .exomizer && exomizer == nil {
            throw PackError.toolNotFound
        }
    }

    func pack(_ data: Data) throws -> Data {
        switch codec {
        case .lzss:
            return LZSS.compress(data)
        case .exomizer:
            var w = ByteWriter()
            w.u32(UInt32(data.count))
            if !data.isEmpty {
                // -C favors speed. The default optimizer takes about 20 seconds per
                // 64 KB song, and the output size is nearly the same here.
                w.bytes(try runExomizer(["raw", "-B", "-q", "-C"], input: data))
            }
            return w.data
        }
    }

    func unpack(_ data: Data) throws -> Data {
        switch codec {
        case .lzss:
            return try LZSS.decompress(data)
        case .exomizer:
            var r = ByteReader(data)
            let size = Int(try r.u32())
            let stream = try r.bytes(r.remaining)
            if size == 0 {
                guard stream.isEmpty else { throw FormatError.invalid("stray bytes after empty Exomizer blob") }
                return Data()
            }
            let output = try runExomizer(["raw", "-d", "-B", "-q"], input: stream)
            guard output.count == size else {
                throw FormatError.invalid("Exomizer output is \(output.count) bytes, expected \(size)")
            }
            return output
        }
    }

    /// Runs `exomizer` on a temporary input file and returns its output file.
    /// Arguments are the mode and flags. The input and output paths are appended here.
    private func runExomizer(_ flags: [String], input: Data) throws -> Data {
        guard let exomizer else { throw PackError.toolNotFound }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("spc-bank-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let inputURL = directory.appendingPathComponent("in.bin")
        let outputURL = directory.appendingPathComponent("out.bin")
        try input.write(to: inputURL)

        let process = Process()
        process.executableURL = exomizer
        process.arguments = flags + ["-o", outputURL.path, inputURL.path]
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let text = String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PackError.toolFailed(text.isEmpty ? "exit status \(process.terminationStatus)" : text)
        }
        return try Data(contentsOf: outputURL)
    }
}

/// Finds the `exomizer` binary. The copy bundled in the app's Resources folder
/// comes first. Then come the usual Homebrew locations and `PATH`, which cover
/// `swift run` and the test runner.
enum ExomizerTool {
    static func locate(
        resourceURL: URL? = Bundle.main.resourceURL,
        fileManager: FileManager = .default
    ) -> URL? {
        let pathDirectories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        var directories = [String]()
        if let resourceURL { directories.append(resourceURL.path) }
        directories += ["/opt/homebrew/bin", "/usr/local/bin"] + pathDirectories
        for directory in directories {
            let path = (directory as NSString).appendingPathComponent("exomizer")
            if fileManager.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
}
