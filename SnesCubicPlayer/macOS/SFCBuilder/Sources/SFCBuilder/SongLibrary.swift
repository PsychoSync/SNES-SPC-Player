import CGme
import Foundation

/// ID666 metadata for one SPC file.
struct SongInfo {
    var title: String
    var artist: String
    var game: String
    var dumper: String
    var copyright: String
    var comment: String
    var lengthMs: Int

    var lengthText: String { Format.clock(Double(max(0, lengthMs)) / 1000) }

    /// The full ID666 tag, one field per line. Empty fields are left out.
    var tagText: String {
        let fields = [
            ("Title", title), ("Artist", artist), ("Game", game), ("Dumper", dumper),
            ("Copyright", copyright), ("Comment", comment)
        ]
        var lines = fields.filter { !$0.1.isEmpty }.map { "\($0.0): \($0.1)" }
        lines.append("Length: \(lengthText)")
        return lines.joined(separator: "\n")
    }

    static func read(from url: URL) -> SongInfo? {
        var raw = CGmeTrackInfo()
        var error = [CChar](repeating: 0, count: 256)
        guard cgme_read_info(url.path, &raw, &error, Int32(error.count)) == 0 else { return nil }
        return SongInfo(
            title: text(raw.song),
            artist: text(raw.author),
            game: text(raw.game),
            dumper: text(raw.dumper),
            copyright: text(raw.copyright),
            comment: text(raw.comment),
            lengthMs: Int(raw.play_length_ms)
        )
    }

    private static func text<T>(_ field: T) -> String {
        withUnsafeBytes(of: field) { String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
    }
}

/// Caches ID666 metadata so each file is parsed once. Safe to call from any thread.
final class SongInfoStore {
    static let shared = SongInfoStore()

    private let lock = NSLock()
    private var cache: [URL: SongInfo] = [:]

    func info(for url: URL) -> SongInfo? {
        lock.lock()
        let cached = cache[url]
        lock.unlock()
        if let cached { return cached }

        guard let info = SongInfo.read(from: url) else { return nil }
        lock.lock()
        cache[url] = info
        lock.unlock()
        return info
    }
}

/// A song that is part of the ROM.
struct Song {
    let url: URL
    let info: SongInfo
    let source: URL
}

/// A row in a file browser: a sub-folder, an .spc file, an .ssb bank, or a song inside an open bank.
struct FileEntry {
    enum Kind {
        case folder
        case spc
        case bank
        /// A song inside an open bank. `url` points at a temporary .spc file.
        case bankSong
    }

    let url: URL
    let kind: Kind

    var isFolder: Bool { kind == .folder }

    /// Songs that can be played. Banks are containers, so they are not playable.
    var isPlayable: Bool { kind == .spc || kind == .bankSong }
}

enum SPCFiles {
    static func isSPC(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "spc"
    }

