import Foundation

/// Runs SnesCubicPlayer/tools/build_rom.py. It takes the SPC files, fills the ROM, and reports the result as JSON.
enum ROMBuilder {
    /// Finds SnesCubicPlayer in the repository, searching up from the app bundle and the working directory.
    static func findProjectDirectory() -> URL? {
        let fileManager = FileManager.default
        let starts = [
            Bundle.main.bundleURL,
            URL(fileURLWithPath: fileManager.currentDirectoryPath),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("SNES-SPC-Player")
        ]
        for start in starts {
            var directory = start
            for _ in 0..<8 {
                if isProjectDirectory(directory) { return directory }
                let candidate = directory.appendingPathComponent("SnesCubicPlayer", isDirectory: true)
                if isProjectDirectory(candidate) { return candidate }
                let parent = directory.deletingLastPathComponent()
                if parent.path == directory.path { break }
                directory = parent
            }
        }
        return nil
    }

    private static func isProjectDirectory(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("tools/build_rom.py").path)
    }

    /// The OpenCubicPlayer font shipped in the app bundle. Running from a checkout uses the copy in assets/fonts.
    static func bundledOCPFont() -> URL? {
        if let url = Bundle.main.url(forResource: "font8x8.inc", withExtension: "c") {
            return url
        }
        let checkout = findProjectDirectory()?.appendingPathComponent("assets/fonts/font8x8.inc.c")
        return checkout.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private static let pythonCandidates = ["/usr/local/bin/python3", "/opt/homebrew/bin/python3", "/usr/bin/python3"]

    struct BuildError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The JSON result printed by build_rom.py --json. Keys are snake_case in the script.
    struct StorageReport: Decodable {
        /// "ok", "too_many" (songs do not fit, exit 3) or "error".
        let status: String
        let mode: String?
        let songsTotal: Int?
        let songsIncluded: Int?
        let songsRejected: Int?
        let firstRejected: String?
        let skippedInvalid: [String]?
        let romBytesCapacity: Int?
        let romBytesUsed: Int?
        let romBytesFree: Int?
        let output: String?
        let blockModes: [String: Int]?
        let fftSpectrum: Bool?
        let controlDetails: [String: Int]?
        let message: String?

        /// True when every song fits in the ROM.
        var fits: Bool { status == "ok" && (songsRejected ?? 0) == 0 }

        var description: String {
            var lines: [String] = []
            if let total = songsTotal, let included = songsIncluded {
                lines.append("Songs: \(included) of \(total) fit in the \(mode ?? "ROM").")
            }
            if let first = firstRejected {
                lines.append("First song that does not fit: \(first)")
            }
            if let used = romBytesUsed, let capacity = romBytesCapacity {
                lines.append("ROM space: \(Format.bytes(used)) used of \(Format.bytes(capacity)).")
            }
            if let modes = blockModes, !modes.isEmpty {
                let text = modes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
                lines.append("Block encodings: \(text)")
            }
            if let skipped = skippedInvalid, !skipped.isEmpty {
                lines.append("Skipped (not valid SPC files): \(skipped.joined(separator: ", "))")
            }
            if fftSpectrum == false {
                lines.append("Prerecorded FFT spectrum is unavailable without a local IPL dump.")
            }
            if let uncontrolled = controlDetails?["uncontrolled"], uncontrolled > 0 {
                lines.append("\(uncontrolled) song(s) lack validated playback controls. Switching away from those songs may require resetting the console.")
            }
            return lines.joined(separator: "\n")
        }
    }

    /// Blocking. Call from a background queue. Fails unless every song fits.
    static func build(songs: [Song], hirom: Bool, output: URL,
                      compression: CompressionSettings = CompressionSettings(), font: URL?) throws {
        let report = try run(songs: songs, hirom: hirom, output: output, compression: compression,
                             font: font, fitFirst: false)
        guard report.fits else {
            throw BuildError(message: "Only \(report.songsIncluded ?? 0) of \(report.songsTotal ?? songs.count) songs fit in the ROM. Remove some songs and try again.")
        }
    }

    /// Blocking. Call from a background queue. Reports the songs that fit without writing a ROM.
    static func estimate(songs: [Song], hirom: Bool, compression: CompressionSettings, font: URL?) throws -> StorageReport {
        try run(songs: songs, hirom: hirom, output: nil, compression: compression, font: font, fitFirst: true)
    }

    /// Returns the parsed report for "ok" and "too_many". Throws for errors and missing tools.
    private static func run(songs: [Song], hirom: Bool, output: URL?,
                            compression: CompressionSettings, font: URL?, fitFirst: Bool) throws -> StorageReport {
        guard !songs.isEmpty else {
            throw BuildError(message: "Add at least one SPC file first.")
        }
        guard let project = findProjectDirectory() else {
            throw BuildError(message: "SnesCubicPlayer/tools/build_rom.py was not found. Keep the app inside the SNES-SPC-Player checkout.")
        }
        guard let python = pythonCandidates.first(where: isSupportedPython) else {
            throw BuildError(message: "Python 3.10 or newer was not found.")
        }

        // A real build turns a TrueType or OpenType font into a table in this folder. A dry run never reads the font.
        let fontDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sspb-font-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fontDirectory) }
        var fontTable = font
        if output != nil {
            guard let font else {
                throw BuildError(message: "The 512×224 player's font was not found. Reinstall the app, or choose a font in Settings.")
            }
            try FileManager.default.createDirectory(at: fontDirectory, withIntermediateDirectories: true)
            fontTable = try FontImport.tableFile(for: font, in: fontDirectory)
        }

        // Exomizer and 64tass ship inside the app bundle. When they are missing, build_rom.py finds them on PATH.
        let resources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
        let exomizer = resources.appendingPathComponent("exomizer")
        let assembler = resources.appendingPathComponent("64tass")
        let arguments = commandLine(
            project: project, songPaths: songs.map { $0.url.path }, hirom: hirom,
            compression: compression, font: fontTable, output: output, fitFirst: fitFirst,
            exomizer: FileManager.default.isExecutableFile(atPath: exomizer.path) ? exomizer.path : nil,
            tass: FileManager.default.isExecutableFile(atPath: assembler.path) ? assembler.path : nil)

        // Stdout carries only the JSON report. Warnings go to a temp file so a large amount of stderr cannot block the process.
        let errorURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sspb-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errorURL) }

        let stdout = Pipe()
        let stderr = try FileHandle(forWritingTo: errorURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = arguments
        process.currentDirectoryURL = project
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
        let probe = resources.appendingPathComponent("spc_probe")
        if FileManager.default.isExecutableFile(atPath: probe.path) {
            environment["SSPB_SPC_PROBE"] = probe.path
        }
        process.environment = environment
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try? stderr.close()

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let report = try? decoder.decode(StorageReport.self, from: data) {
            if report.status == "error" {
                throw BuildError(message: report.message ?? "build_rom.py failed.")
            }
            if report.status == "ok" || report.status == "too_many" {
                return report
            }
        }

        let text = (try? String(contentsOf: errorURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        throw BuildError(message: text.isEmpty ? "build_rom.py failed." : String(text.suffix(1200)))
    }

    /// The build_rom.py arguments for one run. Kept free of side effects so the options can be tested directly.
    static func commandLine(project: URL, songPaths: [String], hirom: Bool, compression: CompressionSettings,
                            font: URL?, output: URL?, fitFirst: Bool,
                            exomizer: String?, tass: String?) -> [String] {
        var arguments = [
            project.appendingPathComponent("tools/build_rom.py").path,
            "--mode", hirom ? "hirom" : "exhirom",
            "--codec", compression.romCodec,
            "--json"
        ]
        if let font {
            arguments += ["--ocp-font", font.path, "--hook-policy", "release"]
        }
        if fitFirst { arguments.append("--fit-first") }
        if let output {
            arguments += ["--out", output.path]
        } else {
            arguments.append("--dry-run")
        }
        if let exomizer { arguments += ["--exomizer", exomizer] }
        if let tass { arguments += ["--tass", tass] }
        arguments.append("--")
        arguments += songPaths
        return arguments
    }

    private static func isSupportedPython(_ path: String) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: path) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-c", "import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
