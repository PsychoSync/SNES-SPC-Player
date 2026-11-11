import AppKit
import SPCBankCore

/// Read-only technical report for one `.spc` file, styled like the SPC Bank Compiler's log.
final class InspectWindowController: NSWindowController {
    private let lines: [String]
    private let textView = NSTextView()

    init(fileName: String, lines: [String]) {
        self.lines = lines
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "SPC Inspection: \(fileName)"
        window.isReleasedWhenClosed = false
        window.center()
        window.minSize = NSSize(width: 420, height: 260)
        super.init(window: window)

        let background = NSColor.black.withAlphaComponent(0.85)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = true
        textView.backgroundColor = background
        textView.textColor = .systemGreen
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = lines.joined(separator: "\n")

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = background
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let copy = NSButton(title: "Copy to Clipboard", target: self, action: #selector(copyReport))
        copy.bezelStyle = .rounded
        copy.keyEquivalent = "\r"
        copy.translatesAutoresizingMaskIntoConstraints = false

        guard let content = window.contentView else { return }
        content.addSubview(scroll)
        content.addSubview(copy)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: copy.topAnchor, constant: -12),
            copy.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            copy.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func copyReport() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
