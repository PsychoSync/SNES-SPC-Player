import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One SPC file in a bank, with the ID666 text shown in the bank box.
struct Song: Identifiable {
    let url: URL
    let title: String
    let game: String
    let artist: String

    var id: URL { url }

    var fileName: String { url.lastPathComponent }

    /// Offsets match snes-spc-player/tools/inspect_spc.py.
    private static let signature = Data("SNES-SPC700 Sound File Data v0.30".utf8)

    init(url: URL) {
        self.url = url
        let fallback = url.deletingPathExtension().lastPathComponent
        guard let data = try? Data(contentsOf: url), data.count >= 0x100,
              data.prefix(Self.signature.count) == Self.signature, data[0x23] == 0x1A
        else {
            title = fallback
            game = ""
            artist = ""
            return
        }
        func text(_ start: Int, _ size: Int) -> String {
            let raw = Array(data[start..<start + size].prefix { $0 != 0 })
            let value = String(bytes: raw, encoding: .isoLatin1) ?? ""
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let songTitle = text(0x2E, 32)
        title = songTitle.isEmpty ? fallback : songTitle
        game = text(0x4E, 32)
        artist = text(0xB1, 32)
    }
}

/// A wallpaper file and its decoded preview.
struct Picture {
    /// The scaled PNG that the generator reads.
    let url: URL
    /// The original file, kept so the picture can be scaled again when the resolution changes.
    let source: URL
    let image: NSImage

    init?(url: URL, source: URL) {
        guard let image = NSImage(contentsOf: url) else { return nil }
        self.url = url
        self.source = source
        self.image = image
    }
}

/// Colors taken from the purple and gray North American Super Nintendo.
enum Skin {
    static let purple = Color(red: 0.42, green: 0.30, blue: 0.62)
    static let darkPurple = Color(red: 0.27, green: 0.20, blue: 0.42)
    static let gray = Color(red: 0.58, green: 0.57, blue: 0.61)
}

/// Window geometry. The window is sized to fit its content, so nothing scrolls.
enum Metrics {
    static let panelWidth: CGFloat = 1080
    static let panelPadding: CGFloat = 22
    /// Space above the content, so the traffic lights sit in the glass panel.
    static let trafficLightClearance: CGFloat = 40
    static let columnSpacing: CGFloat = 18
}

/// Rounded, pill-shaped button used throughout the window.
struct PillButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(prominent ? .white : Skin.darkPurple)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(Capsule().fill(prominent ? Skin.purple : Color.white.opacity(0.85)))
            .overlay(Capsule().stroke(Skin.darkPurple.opacity(0.5)))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

/// Holds the three song banks and runs the ROM generator on them.
final class BankStore: ObservableObject {
    /// Each bank box has this many rows, and the ROM's track list scrolls through them.
    static let maxBankSongs = 19
    /// An 8 MB ExHiROM holds 54 songs across all banks, after the 7 map banks.
    static let maxSongs = 54
    /// A 4 MB HiROM build is also made when the songs fit in it, after the map banks.
    static let hiromMaxSongs = 24
    /// Bank names are shown in the ROM's font, so only these characters are accepted.
    static let bankNameLimit = 18
    static let bankNameCharacters = Set(" %+-./0123456789:>ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    /// Mode 1 at 256 × 224 is the default for compatibility with scalers and CRTs.
    /// Mode 5 at 512 × 448 (interlaced) is the high-resolution option.
    @Published var lowResolution = true
    var wallpaperWidth: Int { lowResolution ? 256 : 512 }
    var wallpaperHeight: Int { lowResolution ? 224 : 448 }
    /// The snes-mode5-interlace project that contains the ROM generator.
    let projectDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("ATV1sm/snes-mode5-interlace", isDirectory: true)

    @Published var banks: [[Song]] = [[], [], []]
    @Published var bankNames = ["BANK 1", "BANK 2", "BANK 3"]
    @Published var backgrounds: [Picture?] = [nil, nil, nil]
    @Published var message = "Add SPC files to BANK 1, then Generate ROM."
    @Published var isBuilding = false

    var total: Int {
        banks.reduce(0) { $0 + $1.count }
    }

    static func sanitizedBankName(_ text: String) -> String {
        String(text.filter { bankNameCharacters.contains($0) }.prefix(bankNameLimit))
    }

    func displayName(for bank: Int) -> String {
        let trimmed = bankNames[bank].trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "BANK \(bank + 1)" : trimmed
    }

    /// Returns a PNG at the current wallpaper size for the picked file. Other sizes are scaled and cropped to fill it.
    private func wallpaperFile(from url: URL) -> URL? {
        guard let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data) else { return nil }
        if rep.pixelsWide == wallpaperWidth && rep.pixelsHigh == wallpaperHeight { return url }

        let width = CGFloat(wallpaperWidth)
        let height = CGFloat(wallpaperHeight)
        let scale = max(width / CGFloat(rep.pixelsWide), height / CGFloat(rep.pixelsHigh))
        let drawSize = NSSize(width: CGFloat(rep.pixelsWide) * scale, height: CGFloat(rep.pixelsHigh) * scale)
        let origin = NSPoint(x: (width - drawSize.width) / 2, y: (height - drawSize.height) / 2)

        guard let output = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: wallpaperWidth, pixelsHigh: wallpaperHeight,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        NSGraphicsContext.current?.imageInterpolation = .high
        rep.draw(in: NSRect(origin: origin, size: drawSize))
        NSGraphicsContext.restoreGraphicsState()

        guard let png = output.representation(using: .png, properties: [:]) else { return nil }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SPCPlayerROMbuilder", isDirectory: true)
        let destination = folder.appendingPathComponent(
            "\(url.deletingPathExtension().lastPathComponent)-\(wallpaperWidth)x\(wallpaperHeight).png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: destination)
            return destination
        } catch {
            return nil
        }
    }

