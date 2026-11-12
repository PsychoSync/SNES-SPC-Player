import AppKit
import UniformTypeIdentifiers

/// The "SNES SPC Player Builder" window: ROM options, the song list, and the build bar.
final class MainWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static let fixedWidth: CGFloat = 560

    private let model: AppModel
    private let picker: SongPickerController

    private let hiromCheck = NSButton(checkboxWithTitle: "HiROM", target: nil, action: nil)
    private let exhiromCheck = NSButton(checkboxWithTitle: "ExHiROM", target: nil, action: nil)
    private let playerCheck = NSButton(checkboxWithTitle: "Experimental 512×224 player", target: nil, action: nil)
    private let hiResCheck = NSButton(checkboxWithTitle: "Hi-res", target: nil, action: nil)
    private let compressionCheck = NSButton(checkboxWithTitle: "Use compression", target: nil, action: nil)
    private let packageCheck = NSButton(checkboxWithTitle: "Package all songs from same game in individual .ssb files", target: nil, action: nil)
    private let countLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "Drag .spc files here")
    private let table = BrowserTableView(frame: .zero)
    private let buildButton = NSButton(title: "Build .SFC", target: nil, action: nil)
    private var isBuilding = false
    private let showSettings: () -> Void
    private var storageReport: ROMBuilder.StorageReport?
    private var estimateToken = UUID()
    private let estimateQueue = DispatchQueue(label: "SFCBuilder.storage")
    private var pendingEstimate: DispatchWorkItem?
    private let reportButton = NSButton(title: "Analysis…", target: nil, action: nil)

    init(model: AppModel, picker: SongPickerController, showSettings: @escaping () -> Void) {
        self.model = model
        self.picker = picker
        self.showSettings = showSettings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.fixedWidth, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = "SNES SPC Player Builder"
        window.contentMinSize = NSSize(width: Self.fixedWidth, height: 460)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self

        buildContent(in: window)
        model.playlist.addObserver { [weak self] in self?.refresh() }
        model.onOptionsChanged = { [weak self] in self?.syncOptions(); self?.refresh() }
        syncOptions()
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Layout

    private func buildContent(in window: NSWindow) {
        let root = DropView(frame: .zero)
        root.onDrop = { [weak self] urls in self?.addSongs(urls) }
        window.contentView = root

        for checkbox in [hiromCheck, exhiromCheck, playerCheck, compressionCheck, packageCheck] {
            checkbox.target = self
            checkbox.action = #selector(optionChanged(_:))
        }
        // SnesCubicPlayer has no 448-line mode yet, so this option cannot be selected.
        hiResCheck.isEnabled = false

        let optionsGrid = NSGridView(views: [
            [hiromCheck, caption("4 MB. Most compatible with flash carts.")],
            [exhiromCheck, caption("8 MB. Less compatible with some flash carts.")],
            [playerCheck, caption("512×224 screen with OpenCubicPlayer's font. Needs the font in Settings. HiROM only.")],
            [hiResCheck, caption("Not available yet. SnesCubicPlayer has no 448-line mode.")],
            [compressionCheck, caption("Choose the block codec in Settings: none, auto, LZSS or Exomizer.")]
        ])
        optionsGrid.rowSpacing = 8
        optionsGrid.columnSpacing = 12
        optionsGrid.rowAlignment = .firstBaseline
        optionsGrid.column(at: 0).xPlacement = .leading

        let optionsContent = NSView()
        optionsGrid.translatesAutoresizingMaskIntoConstraints = false
        optionsContent.addSubview(optionsGrid)
        NSLayoutConstraint.activate([
            optionsGrid.leadingAnchor.constraint(equalTo: optionsContent.leadingAnchor, constant: 10),
            optionsGrid.trailingAnchor.constraint(equalTo: optionsContent.trailingAnchor, constant: -10),
            optionsGrid.topAnchor.constraint(equalTo: optionsContent.topAnchor, constant: 8),
            optionsGrid.bottomAnchor.constraint(equalTo: optionsContent.bottomAnchor, constant: -10)
        ])
        let optionsBox = NSBox()
        optionsBox.title = "ROM options"
        optionsBox.contentView = optionsContent

        let heading = NSTextField(labelWithString: "Songs in ROM")
        heading.font = .boldSystemFont(ofSize: 13)
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        reportButton.target = self
        reportButton.action = #selector(showAnalysis)
        let header = NSStackView(views: [heading, Cells.spacer(), countLabel, reportButton])
        header.orientation = .horizontal
        header.alignment = .centerY

        table.addColumn("number", title: "#", width: 40)
        table.addColumn("title", title: "Title", width: 220, flexible: true)
        table.addColumn("artist", title: "Artist", width: 160, flexible: true)
        table.addColumn("length", title: "Length", width: 70)
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.onDeleteKey = { [weak self] in self?.removeSelected() }
        table.onDropURLs = { [weak self] urls in self?.addSongs(urls) }

        emptyLabel.font = .systemFont(ofSize: 14)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let tableArea = NSView()
        tableArea.setContentHuggingPriority(.defaultLow, for: .vertical)
        let scroll = Cells.scrollView(for: table)
        tableArea.addSubview(scroll)
        scroll.pin(to: tableArea)
        tableArea.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: tableArea.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableArea.centerYAnchor)
        ])

        let dragLabel = NSTextField(labelWithString: "Drag n' drop or")
        dragLabel.textColor = .secondaryLabelColor
        let selectButton = NSButton(title: "Select songs", target: self, action: #selector(showPicker))
        selectButton.bezelStyle = .rounded
        let clearButton = NSButton(title: "Clear List", target: self, action: #selector(clearTapped))
        clearButton.bezelStyle = .rounded
        buildButton.bezelStyle = .rounded
        buildButton.target = self
        buildButton.action = #selector(buildTapped)
        buildButton.keyEquivalent = "\r"
        let bottom = NSStackView(views: [dragLabel, selectButton, clearButton, Cells.spacer(), buildButton])
        bottom.orientation = .horizontal
        bottom.alignment = .centerY
        bottom.spacing = 8

        // The options box runs edge to edge; the rest of the window keeps its 16 pt margins.
        let stack = NSStackView(views: [header, tableArea, packageCheck, bottom])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)
        optionsBox.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(optionsBox)
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            optionsBox.topAnchor.constraint(equalTo: root.topAnchor),
            optionsBox.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            optionsBox.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: optionsBox.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    /// Only the height may change: the width stays at the design size.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let width = sender.frame.width
        return NSSize(width: width, height: frameSize.height)
    }

    private func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return label
    }

    // MARK: - State

    private func syncOptions() {
        hiromCheck.state = model.romType == .hirom ? .on : .off
        exhiromCheck.state = model.romType == .exhirom ? .on : .off
        exhiromCheck.isEnabled = model.player == .standard
        playerCheck.state = model.player == .experimental ? .on : .off
        compressionCheck.state = model.compression.enabled ? .on : .off
        packageCheck.state = model.packageByGame ? .on : .off
    }

    private func refresh() {
        table.reloadData()
        storageReport = nil
        estimateToken = UUID()
        let token = estimateToken
        pendingEstimate?.cancel()
        reportButton.isEnabled = false
        let songs = model.playlist.songs
        // build_rom.py needs at least one input, so an empty list is not analysed.
        countLabel.stringValue = songs.isEmpty ? "" : "Analyzing storage…"
        let hirom = model.romType == .hirom
        let compression = model.compression
        let player = model.player
        let font = model.ocpFont
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.estimateToken == token, !songs.isEmpty else { return }
            self.estimateQueue.async { [weak self] in
                let result = Result {
                    try ROMBuilder.estimate(songs: songs, hirom: hirom, compression: compression,
                                            player: player, ocpFont: font)
                }
                DispatchQueue.main.async {
                    guard let self, self.estimateToken == token else { return }
                    switch result {
                    case .success(let report):
                        self.storageReport = report
                        let free = report.romBytesFree ?? 0
                        let capacity = report.romBytesCapacity ?? 0
                        let used = report.romBytesUsed ?? 0
                        self.countLabel.stringValue = report.fits
                            ? "\(Format.bytes(free)) free"
                            : "\(report.songsRejected ?? 0) songs over capacity"
                        self.countLabel.toolTip = "\(Format.bytes(used)) used of \(Format.bytes(capacity)) ROM space."
                        self.reportButton.isEnabled = true
                    case .failure(let error):
                        self.countLabel.stringValue = "Storage check failed"
                        self.countLabel.toolTip = error.localizedDescription
                        Alerts.showError(title: "Storage analysis failed", message: error.localizedDescription, in: self.window)
                    }
                    self.updateBuildButton()
                }
            }
        }
        pendingEstimate = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        emptyLabel.isHidden = !model.playlist.songs.isEmpty
        updateBuildButton()
    }

    private func updateBuildButton() {
        buildButton.title = isBuilding ? "Building…" : "Build .SFC"
        let fitsROM = storageReport?.fits ?? false
        buildButton.isEnabled = !isBuilding && !model.playlist.songs.isEmpty
            && storageReport != nil && (model.packageByGame || fitsROM)
    }

    // MARK: - Actions

    @objc private func optionChanged(_ sender: NSButton) {
        if sender === packageCheck {
            let previous = model.packageByGame
            model.packageByGame = packageCheck.state == .on
            if model.packageByGame {
                refresh()
            } else {
                fitAfterOptionChange(revert: { [weak self] in self?.model.packageByGame = previous })
            }
        } else if sender === hiromCheck || sender === exhiromCheck {
            let previous = model.romType
            model.setRomType(sender === exhiromCheck ? .exhirom : .hirom)
            fitAfterOptionChange(revert: { [weak self] in self?.model.setRomType(previous) })
        } else if sender === playerCheck {
            let previousPlayer = model.player
            let previousType = model.romType
            model.setPlayer(playerCheck.state == .on ? .experimental : .standard)
            // The experimental player needs the font, so open Settings where it is chosen.
            if model.player == .experimental, model.ocpFont == nil { showSettings() }
            fitAfterOptionChange(revert: { [weak self] in
                self?.model.setPlayer(previousPlayer)
                self?.model.setRomType(previousType)
            })
        } else if sender === compressionCheck {
            let previous = model.compression
            var settings = model.compression
            settings.enabled = compressionCheck.state == .on
            model.compression = settings
            if settings.enabled { showSettings() }
            fitAfterOptionChange(revert: { [weak self] in self?.model.compression = previous })
        }
        syncOptions()
    }

    /// An option change can make the songs too large. Measures how many fit and asks before removing the rest.
    private func fitAfterOptionChange(revert: @escaping () -> Void) {
        guard !model.playlist.songs.isEmpty, let fits = model.fitTest else {
            refresh()
            return
        }
        let total = model.playlist.songs.count
        model.playlist.fittingCount(fits: fits) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                revert()
                Alerts.showError(title: "Storage analysis failed", message: error.localizedDescription, in: self.window)
            case .success(let count) where count >= total:
                break
            case .success(let count):
                Alerts.confirmRemoval(excess: total - count, typeName: self.model.romType.name, fitting: count, in: self.window) { confirmed in
                    if confirmed {
                        self.model.playlist.keepFirst(count)
                    } else {
                        revert()
                    }
                }
            }
            self.syncOptions()
            self.refresh()
        }
    }

    /// File > Open: asks for songs or banks and adds them to the list like a drop.
    func openFiles() {
        guard let sheetWindow = window else { return }
        let panel = NSOpenPanel()
        panel.title = "Open"
        panel.message = "Choose .spc or .ssb files, or folders that contain them."
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "spc") ?? .data, UTType(filenameExtension: "ssb") ?? .data]
        panel.directoryURL = model.defaultSPCFolder
        panel.beginSheetModal(for: sheetWindow) { [weak self] response in
            guard response == .OK else { return }
            self?.addSongs(panel.urls)
        }
    }

    private func addSongs(_ urls: [URL]) {
        model.playlist.addAsynchronously(urls, fits: model.fitTest) { [weak self] result in
            guard let self else { return }
            Alerts.reportAdd(result, in: self.window)
        }
    }

    private func removeSelected() {
        model.playlist.remove(at: table.selectedRowIndexes)
    }

    @objc private func showPicker() {
        picker.showWindow(nil)
    }

    @objc private func clearTapped() {
        guard !model.playlist.songs.isEmpty else { return }
        Alerts.confirmClear(in: window) { [weak self] confirmed in
            guard confirmed else { return }
            self?.model.playlist.clear()
        }
    }

    @objc private func buildTapped() {
        let songs = model.playlist.songs
        guard !songs.isEmpty else { return }
        if model.player == .experimental, model.ocpFont == nil {
            Alerts.showError(title: "Font needed",
                             message: "The experimental player needs OpenCubicPlayer's font8x8.inc.c. Choose it under Settings > Experimental player.",
                             in: window)
            return
        }
        if model.packageByGame {
            buildWithGamePackages(songs)
        } else {
            buildROM(songs)
        }
    }

    private var romFileName: String {
        model.player.romFileName(for: model.romType)
    }

    /// Builds the ROM straight from the list, which already fits the chosen ROM.
    private func buildROM(_ songs: [Song]) {
        guard let sheetWindow = window else { return }
        let fileName = romFileName
        if let folder = model.saveFolder, FileManager.default.fileExists(atPath: folder.path) {
            startBuild(songs: songs, output: GamePackager.uniqueURL(for: fileName, in: folder))
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "sfc") ?? .data]
        panel.nameFieldStringValue = fileName
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: sheetWindow) { [weak self] response in
            guard response == .OK, let output = panel.url else { return }
            self?.startBuild(songs: songs, output: output)
        }
    }

    /// Writes one .ssb per game for the whole list, then builds a ROM from the songs that fit.
    private func buildWithGamePackages(_ songs: [Song]) {
        chooseOutputFolder { [weak self] folder in
            guard let self else { return }
            self.isBuilding = true
            self.updateBuildButton()
            let compression = self.model.compression
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { try GamePackager.write(songs, to: folder, compression: compression) }
                DispatchQueue.main.async {
                    self?.finishPackaging(result, folder: folder)
                }
            }
        }
    }

    private func finishPackaging(_ result: Result<GamePackager.Output, Error>, folder: URL) {
        switch result {
        case .failure(let error):
            isBuilding = false
            updateBuildButton()
            Alerts.showError(title: "The .ssb files could not be written", message: error.localizedDescription, in: window)
        case .success(let output):
            if !output.failures.isEmpty {
                Alerts.showError(title: "Some songs were not packaged",
                                 message: output.failures.joined(separator: "\n"), in: window)
            }
            let songs = model.playlist.songs
            model.playlist.fittingCount(fits: model.romFitTest) { [weak self] result in
                guard let self else { return }
                switch result {
                case .failure(let error):
                    self.isBuilding = false
                    self.updateBuildButton()
                    Alerts.showError(title: "Storage analysis failed", message: error.localizedDescription, in: self.window)
                case .success(let count) where count == 0:
                    self.isBuilding = false
                    self.updateBuildButton()
                    Alerts.showError(title: "No ROM was built",
                                     message: "None of the songs fit in a \(self.model.romType.name) ROM. The .ssb files were saved to \(folder.lastPathComponent).",
                                     in: self.window)
                case .success(let count) where count < songs.count:
                    Alerts.confirmPartialBuild(fitting: count, total: songs.count, in: self.window) { confirmed in
                        guard confirmed else {
                            self.isBuilding = false
                            self.updateBuildButton()
                            return
                        }
                        let output = GamePackager.uniqueURL(for: self.romFileName, in: folder)
                        self.startBuild(songs: Array(songs.prefix(count)), output: output)
                    }
                case .success:
                    let output = GamePackager.uniqueURL(for: self.romFileName, in: folder)
                    self.startBuild(songs: songs, output: output)
                }
            }
        }
    }

    /// Uses the save folder when it is set and exists, otherwise asks for a folder.
    private func chooseOutputFolder(_ completion: @escaping (URL) -> Void) {
        if let folder = model.saveFolder, FileManager.default.fileExists(atPath: folder.path) {
            completion(folder)
            return
        }
        guard let sheetWindow = window else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a folder"
        panel.message = "The .ssb files and the ROM will be saved here."
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: sheetWindow) { response in
            guard response == .OK, let folder = panel.url else { return }
            completion(folder)
        }
    }

    private func startBuild(songs: [Song], output: URL) {
        let hirom = model.romType == .hirom
        let compression = model.compression
        let player = model.player
        let font = model.ocpFont
        let typeName = model.romType.name
        isBuilding = true
        updateBuildButton()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                try ROMBuilder.build(songs: songs, hirom: hirom, output: output, compression: compression,
                                     player: player, ocpFont: font)
            }
            DispatchQueue.main.async {
                self?.finishBuild(result, songCount: songs.count, typeName: typeName, output: output)
            }

        }
    }

    @objc private func showAnalysis() {
        guard let report = storageReport else { return }
        let alert = NSAlert()
        alert.messageText = "Pre-build analysis"
        alert.informativeText = report.description
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func finishBuild(_ result: Result<Void, Error>, songCount: Int, typeName: String, output: URL) {
        isBuilding = false
        updateBuildButton()
        switch result {
        case .success:
            Alerts.showBuilt(at: output, songCount: songCount, typeName: typeName, in: window) { showInFinder in
                if showInFinder {
                    NSWorkspace.shared.activateFileViewerSelecting([output])
                }
            }
        case .failure(let error):
            Alerts.showError(title: "The ROM could not be built", message: error.localizedDescription, in: window)
        }
    }

    // MARK: - Song table

    func numberOfRows(in tableView: NSTableView) -> Int {
        model.playlist.songs.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let columnID = tableColumn?.identifier.rawValue else { return nil }
        let song = model.playlist.songs[row]
        switch columnID {
        case "number":
            return Cells.text("\(row + 1)", in: tableView, id: "main.number", alignment: .right)
        case "title":
            let title = song.info.title.isEmpty ? song.url.lastPathComponent : song.info.title
            return Cells.text(title, in: tableView, id: "main.title")
        case "artist":
            return Cells.text(song.info.artist, in: tableView, id: "main.artist")
        default:
            return Cells.text(song.info.lengthText, in: tableView, id: "main.length", alignment: .right)
        }
    }
}
