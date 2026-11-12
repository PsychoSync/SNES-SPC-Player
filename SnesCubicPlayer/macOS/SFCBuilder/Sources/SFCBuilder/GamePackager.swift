import Foundation
import SPCBankCore

/// Writes one .ssb bank per game, so a library can be converted without ROM space limits.
enum GamePackager {
    struct Output {
        /// The .ssb files that were written.
        let written: [URL]
        /// Songs or whole games that could not be packaged, each with a reason.
        let failures: [String]
    }

    /// Groups songs by their ID666 game field and writes one .ssb per group into `folder`.
    /// Songs without a game name go into "Unknown Game". Throws only when nothing could be written.
    static func write(_ songs: [Song], to folder: URL, compression: CompressionSettings) throws -> Output {
        let codec: PackCodec = compression.enabled && compression.codec == "exomizer" ? .exomizer : .lzss
        let groups = Dictionary(grouping: songs, by: gameName(for:))
        var written: [URL] = []
        var failures: [String] = []

        for game in groups.keys.sorted() {
            let group = groups[game] ?? []
            do {
                let inputs = try group.map { song in
                    SPCInput(name: song.url.lastPathComponent, data: try Data(contentsOf: song.url))
                }
                let result = try BankBuilder.build(inputs, codec: codec, keepTags: true)
                failures += result.skipped
                let target = uniqueURL(for: fileName(for: game), in: folder)
                try result.bank.write(to: target, options: .atomic)
                written.append(target)
            } catch {
                failures.append("\(game): \(error.localizedDescription)")
            }
        }

        if written.isEmpty, let failure = failures.first {
            throw BuildFailure(message: failure)
        }
        return Output(written: written, failures: failures)
    }

    /// Adds " 2", " 3"… before the extension so an existing file is never overwritten.
    static func uniqueURL(for fileName: String, in folder: URL) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = folder.appendingPathComponent(fileName)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(index).\(ext)")
            index += 1
        }
        return candidate
    }

    private static func gameName(for song: Song) -> String {
        let game = song.info.game.trimmingCharacters(in: .whitespacesAndNewlines)
        return game.isEmpty ? "Unknown Game" : game
    }

    private static func fileName(for game: String) -> String {
        let safe = game
            .components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(safe.isEmpty ? "Unknown Game" : safe).ssb"
    }

    struct BuildFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
