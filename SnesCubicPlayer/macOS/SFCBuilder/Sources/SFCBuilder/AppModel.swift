import Foundation

/// ROM layouts supported by build_rom.py. Space is checked against the built ROM, not a song count.
enum RomType {
    case hirom
    case exhirom

    var name: String { self == .hirom ? "HiROM" : "ExHiROM" }
    var megabytes: Int { self == .hirom ? 4 : 8 }
}

/// Block codecs accepted by build_rom.py --codec. "none" stores every block raw: the largest ROM, but a song
/// loads without decoding. "auto" picks the smallest encoding for each block.
struct CompressionSettings: Equatable {
    static let codecs = ["none", "auto", "lzss", "exomizer"]

    var enabled = false
    var codec = "lzss"
    var share = true
    var keepTags = true

    /// The codec build_rom.py receives: "none" while compression is off.
    var romCodec: String { enabled ? codec : "none" }
}

/// Settings and the song list shared by the main window and the song picker.
final class AppModel {
    let playlist = Playlist()
    private(set) var romType: RomType = .hirom
    /// The 512x224 player's 8x8 font: the user's replacement if it still exists, otherwise the built-in copy.
    var activeOCPFont: URL? {
        if let ocpFont, FileManager.default.fileExists(atPath: ocpFont.path) { return ocpFont }
        return ROMBuilder.bundledOCPFont()
    }
    /// The font chosen in Settings. Nil uses the built-in copy.
    var ocpFont: URL? {
        didSet { Self.store(ocpFont, forKey: Keys.ocpFont) }
    }
    /// Packages songs as one .ssb per game instead of limiting them to ROM space.
    var packageByGame = false
    /// When on, the compression settings are restored at launch. When off, they start at their defaults.
    var alwaysUseSettings: Bool {
        didSet {
            UserDefaults.standard.set(alwaysUseSettings, forKey: Keys.alwaysUse)
            if alwaysUseSettings { saveCompression() }
        }
    }
    var defaultSPCFolder: URL? {
        didSet { Self.store(defaultSPCFolder, forKey: Keys.spcFolder) }
    }
    var saveFolder: URL? {
        didSet { Self.store(saveFolder, forKey: Keys.saveFolder) }
    }
    var compression = CompressionSettings() {
        didSet {
            saveCompression()
            onOptionsChanged?()
        }
    }
    var onOptionsChanged: (() -> Void)?

    private enum Keys {
        static let alwaysUse = "settings.alwaysUse"
        static let spcFolder = "settings.spcFolder"
        static let saveFolder = "settings.saveFolder"
        static let enabled = "compression.enabled"
        static let codec = "compression.codec"
        static let share = "compression.share"
        static let keepTags = "compression.keepTags"
        static let ocpFont = "settings.ocpFont"
    }

    init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [Keys.share: true, Keys.keepTags: true])
        alwaysUseSettings = defaults.bool(forKey: Keys.alwaysUse)
        defaultSPCFolder = Self.url(forKey: Keys.spcFolder)
        saveFolder = Self.url(forKey: Keys.saveFolder)
        ocpFont = Self.url(forKey: Keys.ocpFont)
        if alwaysUseSettings {
            let savedCodec = defaults.string(forKey: Keys.codec) ?? "lzss"
            compression = CompressionSettings(
                enabled: defaults.bool(forKey: Keys.enabled),
                codec: ["auto", "lzss", "exomizer"].contains(savedCodec) ? savedCodec : "lzss",
                share: defaults.bool(forKey: Keys.share),
                keepTags: defaults.bool(forKey: Keys.keepTags)
            )
        }
    }

    private func saveCompression() {
        let defaults = UserDefaults.standard
        defaults.set(compression.enabled, forKey: Keys.enabled)
        defaults.set(compression.codec, forKey: Keys.codec)
        defaults.set(compression.share, forKey: Keys.share)
        defaults.set(compression.keepTags, forKey: Keys.keepTags)
    }

    private static func url(forKey key: String) -> URL? {
        UserDefaults.standard.string(forKey: key).map { URL(fileURLWithPath: $0) }
    }

    private static func store(_ url: URL?, forKey key: String) {
        UserDefaults.standard.set(url?.path, forKey: key)
    }

    func setRomType(_ type: RomType) {
        romType = type
        onOptionsChanged?()
    }

    /// The output file name, matching the name build_rom.py uses for the 512x224 player.
    var romFileName: String { "OCPExperimental_\(romType.name).sfc" }

    /// Whether the songs fit the ROM built with the current options.
    var romFitTest: Playlist.FitTest {
        let hirom = romType == .hirom
        let options = compression
        let font = activeOCPFont
        return { songs in
            try ROMBuilder.estimate(songs: songs, hirom: hirom, compression: options, font: font).fits
        }
    }

    /// Limits adding to ROM space. Nil in per-game packaging mode, where adding is not limited.
    var fitTest: Playlist.FitTest? {
        packageByGame ? nil : romFitTest
    }
}