    private func pickPicture(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = "Pictures are scaled and cropped to \(wallpaperWidth) × \(wallpaperHeight) pixels, and colors are reduced to 16 exact SNES colors."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    func chooseBackground(for bank: Int) {
        guard let url = pickPicture(title: "Select a background for \(displayName(for: bank))") else { return }
        setBackground(from: url, for: bank)
    }

    func setBackground(from url: URL, for bank: Int) {
        guard let fitted = wallpaperFile(from: url), let picture = Picture(url: fitted, source: url) else {
            message = "Could not read \(url.lastPathComponent) as an image."
            return
        }
        backgrounds[bank] = picture
        message = "\(displayName(for: bank)) background set to \(url.lastPathComponent)."
    }

    func removeBackground(for bank: Int) {
        backgrounds[bank] = nil
        message = "\(displayName(for: bank)) background removed."
    }

    /// Switches between 512 × 448 and 256 × 224, scaling loaded pictures again from their original files.
    func setLowResolution(_ low: Bool) {
        guard low != lowResolution else { return }
        lowResolution = low
        for bank in 0..<banks.count {
            if let picture = backgrounds[bank], let refitted = refit(picture) {
                backgrounds[bank] = refitted
            }
        }
        message = low
            ? "Resolution set to 256 × 224 (Mode 1). Backgrounds were scaled to fit."
            : "Resolution set to 512 × 448 (Mode 5). Backgrounds were scaled to fit."
    }

    private func refit(_ picture: Picture) -> Picture? {
        guard let fitted = wallpaperFile(from: picture.source) else { return nil }
        return Picture(url: fitted, source: picture.source)
    }

    func chooseSongs(for bank: Int) {
        let panel = NSOpenPanel()
        panel.title = "Select SPC files for \(displayName(for: bank))"
        panel.message = "Selected songs are added to the end of \(displayName(for: bank))."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "spc") ?? .data]
        guard panel.runModal() == .OK else { return }
        addSongs(panel.urls, to: bank)
    }

