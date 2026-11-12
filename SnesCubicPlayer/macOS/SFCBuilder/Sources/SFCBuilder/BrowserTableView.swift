import AppKit

/// Text shown after hovering a row for 3 seconds. The size line is added 3 seconds later when fileURL is set.
struct RowTip {
    let text: String
    let fileURL: URL?
}

/// Table view with hover tips, a Delete key hook, and file drops.
final class BrowserTableView: NSTableView {
    var tipProvider: ((Int) -> RowTip?)?
    var onDeleteKey: (() -> Void)?
    var onDropURLs: (([URL]) -> Void)?

    private let tipPanel = TipPanel()
    private var hoverRow = -1
    private var showTimer: Timer?
    private var sizeTimer: Timer?
    private var trackingArea: NSTrackingArea?
    private var tipText = ""
    private var tipURL: URL?
    private var tipAnchor = NSPoint.zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Hides any visible tip and cancels pending ones.
    func dismissTip() {
        showTimer?.invalidate()
        sizeTimer?.invalidate()
        showTimer = nil
        sizeTimer = nil
        tipPanel.hide()
        hoverRow = -1
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let hovered = row(at: convert(event.locationInWindow, from: nil))
        guard hovered != hoverRow else { return }
        dismissTip()
        hoverRow = hovered
        guard hovered >= 0, tipProvider?(hovered) != nil else { return }
        showTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            self?.showTip()
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        dismissTip()
    }

    override func mouseDown(with event: NSEvent) {
        dismissTip()
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        dismissTip()
        super.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        dismissTip()
        // 51 is Delete (backspace), 117 is Forward Delete.
        if event.keyCode == 51 || event.keyCode == 117, let handler = onDeleteKey {
            handler()
            return
        }
        super.keyDown(with: event)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation(for: sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = DropView.fileURLs(from: sender.draggingPasteboard)
        guard let handler = onDropURLs, !urls.isEmpty else { return false }
        handler(urls)
        return true
    }

    private func dropOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        guard onDropURLs != nil, !DropView.fileURLs(from: sender.draggingPasteboard).isEmpty else { return [] }
        return .copy
    }

    private func showTip() {
        guard hoverRow >= 0, let tip = tipProvider?(hoverRow) else { return }
        tipText = tip.text
        tipURL = tip.fileURL
        tipAnchor = NSEvent.mouseLocation
        tipPanel.show(tip.text, at: tipAnchor)
        if tip.fileURL != nil {
            sizeTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
                self?.showSize()
            }
        }
    }

    private func showSize() {
        guard let url = tipURL else { return }
        tipPanel.show(tipText + "\nSize: " + Format.fileSize(of: url), at: tipAnchor)
    }
}

/// A borderless, non-activating panel that never takes mouse events.
private final class TipPanel {
    private let panel: NSPanel
    private let label = NSTextField(wrappingLabelWithString: "")
    private let maxWidth: CGFloat = 420
    private let padding: CGFloat = 8

    init() {
        panel = NSPanel(contentRect: .zero,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false

        let effect = NSVisualEffectView()
        effect.material = .toolTip
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 6

        label.font = .systemFont(ofSize: 11)
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: padding),
            label.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -padding),
            label.topAnchor.constraint(equalTo: effect.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -6)
        ])
        panel.contentView = effect
    }

    /// Shows the text below and to the right of the anchor point, in screen coordinates.
    func show(_ text: String, at anchor: NSPoint) {
        label.stringValue = text
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: maxWidth - padding * 2, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: label.font ?? NSFont.systemFont(ofSize: 11)])
        let size = NSSize(width: min(ceil(rect.width) + padding * 2, maxWidth), height: ceil(rect.height) + 12)
        var origin = NSPoint(x: anchor.x + 14, y: anchor.y - size.height - 14)
        if let visible = NSScreen.screens.first(where: { $0.frame.contains(anchor) })?.visibleFrame {
            origin.x = min(origin.x, visible.maxX - size.width)
            origin.y = max(origin.y, visible.minY)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFront(nil)
    }

    func hide() {
        panel.orderOut(nil)
    }
}
