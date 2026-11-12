import AppKit

/// The "Select songs" window: an FTP-style browser for .spc files, the songs in the ROM, and a tape-deck player.
final class SongPickerController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// An .ssb bank that is open in the browser. Its songs are temporary .spc files under `root`.
    private struct ActiveBank {
        let name: String
        let root: URL
        let songs: [URL]
    }

    private let model: AppModel
    private let player = SPCPlayer()

    private var folder: URL
    private var entries: [FileEntry] = []
    private var showTags = false
    private var queue: [URL] = []
    private var queueIndex = 0
    /// Shown under the song tags in Now Playing, such as an emulator error that stopped playback.
    private var playbackNotice: String?
    private var refreshTimer: Timer?
    private var activeBank: ActiveBank?
    /// Identifies the bank that is being decoded. Cleared when the bank is closed or the folder changes.
    private var bankLoadToken: UUID?

    private static var bankStagingRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SFCBuilder-banks", isDirectory: true)
    }

    private static let centerWidth: CGFloat = 240
    private static let nowPlayingHeight: CGFloat = 130
    /// Height of the header and footer rows in each browser pane. The tables sit between them.
    private static let paneRowHeight: CGFloat = 24
    private static let tableInset: CGFloat = paneRowHeight + 6

    private let nowPlayingText = NSTextView()
    private let pathLabel = NSTextField(labelWithString: "")
    private let upButton = NSButton(title: "Up", target: nil, action: nil)
    private let leftTable = BrowserTableView(frame: .zero)
    private let rightTable = BrowserTableView(frame: .zero)
    private let romCountLabel = NSTextField(labelWithString: "")
    private let vcr = VCRPanel()

    init(model: AppModel) {
        self.model = model
        self.folder = model.defaultSPCFolder ?? FileManager.default.homeDirectoryForCurrentUser
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = "Select songs"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 880, height: 440)
        window.center()
        super.init(window: window)
        window.delegate = self

        buildContent(in: window)
        model.playlist.addObserver { [weak self] in self?.reloadROMList() }
        player.onStateChange = { [weak self] in self?.updateTransport() }
        player.onTrackEnded = { [weak self] warning in
            guard let self else { return }
            if let warning {
                let name = self.player.current?.lastPathComponent ?? "This song"
                self.playbackNotice = "\(name) stopped with an emulator error: \(warning)"
                self.player.stop()
                return
            }
            self.play(queueIndex: self.queueIndex + 1)
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateLCD()
        }
        reloadBrowser()
        reloadROMList()
        updateTransport()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Layout

    private func buildContent(in window: NSWindow) {
        let leftPane = makeLeftPane()
        let center = makeCenterColumn()
        let rightPane = makeRightPane()
        let panes = NSView()
        for pane in [leftPane, center, rightPane] {
            pane.translatesAutoresizingMaskIntoConstraints = false
            panes.addSubview(pane)
        }
        let bottom = makeBottomRow()
        let root = NSView()
        window.contentView = root
        for view in [panes, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }

        let margin: CGFloat = 14
        NSLayoutConstraint.activate([
            panes.topAnchor.constraint(equalTo: root.topAnchor, constant: margin),
            panes.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            panes.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
            panes.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -12),
            bottom.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            bottom.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -margin),

            leftPane.leadingAnchor.constraint(equalTo: panes.leadingAnchor),
            leftPane.topAnchor.constraint(equalTo: panes.topAnchor),
            leftPane.bottomAnchor.constraint(equalTo: panes.bottomAnchor),
            rightPane.trailingAnchor.constraint(equalTo: panes.trailingAnchor),
            rightPane.topAnchor.constraint(equalTo: panes.topAnchor),
            rightPane.bottomAnchor.constraint(equalTo: panes.bottomAnchor),
            center.centerXAnchor.constraint(equalTo: panes.centerXAnchor),
            center.topAnchor.constraint(equalTo: panes.topAnchor),
            center.bottomAnchor.constraint(equalTo: panes.bottomAnchor),
            center.widthAnchor.constraint(equalToConstant: Self.centerWidth),
            leftPane.trailingAnchor.constraint(equalTo: center.leadingAnchor, constant: -12),
            rightPane.leadingAnchor.constraint(equalTo: center.trailingAnchor, constant: 12),
        ])
        let equalWidth = rightPane.widthAnchor.constraint(equalTo: leftPane.widthAnchor)
        equalWidth.priority = .defaultHigh
        equalWidth.isActive = true
    }

    private func makeBottomRow() -> NSView {
        let clearButton = NSButton(title: "Clear List", target: self, action: #selector(clearTapped))
        clearButton.bezelStyle = .rounded
        let doneButton = NSButton(title: "Done", target: self, action: #selector(doneTapped))
        doneButton.bezelStyle = .rounded
        doneButton.keyEquivalent = "\r"

        let row = NSView()
        for button in [clearButton, doneButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(button)
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 28),
            clearButton.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            clearButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            doneButton.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            doneButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    /// A header row, the table, and a footer row. Both panes use it, so their tables line up.
    private func makePane(header: NSView, table: NSView, footer: NSView) -> NSView {
        let pane = NSView()
        for view in [header, table, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: pane.topAnchor),
            header.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.paneRowHeight),
            table.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            table.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),
            footer.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: Self.paneRowHeight),
        ])
        return pane
    }


    private func makeLeftPane() -> NSView {
        upButton.target = self
        upButton.action = #selector(goUp)
        upButton.bezelStyle = .rounded
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.lineBreakMode = .byTruncatingHead
        let pathRow = NSStackView(views: [upButton, pathLabel])
        pathRow.orientation = .horizontal
        pathRow.alignment = .centerY
        pathRow.distribution = .fill
        pathRow.spacing = 8
        upButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        pathLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        leftTable.addColumn("name", title: "Name", width: 260, flexible: true)
        leftTable.dataSource = self
        leftTable.delegate = self
        leftTable.allowsMultipleSelection = true
        leftTable.usesAlternatingRowBackgroundColors = true
        leftTable.target = self
        leftTable.doubleAction = #selector(leftDoubleClicked)
        leftTable.tipProvider = { [weak self] row in self?.leftTip(for: row) }
        leftTable.setDraggingSourceOperationMask(.copy, forLocal: true)
        leftTable.setDraggingSourceOperationMask(.copy, forLocal: false)
        let leftScroll = Cells.scrollView(for: leftTable)
        leftScroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        let tagCheck = NSButton(checkboxWithTitle: "Show ID666 tags", target: self, action: #selector(tagModeChanged(_:)))
        tagCheck.state = showTags ? .on : .off

        let footer = NSView()
        tagCheck.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(tagCheck)
        NSLayoutConstraint.activate([
            tagCheck.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            tagCheck.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])
        return makePane(header: pathRow, table: leftScroll, footer: footer)
    }

    private func makeCenterColumn() -> NSView {
        let addButton = NSButton(title: "ADD TO ROM", target: self, action: #selector(addToROM))
        addButton.image = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)
        addButton.imagePosition = .imageTrailing
        addButton.bezelStyle = .rounded
        let removeButton = NSButton(title: "REMOVE", target: self, action: #selector(removeFromROM))
        removeButton.image = NSImage(systemSymbolName: "arrow.left", accessibilityDescription: nil)
        removeButton.imagePosition = .imageLeading
        removeButton.bezelStyle = .rounded

        vcr.onPrevious = { [weak self] in self?.previousTapped() }
        vcr.onStop = { [weak self] in self?.player.stop() }
        vcr.onPlayPause = { [weak self] in self?.playPauseTapped() }
        vcr.onNext = { [weak self] in self?.play(queueIndex: (self?.queueIndex ?? 0) + 1) }

        let nowBox = makeNowPlayingBox()
        let center = NSView()
        for view in [addButton, removeButton, nowBox, vcr] {
            view.translatesAutoresizingMaskIntoConstraints = false
            center.addSubview(view)
        }
        NSLayoutConstraint.activate([
            // ADD and REMOVE line up with the top of the browser tables; the media keys line up with their bottoms.
            addButton.topAnchor.constraint(equalTo: center.topAnchor, constant: Self.tableInset),
            addButton.centerXAnchor.constraint(equalTo: center.centerXAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 150),
            removeButton.topAnchor.constraint(equalTo: addButton.bottomAnchor, constant: 10),
            removeButton.centerXAnchor.constraint(equalTo: center.centerXAnchor),
            removeButton.widthAnchor.constraint(equalTo: addButton.widthAnchor),
            nowBox.centerYAnchor.constraint(equalTo: center.centerYAnchor),
            nowBox.leadingAnchor.constraint(equalTo: center.leadingAnchor),
            nowBox.trailingAnchor.constraint(equalTo: center.trailingAnchor),
            vcr.leadingAnchor.constraint(equalTo: center.leadingAnchor),
            vcr.trailingAnchor.constraint(equalTo: center.trailingAnchor),
            vcr.bottomAnchor.constraint(equalTo: center.bottomAnchor, constant: -Self.tableInset),
        ])
        return center
    }

    /// A fixed-size box: the tag text scrolls inside it, so long tags never change the layout.
    private func makeNowPlayingBox() -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        box.layer?.cornerRadius = 8

        let heading = NSTextField(labelWithString: "Now Playing:")
        heading.font = .boldSystemFont(ofSize: 12)

        nowPlayingText.isEditable = false
        nowPlayingText.isSelectable = true
        nowPlayingText.drawsBackground = false
        nowPlayingText.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        nowPlayingText.textContainerInset = NSSize(width: 2, height: 2)
        nowPlayingText.isVerticallyResizable = true
        nowPlayingText.isHorizontallyResizable = false
        nowPlayingText.autoresizingMask = [.width]
        nowPlayingText.textContainer?.widthTracksTextView = true
        nowPlayingText.string = "Nothing playing"
        let nowScroll = NSScrollView()
        nowScroll.documentView = nowPlayingText
        nowScroll.hasVerticalScroller = true
        nowScroll.drawsBackground = false
        nowScroll.borderType = .noBorder
        nowScroll.translatesAutoresizingMaskIntoConstraints = false

        heading.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(heading)
        box.addSubview(nowScroll)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: Self.nowPlayingHeight),
            heading.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            heading.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -10),
            nowScroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 4),
            nowScroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            nowScroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
            nowScroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6)
        ])
        return box
    }

    private func makeRightPane() -> NSView {
        let heading = NSTextField(labelWithString: "In ROM")
        heading.font = .boldSystemFont(ofSize: 12)
        romCountLabel.font = .systemFont(ofSize: 12)
        romCountLabel.textColor = .secondaryLabelColor
        let header = NSStackView(views: [heading, Cells.spacer(), romCountLabel])
        header.orientation = .horizontal
        header.alignment = .centerY

        rightTable.addColumn("number", title: "#", width: 40)
        rightTable.addColumn("file", title: "File", width: 260, flexible: true)
        rightTable.dataSource = self
        rightTable.delegate = self
        rightTable.allowsMultipleSelection = true
        rightTable.usesAlternatingRowBackgroundColors = true
        rightTable.tipProvider = { [weak self] row in self?.rightTip(for: row) }
        rightTable.onDeleteKey = { [weak self] in self?.removeFromROM() }
        rightTable.onDropURLs = { [weak self] urls in self?.addURLs(urls) }
        let rightScroll = Cells.scrollView(for: rightTable)
        rightScroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        return makePane(header: header, table: rightScroll, footer: NSView())
    }

    // MARK: - Browser

    private func reloadBrowser() {
        if let activeBank {
            entries = activeBank.songs.map { FileEntry(url: $0, kind: .bankSong) }
            pathLabel.stringValue = activeBank.name
            upButton.isEnabled = true
        } else {
            entries = SPCFiles.listing(of: folder)
            pathLabel.stringValue = (folder.path as NSString).abbreviatingWithTildeInPath
            upButton.isEnabled = folder.path != "/"
        }
        leftTable.dismissTip()
        leftTable.reloadData()
    }

    private func navigate(to newFolder: URL) {
        closeBank()
        folder = newFolder
        reloadBrowser()
    }

    // MARK: - Sample banks

    /// Decodes an .ssb bank off the main thread, writes its songs to a temporary folder,
    /// and lists them in the browser. Songs are played from those temporary files.
    private func openBank(at url: URL) {
        closeBank()
        let token = UUID()
        bankLoadToken = token
        let root = Self.bankStagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        pathLabel.stringValue = "Opening \(url.lastPathComponent)…"
        upButton.isEnabled = false
        entries = []
        leftTable.dismissTip()
        leftTable.reloadData()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () throws -> [URL] in
                try SSBBank.load(from: url).writeSongFiles(to: root)
            }
            DispatchQueue.main.async {
                guard let self, self.bankLoadToken == token else {
                    try? FileManager.default.removeItem(at: root)
                    return
                }
                self.bankLoadToken = nil
                switch result {
                case let .success(songs):
                    self.activeBank = ActiveBank(name: url.lastPathComponent, root: root, songs: songs)
                    self.reloadBrowser()
                case let .failure(error):
                    try? FileManager.default.removeItem(at: root)
                    self.reloadBrowser()
                    Alerts.showError(title: "Could not open \(url.lastPathComponent)",
                                     message: error.localizedDescription, in: self.window)
                }
            }
        }
    }

    /// Stops any song from the open bank, deletes its temporary files, and cancels a pending load.
    private func closeBank() {
        bankLoadToken = nil
        guard let bank = activeBank else { return }
        activeBank = nil
        if queue.contains(where: { $0.path.hasPrefix(bank.root.path) }) {
            player.stop()
            queue = []
            queueIndex = 0
        }
        try? FileManager.default.removeItem(at: bank.root)
    }

    /// Called when the app quits, so no temporary bank files are left behind.
    func tearDown() {
        closeBank()
    }

    /// Opens an .ssb bank that Finder handed to the app.
    func openBankFromFinder(_ url: URL) {
        showWindow(nil)
        openBank(at: url)
    }

    private func leftLabel(for entry: FileEntry) -> String {
        let name = entry.url.lastPathComponent
        if entry.isFolder { return name + "/" }
        guard showTags, let info = SongInfoStore.shared.info(for: entry.url) else { return name }
        let title = info.title.isEmpty ? name : info.title
        return info.artist.isEmpty ? title : "\(title) — \(info.artist)"
    }

    /// Hovering a file shows its ID666 tag, or its filename when tags are shown in the list.
    private func leftTip(for row: Int) -> RowTip? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        switch entry.kind {
        case .folder:
            return nil
        case .bank:
            return RowTip(text: "Double-click to open this bank and list its songs.", fileURL: entry.url)
        case .spc, .bankSong:
            let url = entry.url
            if showTags {
                return RowTip(text: url.lastPathComponent, fileURL: url)
            }
            let text = SongInfoStore.shared.info(for: url)?.tagText ?? "No ID666 tag found in this file."
            return RowTip(text: text, fileURL: url)
        }
    }

    private func rightTip(for row: Int) -> RowTip? {
        let songs = model.playlist.songs
        guard songs.indices.contains(row) else { return nil }
        return RowTip(text: songs[row].info.tagText, fileURL: songs[row].url)
    }

    private func reloadROMList() {
        rightTable.dismissTip()
        rightTable.reloadData()
        romCountLabel.stringValue = "\(model.playlist.songs.count) \(model.playlist.songs.count == 1 ? "song" : "songs") in ROM"
    }

    // MARK: - Playback

    private func firstSelectedFile() -> URL? {
        for row in leftTable.selectedRowIndexes where entries.indices.contains(row) && entries[row].isPlayable {
            return entries[row].url
        }
        return nil
    }

    /// Queues every playable song in the current listing and starts the chosen one.
    private func startPlayback(of url: URL) {
        queue = entries.filter(\.isPlayable).map(\.url)
        guard let index = queue.firstIndex(of: url) else { return }
        play(queueIndex: index)
    }

    private func play(queueIndex index: Int) {
        guard queue.indices.contains(index) else {
            player.stop()
            return
        }
        queueIndex = index
        playbackNotice = nil
        do {
            try player.play(queue[index])
        } catch {
            Alerts.showError(title: "Could not play this song", message: error.localizedDescription, in: window)
        }
    }

    private func playPauseTapped() {
        if let selected = firstSelectedFile(), selected != player.current || player.state == .stopped {
            startPlayback(of: selected)
            return
        }
        switch player.state {
        case .playing: player.pause()
        case .paused: player.resume()
        case .stopped: play(queueIndex: queueIndex)
        }
    }

    private func previousTapped() {
        // At the first song, previous restarts it.
        play(queueIndex: max(0, queueIndex - 1))
    }

    private func updateTransport() {
        vcr.setPlaying(player.state == .playing)
        let tags = player.current.flatMap { SongInfoStore.shared.info(for: $0)?.tagText } ?? "Nothing playing"
        nowPlayingText.string = playbackNotice.map { "\(tags)\n\n\($0)" } ?? tags
        updateLCD()
    }

    private func updateLCD() {
        let info = player.current.flatMap { SongInfoStore.shared.info(for: $0) }
        let length = (info?.lengthMs ?? 0) > 0 ? info?.lengthText ?? "--:--" : "--:--"
        let elapsed = Format.clock(player.elapsedSeconds)
        switch player.state {
        case .stopped: vcr.showStatus("STOP")
        case .playing: vcr.showStatus("PLAY  \(elapsed) / \(length)")
        case .paused: vcr.showStatus("PAUSE  \(elapsed) / \(length)")
        }
    }

    // MARK: - Actions

    @objc private func doneTapped() {
        window?.close()
    }

    @objc private func goUp() {
        if activeBank != nil {
            closeBank()
            reloadBrowser()
        } else {
            navigate(to: folder.deletingLastPathComponent())
        }
    }

    @objc private func tagModeChanged(_ sender: NSButton) {
        showTags = sender.state == .on
        leftTable.dismissTip()
        leftTable.reloadData()
    }

    @objc private func leftDoubleClicked() {
        let row = leftTable.clickedRow
        guard entries.indices.contains(row) else { return }
        let entry = entries[row]
        switch entry.kind {
        case .folder:
            navigate(to: entry.url)
        case .bank:
            openBank(at: entry.url)
        case .spc, .bankSong:
            startPlayback(of: entry.url)
        }
    }

    @objc private func addToROM() {
        let selected = leftTable.selectedRowIndexes.compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        guard !selected.isEmpty else {
            NSSound.beep()
            return
        }
        let urls = selected.map(\.url)
        addURLs(urls)
    }

    @objc private func removeFromROM() {
        let indexes = rightTable.selectedRowIndexes
        guard !indexes.isEmpty else {
            NSSound.beep()
            return
        }
        model.playlist.remove(at: indexes)
    }

    @objc private func clearTapped() {
        guard !model.playlist.songs.isEmpty else { return }
        Alerts.confirmClear(in: window) { [weak self] confirmed in
            guard confirmed else { return }
            self?.model.playlist.clear()
        }
    }

    private func addURLs(_ urls: [URL]) {
        model.playlist.addAsynchronously(urls, fits: model.fitTest) { [weak self] result in
            guard let self else { return }
            Alerts.reportAdd(result, in: self.window)
        }
    }

    // MARK: - Window

    func windowWillClose(_ notification: Notification) {
        player.stop()
        leftTable.dismissTip()
        rightTable.dismissTip()
    }

    /// Only the height may change. The panes are laid out for the fixed width.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: sender.frame.width, height: frameSize.height)
    }

    func windowDidResignKey(_ notification: Notification) {
        leftTable.dismissTip()
        rightTable.dismissTip()
    }

    // MARK: - Tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === leftTable ? entries.count : model.playlist.songs.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === leftTable {
            guard entries.indices.contains(row) else { return nil }
            return Cells.text(leftLabel(for: entries[row]), in: tableView, id: "picker.name")
        }
        let songs = model.playlist.songs
        guard songs.indices.contains(row) else { return nil }
        if tableColumn?.identifier.rawValue == "number" {
            return Cells.text("\(row + 1)", in: tableView, id: "picker.number", alignment: .right)
        }
        return Cells.text(songs[row].url.lastPathComponent, in: tableView, id: "picker.file")
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard tableView === leftTable, entries.indices.contains(row) else { return nil }
        return entries[row].url as NSURL
    }
}