    /// Appends SPC files to a bank, skipping duplicates and anything past the bank's limit.
    func addSongs(_ urls: [URL], to bank: Int) {
        let sorted = urls
            .filter { $0.pathExtension.lowercased() == "spc" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var added = 0
        var duplicates = 0
        var overflow = 0
        var totalOverflow = 0
        for url in sorted {
            if banks[bank].contains(where: { $0.url == url }) {
                duplicates += 1
            } else if banks[bank].count >= Self.maxBankSongs {
                overflow += 1
            } else if total >= Self.maxSongs {
                totalOverflow += 1
            } else {
                banks[bank].append(Song(url: url))
                added += 1
            }
        }
        var parts = ["\(displayName(for: bank)): added \(added) song\(added == 1 ? "" : "s")."]
        if duplicates > 0 { parts.append("\(duplicates) already in the bank.") }
        if overflow > 0 { parts.append("The bank holds at most \(Self.maxBankSongs) songs.") }
        if totalOverflow > 0 { parts.append("The ROM holds at most \(Self.maxSongs) songs in total.") }
        message = parts.joined(separator: " ")
    }

    func removeSong(_ song: Song, from bank: Int) {
        banks[bank].removeAll { $0.id == song.id }
        message = "Removed \(song.title) from \(displayName(for: bank))."
    }

    private func manifest() -> [String: Any] {
        let wallpapers: [Any] = backgrounds.map { (picture: Picture?) -> Any in
            if let picture { return picture.url.path }
            return NSNull()
        }
        return [
            "banks": banks.map { $0.map { $0.url.path } },
            "names": (0..<3).map { displayName(for: $0) },
            "wallpapers": wallpapers,
        ]
    }

    /// Writes the ExHiROM ROM and, when the songs fit, a HiROM ROM next to it.
    /// The builds run one after the other because they share the generator's build folder.
    func generateROM() {
        guard !isBuilding else { return }
        guard !banks[0].isEmpty else {
            message = "BANK 1 needs at least one song."
            return
        }
        let script = projectDirectory.appendingPathComponent("tools/build_rom.py")
        guard FileManager.default.fileExists(atPath: script.path) else {
            message = "Generator not found at \(script.path). Expected snes-mode5-interlace in ~/ATV1sm."
            return
        }

        let save = NSSavePanel()
        save.title = "Save ROM"
        save.nameFieldStringValue = "spc-player.sfc"
        save.allowedContentTypes = [UTType(filenameExtension: "sfc") ?? .data]
        guard save.runModal() == .OK, let output = save.url else { return }

        let base = output.deletingPathExtension().lastPathComponent
        let folder = output.deletingLastPathComponent()
        var jobs: [(label: String, output: URL, hirom: Bool)] = [("ExHiROM", output, false)]
        var note = ""
        if total <= Self.hiromMaxSongs {
            jobs.append(("HiROM", folder.appendingPathComponent("\(base)-hirom.sfc"), true))
        } else {
            note = " HiROM skipped: it holds at most \(Self.hiromMaxSongs) songs."
        }

        let manifest = manifest()
        let directory = projectDirectory
        let resolution = lowResolution ? 224 : 448
        isBuilding = true
        message = "Building ROM..."

        DispatchQueue.global(qos: .userInitiated).async {
            var lines: [String] = []
            for job in jobs {
                let result = Self.runGenerator(
                    script: script, manifest: manifest, output: job.output, hirom: job.hirom,
                    resolution: resolution, directory: directory)
                lines.append("\(job.label): \(result.message)")
            }
            DispatchQueue.main.async {
                self.isBuilding = false
                self.message = lines.joined(separator: "  ") + note
            }
        }
    }

    private static func runGenerator(
        script: URL, manifest: [String: Any], output: URL, hirom: Bool, resolution: Int, directory: URL
    ) -> (success: Bool, message: String) {
        let manifestURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rombank-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: manifestURL) }

        do {
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted])
            try data.write(to: manifestURL)
        } catch {
            return (false, "Could not write manifest: \(error.localizedDescription)")
        }

        var arguments = [
            "python3", script.path, "--manifest", manifestURL.path, "--output", output.path,
            "--resolution", String(resolution),
        ]
        if hirom {
            arguments.append("--hirom")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/local/bin:/opt/homebrew/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (false, "Could not start python3: \(error.localizedDescription)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)
        let lastLine = lines.last ?? ""
        if process.terminationStatus == 0 {
            return (true, lastLine)
        }
        return (false, "Build failed: \(lastLine)")
    }
}

/// Makes the window background transparent so the glass skin shows the desktop behind it.
private final class ClearWindowView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.appearance = NSAppearance(named: .aqua)
        window.isOpaque = false
        window.backgroundColor = .clear
        DispatchQueue.main.async {
            guard let content = window.contentView, let hosting = content.subviews.first else { return }
            hosting.frame = content.bounds
            hosting.autoresizingMask = [.width, .height]
        }
    }
}