    static func isBank(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "ssb"
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Lists the sub-folders and .spc files in a folder: folders first, each group sorted by name.
    static func listing(of directory: URL) -> [FileEntry] {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []

        var folders: [FileEntry] = []
        var files: [FileEntry] = []
        for url in children {
            if isDirectory(url) {
                folders.append(FileEntry(url: url, kind: .folder))
            } else if isSPC(url) {
                files.append(FileEntry(url: url, kind: .spc))
            } else if isBank(url) {
                files.append(FileEntry(url: url, kind: .bank))
            }
        }
        let byName: (FileEntry, FileEntry) -> Bool = {
            $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        return folders.sorted(by: byName) + files.sorted(by: byName)
    }

    /// Turns dropped items into .spc files. Folders contribute their own .spc files, one level deep.
    static func expand(_ urls: [URL]) -> [URL] {
        let sorted = urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        var result: [URL] = []
        for url in sorted {
            if isDirectory(url) {
                result += listing(of: url).filter { $0.kind == .spc }.map(\.url)
            } else if isSPC(url) {
                result.append(url)
            }
        }
        return result
    }
}

/// The songs going into the ROM, in order. Enforces the capacity of the current ROM type.
final class Playlist {
    struct AddResult {
        var added = 0
        var rejected = 0
        var unreadable = 0
        var duplicates = 0
        var errors: [String] = []
    }

    /// Reports whether a ROM built from these songs fits. Runs off the main thread.
    typealias FitTest = ([Song]) throws -> Bool

    private(set) var songs: [Song] = []
    private var observers: [() -> Void] = []
    private let worker = DispatchQueue(label: "SFCBuilder.fit", qos: .userInitiated)
    private let staging = FileManager.default.temporaryDirectory.appendingPathComponent("SFCBuilder-playlist-\(UUID().uuidString)")
    private var bankSongs: [URL: [URL]] = [:]

    func addObserver(_ observer: @escaping () -> Void) {
        observers.append(observer)
    }

    /// Adds .spc files, folders and .ssb banks without checking ROM space.
    @discardableResult
    func add(_ urls: [URL]) -> AddResult {
        var result = AddResult()
        let staged = stage(urls, result: &result)
        songs += staged
        result.added = staged.count
        if result.added > 0 { notifyObservers() }
        return result
    }

    /// Decodes new .ssb banks off the main thread, then adds the songs that fit `fits`.
    /// Pass nil for `fits` to add every song.
    func addAsynchronously(_ urls: [URL], fits: FitTest?, completion: @escaping (AddResult) -> Void) {
        let banks = urls.filter { SPCFiles.isBank($0) && bankSongs[$0] == nil }
        let staging = self.staging
        DispatchQueue.global(qos: .userInitiated).async {
            var decoded: [URL: [URL]] = [:]
            var errors: [String] = []
            for url in banks {
                do {
                    decoded[url] = try SSBBank.load(from: url).writeSongFiles(
                        to: staging.appendingPathComponent(UUID().uuidString)
                    )
                } catch {
                    decoded[url] = []
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                self.bankSongs.merge(decoded) { current, _ in current }
                var result = AddResult()
                result.errors = errors
                let staged = self.stage(urls, result: &result)
                self.commit(staged, result: result, fits: fits, completion: completion)
            }
        }
    }

    /// Expands folders and banks, skips duplicates and unreadable files, and copies each song into staging.
    private func stage(_ urls: [URL], result: inout AddResult) -> [Song] {
        var expanded: [URL] = []
        for url in urls {
            if SPCFiles.isBank(url) {
                if bankSongs[url] == nil {
                    do {
                        bankSongs[url] = try SSBBank.load(from: url).writeSongFiles(
                            to: staging.appendingPathComponent(UUID().uuidString)
                        )
                    } catch {
                        bankSongs[url] = []
                        result.errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    }
                }
                expanded += bankSongs[url] ?? []
            } else {
                expanded += SPCFiles.expand([url])
            }
        }
        var known = Set(songs.map(\.source))
        var staged: [Song] = []
        for url in expanded {
            guard known.insert(url).inserted else {
                result.duplicates += 1
                continue
            }
            guard let info = SongInfoStore.shared.info(for: url) else {
                result.unreadable += 1
                continue
            }
            do {
                let folder = staging.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: copy)
                staged.append(Song(url: copy, info: info, source: url))
            } catch {
                result.errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return staged
    }

    /// Appends the longest prefix of `staged` that fits and rejects the rest.
    private func commit(_ staged: [Song], result: AddResult, fits: FitTest?,
                        completion: @escaping (AddResult) -> Void) {
        guard let fits, !staged.isEmpty else {
            songs += staged
            var final = result
            final.added = staged.count
            finish(final, completion)
            return
        }
        let base = songs
        fittingPrefix(base: base, candidates: staged, fits: fits) { outcome in
            guard self.songs.map(\.source) == base.map(\.source) else {
                self.commit(staged, result: result, fits: fits, completion: completion)
                return
            }
            var final = result
            switch outcome {
            case .success(let count):
                self.songs += staged.prefix(count)
                final.added = count
                final.rejected += staged.count - count
            case .failure(let error):
                final.rejected += staged.count
                final.errors.append(error.localizedDescription)
            }
            self.finish(final, completion)
        }
    }

    private func finish(_ result: AddResult, _ completion: (AddResult) -> Void) {
        if result.added > 0 { notifyObservers() }
        completion(result)
    }

    /// Runs the fit probes on a serial worker. `completion` runs on the main thread.
    private func fittingPrefix(base: [Song], candidates: [Song], fits: @escaping FitTest,
                               completion: @escaping (Result<Int, Error>) -> Void) {
        worker.async {
            do {
                let count = try Playlist.largestFittingPrefix(of: candidates.count) { count in
                    try fits(Array(base + candidates.prefix(count)))
                }
                DispatchQueue.main.async { completion(.success(count)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// Binary search for the largest count that fits. Assumes a shorter prefix never needs more space.
    static func largestFittingPrefix(of count: Int, fits: (Int) throws -> Bool) rethrows -> Int {
        if try fits(count) { return count }
        var low = 0
        var high = count
        while high - low > 1 {
            let middle = (low + high) / 2
            if try fits(middle) { low = middle } else { high = middle }
        }
        return low
    }

    /// Reports how many songs from the start of the list fit a ROM built with `fits`.
    func fittingCount(fits: @escaping FitTest, completion: @escaping (Result<Int, Error>) -> Void) {
        let snapshot = songs
        fittingPrefix(base: [], candidates: snapshot, fits: fits) { outcome in
            guard self.songs.map(\.source) == snapshot.map(\.source) else {
                self.fittingCount(fits: fits, completion: completion)
                return
            }
            completion(outcome)
        }
    }

    func remove(at indexes: IndexSet) {
        guard !indexes.isEmpty else { return }
        for index in indexes.reversed() {
            songs.remove(at: index)
        }
        notifyObservers()
    }

    func clear() {
        guard !songs.isEmpty else { return }
        songs.removeAll()
        notifyObservers()
    }

    /// Drops songs after the first `count`.
    func keepFirst(_ count: Int) {
        guard songs.count > count else { return }
        songs.removeSubrange(count...)
        notifyObservers()
    }

    private func notifyObservers() {
        observers.forEach { $0() }
    }

    func tearDown() {
        guard FileManager.default.fileExists(atPath: staging.path) else { return }
        do { try FileManager.default.removeItem(at: staging) }
        catch { NSLog("Could not clean playlist staging: %@", error.localizedDescription) }
    }
}

enum Format {
    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }
    static func clock(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%ld:%02ld", whole / 60, whole % 60)
    }

    static func fileSize(of url: URL) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return "unknown" }
        return ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)
    }
}
