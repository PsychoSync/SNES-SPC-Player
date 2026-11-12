import AppKit

/// Modal messages shared by the builder window and the song picker.
enum Alerts {
    /// Reports the result of adding songs: what did not fit, what could not be read, and what was already listed.
    /// Silent when every song was added.
    static func reportAdd(_ result: Playlist.AddResult, in window: NSWindow?) {
        let found = result.added + result.rejected + result.unreadable + result.duplicates
        if found == 0 && result.errors.isEmpty {
            showError(title: "No SPC files found", message: "Drop .spc or .ssb files, or folders that contain SPCs.", in: window)
            return
        }
        guard result.rejected > 0 || result.unreadable > 0 || result.duplicates > 0 || !result.errors.isEmpty else { return }

        var lines: [String] = []
        let title: String
        if result.rejected > 0 {
            title = result.added == 0
                ? "The ROM is full"
                : "The first \(plural(result.added, "song")) \(verb(result.added)) added"
            lines.append("\(plural(result.rejected, "song")) \(verb(result.rejected)) rejected because there is no space left in the ROM.")
        } else {
            title = "Some files were not added"
        }
        if result.unreadable > 0 {
            lines.append("\(plural(result.unreadable, "file")) \(verb(result.unreadable)) not readable as SPC files and skipped.")
        }
        if result.duplicates > 0 {
            lines.append("\(plural(result.duplicates, "song")) \(verb(result.duplicates)) already in the list and skipped.")
        }
        lines += result.errors

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: "OK")
        present(alert, in: window) { _ in }
    }

    /// Asks before songs are removed to switch to a smaller ROM. Calls back with true when the user confirms.
    static func confirmRemoval(excess: Int, typeName: String, fitting: Int, in window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(typeName) cannot hold every song"
        alert.informativeText = "Only the first \(plural(fitting, "song")) fit. The last \(plural(excess, "song")) will be removed."
        alert.addButton(withTitle: "Remove Songs")
        alert.addButton(withTitle: "Cancel")
        present(alert, in: window) { completion($0 == .alertFirstButtonReturn) }
    }

    /// Per-game packaging ignores ROM space. Asks whether to build with the songs that fit.
    static func confirmPartialBuild(fitting: Int, total: Int, in window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "There are too many files"
        alert.informativeText = "Build a ROM with the first \(fitting) of \(total) songs that fit? The .ssb files are saved either way."
        alert.addButton(withTitle: "Build")
        alert.addButton(withTitle: "Cancel")
        present(alert, in: window) { completion($0 == .alertFirstButtonReturn) }
    }

    /// Asks before the whole song list is cleared. Calls back with true when the user confirms.
    static func confirmClear(in window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Are you sure?"
        alert.informativeText = "All songs will be removed from the list."
        alert.addButton(withTitle: "Yes")
        alert.addButton(withTitle: "Cancel")
        present(alert, in: window) { completion($0 == .alertFirstButtonReturn) }
    }

    /// Reports a finished build. Calls back with true when the user asks to show the file in Finder.
    static func showBuilt(at url: URL, songCount: Int, typeName: String, in window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Built \(url.lastPathComponent)"
        alert.informativeText = "\(typeName) with \(plural(songCount, "song"))."
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "OK")
        present(alert, in: window) { completion($0 == .alertFirstButtonReturn) }
    }

    static func showError(title: String, message: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        present(alert, in: window) { _ in }
    }

    private static func present(_ alert: NSAlert, in window: NSWindow?, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    private static func plural(_ count: Int, _ word: String) -> String {
        "\(count) \(word)\(count == 1 ? "" : "s")"
    }

    private static func verb(_ count: Int) -> String {
        count == 1 ? "was" : "were"
    }
}