/// Drags the window when the top strip beside the traffic lights is pressed.
/// Needed because the window is no longer movable by its background.
private final class WindowDragNSView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowDragNSView() }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct WindowClearer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ClearWindowView() }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension View {
    /// Liquid Glass on macOS 26 and later, a material everywhere else.
    @ViewBuilder
    func skinPanel() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.tint(Skin.purple.opacity(0.25)), in: RoundedRectangle(cornerRadius: 24))
        } else {
            self
                .background(Skin.gray.opacity(0.25), in: RoundedRectangle(cornerRadius: 24))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
    }
}

struct ContentView: View {
    @ObservedObject var store: BankStore

    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: Metrics.columnSpacing) {
                ForEach(0..<3, id: \.self) { index in
                    BankColumn(store: store, index: index)
                }
            }

            bottomBar
        }
        .padding(.horizontal, Metrics.panelPadding)
        .padding(.top, Metrics.trafficLightClearance)
        .padding(.bottom, Metrics.panelPadding)
        .frame(width: Metrics.panelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) {
            ZStack(alignment: .topLeading) {
                WindowDragHandle()
                    .frame(height: Metrics.trafficLightClearance)
                Text("SPC Player ROMbuilder")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Skin.darkPurple)
                    .padding(.leading, 84)
                    .padding(.top, 7)
                    .allowsHitTesting(false)
            }
        }
        .skinPanel()
        .background(WindowClearer())
        .ignoresSafeArea()
        .fixedSize(horizontal: true, vertical: false)
        .preferredColorScheme(.light)
    }

    private var bottomBar: some View {
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(store.total) / \(BankStore.maxSongs) songs total")
                    .font(.headline)
                Text(store.message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                Toggle(isOn: Binding(
                    get: { store.lowResolution },
                    set: { store.setLowResolution($0) }
                )) {
                    Text("Low resolution 256 × 224 (Mode 1)")
                        .font(.caption)
                }
                .toggleStyle(.checkbox)
                .disabled(store.isBuilding)
                Text("Wallpaper specs: \(store.wallpaperWidth) × \(store.wallpaperHeight) pixels. Any picture is scaled to cover, centre-cropped, and reduced to 16 exact SNES colors.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 230, alignment: .leading)
            Spacer(minLength: 8)
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(0..<3, id: \.self) { index in
                    PreviewBox(
                        image: store.backgrounds[index]?.image,
                        caption: "BANK \(index + 1)",
                        onDropFiles: { urls in
                            if let url = urls.first { store.setBackground(from: url, for: index) }
                        },
                        onClear: { store.removeBackground(for: index) }
                    )
                }
            }
            .disabled(store.isBuilding)
            Button("Generate ROM") { store.generateROM() }
                .buttonStyle(PillButtonStyle(prominent: true))
                .fixedSize()
                .keyboardShortcut(.defaultAction)
                .disabled(store.isBuilding || store.banks[0].isEmpty)
        }
    }
}

/// A small preview of a background. It stays empty until a picture is chosen or dropped on it.
/// Hovering over a filled preview shows a circled X that removes the picture.
struct PreviewBox: View {
    static let width: CGFloat = 84
    static let height: CGFloat = 74

    let image: NSImage?
    let caption: String
    let onDropFiles: ([URL]) -> Void
    let onClear: () -> Void

    @State private var hovering = false
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.white.opacity(0.35))
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(4)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                }
                .frame(width: Self.width, height: Self.height)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(targeted ? Skin.purple : Skin.darkPurple.opacity(0.5), lineWidth: targeted ? 2 : 1)
                )
                .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
                    loadDroppedFiles(providers, completion: onDropFiles)
                    return !providers.isEmpty
                }

                if hovering && image != nil {
                    Button(action: onClear) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Skin.darkPurple)
                    }
                    .buttonStyle(.plain)
                    .help("Remove picture")
                    .padding(3)
                }
            }
            .onHover { hovering = $0 }

            Text(caption)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(Skin.darkPurple)
                .fixedSize()
        }
    }
}

struct BankColumn: View {
    @ObservedObject var store: BankStore
    let index: Int

