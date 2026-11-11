import AppKit

final class SettingsWindowController: NSWindowController {
    private let model: AppModel
    private let codec = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sharing = NSButton(checkboxWithTitle: "Share identical data across songs", target: nil, action: nil)
    private let tags = NSButton(checkboxWithTitle: "Keep descriptive header tags", target: nil, action: nil)
    private let alwaysUse = NSButton(checkboxWithTitle: "Always use these settings", target: nil, action: nil)
    private let spcFolderLabel = NSTextField(labelWithString: "")
    private let saveFolderLabel = NSTextField(labelWithString: "")

    init(model: AppModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 470),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)

        codec.addItems(withTitles: ["LZSS — fast, built in", "Exomizer — slower, often smaller"])
        for control in [sharing, tags, alwaysUse] {
            control.target = self
            control.action = #selector(compressionChanged)
        }
        codec.target = self
        codec.action = #selector(compressionChanged)
        alwaysUse.target = self
        alwaysUse.action = #selector(alwaysUseChanged)

        let explanation = NSTextField(wrappingLabelWithString:
            "Both codecs restore audio state byte for byte. Identical BRR samples and RAM blocks can be shared even without game tags. Different data is never substituted.\n\nStripping descriptive tags retains CPU state and per-song timing in the ROM's track tables. Unknown RAM, IPL state and sample pointers are preserved. Compression increases build and song-loading time.")
        explanation.preferredMaxLayoutWidth = 480

        let compressionSection = makeSection("Compression", views: [codec, sharing, tags, alwaysUse, explanation])

        let spcChoose = NSButton(title: "Choose…", target: self, action: #selector(chooseSPCFolder))
        let spcClear = NSButton(title: "Clear", target: self, action: #selector(clearSPCFolder))
        let saveChoose = NSButton(title: "Choose…", target: self, action: #selector(chooseSaveFolder))
        let saveClear = NSButton(title: "Clear", target: self, action: #selector(clearSaveFolder))
        let spcRow = makeRow(label: "Default SPC folder:", value: spcFolderLabel, buttons: [spcChoose, spcClear])
        let saveRow = makeRow(label: "Default save folder:", value: saveFolderLabel, buttons: [saveChoose, saveClear])
        let folderHelp = NSTextField(wrappingLabelWithString:
            "The SPC folder opens first in Select songs. When a save folder is set, Build .SFC writes the ROM there without asking for a location.")
        folderHelp.preferredMaxLayoutWidth = 480
        let foldersSection = makeSection("Files", views: [spcRow, saveRow, folderHelp])

        let stack = NSStackView(views: [compressionSection, foldersSection])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 22
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(stack)
        if let content = window.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                stack.topAnchor.constraint(equalTo: content.topAnchor),
            ])
        }
        for section in [compressionSection, foldersSection] {
            section.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func showWindow(_ sender: Any?) {
        codec.selectItem(at: model.compression.codec == "exomizer" ? 1 : 0)
        sharing.state = model.compression.share ? .on : .off
        tags.state = model.compression.keepTags ? .on : .off
        alwaysUse.state = model.alwaysUseSettings ? .on : .off
        refreshFolders()
        super.showWindow(sender)
    }

    private func makeSection(_ title: String, views: [NSView]) -> NSStackView {
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let box = NSStackView(views: [heading] + views)
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 10
        return box
    }

    private func makeRow(label: String, value: NSTextField, buttons: [NSButton]) -> NSStackView {
        let name = NSTextField(labelWithString: label)
        value.lineBreakMode = .byTruncatingMiddle
        value.textColor = .secondaryLabelColor
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [name, value] + buttons)
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    private func refreshFolders() {
        spcFolderLabel.stringValue = model.defaultSPCFolder?.path ?? "Home folder"
        saveFolderLabel.stringValue = model.saveFolder?.path ?? "Ask every time"
    }

    @objc private func compressionChanged() {
        var settings = model.compression
        settings.codec = codec.indexOfSelectedItem == 1 ? "exomizer" : "lzss"
        settings.share = sharing.state == .on
        settings.keepTags = tags.state == .on
        model.compression = settings
    }

    @objc private func alwaysUseChanged() {
        model.alwaysUseSettings = alwaysUse.state == .on
    }

    @objc private func chooseSPCFolder() {
        chooseFolder(prompt: "Choose") { [weak self] url in self?.model.defaultSPCFolder = url }
    }

    @objc private func clearSPCFolder() {
        model.defaultSPCFolder = nil
        refreshFolders()
    }

    @objc private func chooseSaveFolder() {
        chooseFolder(prompt: "Choose") { [weak self] url in self?.model.saveFolder = url }
    }

    @objc private func clearSaveFolder() {
        model.saveFolder = nil
        refreshFolders()
    }

    private func chooseFolder(prompt: String, apply: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            apply(url)
            self?.refreshFolders()
        }
    }
}