    var body: some View {
        VStack(spacing: 6) {
            Text("customize bank name")
                .font(.caption2)
                .foregroundColor(Skin.darkPurple)
            TextField("BANK \(index + 1)", text: Binding(
                get: { store.bankNames[index] },
                set: { store.bankNames[index] = BankStore.sanitizedBankName($0) }
            ))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.85)))
            .overlay(Capsule().stroke(Skin.darkPurple.opacity(0.5)))
            .disabled(store.isBuilding)

            Text("\(store.banks[index].count) / \(BankStore.maxBankSongs) songs")
                .font(.caption)
                .foregroundColor(Skin.darkPurple)

            BankBox(store: store, index: index)

            Button("Choose Background") { store.chooseBackground(for: index) }
                .buttonStyle(PillButtonStyle())
                .disabled(store.isBuilding)
                .contextMenu {
                    if store.backgrounds[index] != nil {
                        Button("Remove Background") { store.removeBackground(for: index) }
                    }
                }
        }
        .frame(maxWidth: .infinity)
    }
}

/// The bank's text box: 19 striped rows and drag-and-drop.
struct BankBox: View {
    static let rowHeight: CGFloat = 18

    @ObservedObject var store: BankStore
    let index: Int
    @State private var targeted = false

    var body: some View {
        let songs = store.banks[index]

        ZStack {
            VStack(spacing: 0) {
                ForEach(0..<BankStore.maxBankSongs, id: \.self) { row in
                    let pale = row % 2 == 0
                    if row < songs.count {
                        SongRow(song: songs[row], pale: pale) {
                            store.removeSong(songs[row], from: index)
                        }
                    } else {
                        EmptyRow(pale: pale) {
                            store.chooseSongs(for: index)
                        }
                    }
                }
            }
            .disabled(store.isBuilding)

            if songs.isEmpty {
                Text("Click to add songs\nor drop SPC files here")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .padding(8)
                    .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundColor(Skin.darkPurple)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: CGFloat(BankStore.maxBankSongs) * Self.rowHeight)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(targeted ? Skin.purple : Skin.darkPurple.opacity(0.7), lineWidth: targeted ? 2 : 1)
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
            loadDroppedFiles(providers) { urls in store.addSongs(urls, to: index) }
            return !providers.isEmpty
        }
    }
}

/// Loads the file URLs carried by a drop and calls `completion` on the main queue.
func loadDroppedFiles(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
    let collector = URLCollector()
    let group = DispatchGroup()
    let identifier = UTType.fileURL.identifier
    for provider in providers where provider.hasItemConformingToTypeIdentifier(identifier) {
        group.enter()
        provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, _ in
            if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                collector.add(url)
            } else if let url = item as? URL {
                collector.add(url)
            }
            group.leave()
        }
    }
    group.notify(queue: .main) { completion(collector.urls) }
}

/// Collects dropped file URLs from background callbacks.
private final class URLCollector {
    private let lock = NSLock()
    private var items: [URL] = []

    func add(_ url: URL) {
        lock.lock()
        items.append(url)
        lock.unlock()
    }

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

/// Stripe colors for one row. Rows are pale and dark in turn, even when empty.
enum Stripe {
    static func fill(pale: Bool) -> Color {
        pale ? Color.white.opacity(0.94) : Skin.darkPurple
    }

    static func ink(pale: Bool) -> Color {
        pale ? Color.black.opacity(0.85) : Color.white
    }
}

struct EmptyRow: View {
    let pale: Bool
    let onAdd: () -> Void

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Stripe.fill(pale: pale))
            .frame(height: BankBox.rowHeight - 2)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .contentShape(Rectangle())
            .onTapGesture(perform: onAdd)
    }
}

/// One song: ID666 title and artist/game, filename on the right. A remove button appears on hover.
struct SongRow: View {
    let song: Song
    let pale: Bool
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(song.title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .layoutPriority(1)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10))
                    .opacity(0.75)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(song.fileName)
                .font(.system(size: 8))
                .opacity(0.7)
                .lineLimit(1)
                .truncationMode(.middle)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .help("Remove from bank")
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
        }
        .foregroundColor(Stripe.ink(pale: pale))
        .padding(.horizontal, 6)
        .frame(height: BankBox.rowHeight - 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(Stripe.fill(pale: pale))
        )
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(fullTags)
    }

    private var detail: String {
        [song.artist, song.game].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private var fullTags: String {
        [song.title, song.artist, song.game, song.fileName].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

@main
struct ROMBankBuilderApp: App {
    @StateObject private var store = BankStore()

    var body: some Scene {
        WindowGroup("SPC Player ROMbuilder") {
            ContentView(store: store)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}
