import AppKit

/// A small tape-deck panel: an amber LCD over four transport keys.
final class VCRPanel: NSView {
    var onPrevious: (() -> Void)?
    var onStop: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onNext: (() -> Void)?

    private let lcd = NSTextField(labelWithString: "STOP")
    private let playPause = TransportButton(kind: .play)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor(calibratedWhite: 0.22, alpha: 1).cgColor
        layer?.borderColor = NSColor(calibratedWhite: 0.05, alpha: 1).cgColor
        layer?.borderWidth = 1

        let screen = NSView()
        screen.wantsLayer = true
        screen.layer?.cornerRadius = 4
        screen.layer?.backgroundColor = NSColor(calibratedWhite: 0.03, alpha: 1).cgColor

        lcd.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        lcd.textColor = NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.2, alpha: 1)
        lcd.lineBreakMode = .byTruncatingTail
        lcd.translatesAutoresizingMaskIntoConstraints = false
        screen.addSubview(lcd)
        NSLayoutConstraint.activate([
            lcd.leadingAnchor.constraint(equalTo: screen.leadingAnchor, constant: 8),
            lcd.trailingAnchor.constraint(equalTo: screen.trailingAnchor, constant: -8),
            lcd.centerYAnchor.constraint(equalTo: screen.centerYAnchor)
        ])
        screen.heightAnchor.constraint(equalToConstant: 28).isActive = true

        let previous = TransportButton(kind: .previous)
        previous.onPress = { [weak self] in self?.onPrevious?() }
        let stop = TransportButton(kind: .stop)
        stop.onPress = { [weak self] in self?.onStop?() }
        playPause.onPress = { [weak self] in self?.onPlayPause?() }
        let next = TransportButton(kind: .next)
        next.onPress = { [weak self] in self?.onNext?() }

        let keys = NSStackView(views: [previous, stop, playPause, next])
        keys.orientation = .horizontal
        keys.distribution = .fillEqually
        keys.spacing = 6

        let stack = NSStackView(views: [screen, keys])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func showStatus(_ text: String) {
        lcd.stringValue = text
    }

    func setPlaying(_ playing: Bool) {
        playPause.kind = playing ? .pause : .play
    }
}

/// One square transport key, drawn with paths so it looks the same in every appearance.
final class TransportButton: NSView {
    enum Kind {
        case previous, stop, play, pause, next

        var help: String {
            switch self {
            case .previous: return "Previous song"
            case .stop: return "Stop"
            case .play, .pause: return "Play / Pause"
            case .next: return "Next song"
            }
        }
    }

    var kind: Kind {
        didSet {
            toolTip = kind.help
            needsDisplay = true
        }
    }
    var onPress: (() -> Void)?
    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        toolTip = kind.help
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 38, height: 30)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        var inside = true
        // Track the mouse until release, so dragging off the key cancels the press.
        while let next = NSApp.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            inside = bounds.contains(convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp { break }
            isPressed = inside
        }
        isPressed = false
        if inside { onPress?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let key = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        NSColor(calibratedWhite: isPressed ? 0.30 : 0.48, alpha: 1).setFill()
        key.fill()
        NSColor(calibratedWhite: 0.04, alpha: 1).setStroke()
        key.lineWidth = 1
        key.stroke()

        NSColor(calibratedWhite: 0.94, alpha: 1).setFill()
        glyph().fill()
    }

    private func glyph() -> NSBezierPath {
        let cx = bounds.midX
        let cy = bounds.midY
        let path = NSBezierPath()
        switch kind {
        case .previous:
            path.appendRect(NSRect(x: cx - 9, y: cy - 6, width: 2, height: 12))
            path.append(triangle(pointingLeft: true, baseX: cx + 5, centerY: cy))
        case .next:
            path.append(triangle(pointingLeft: false, baseX: cx - 5, centerY: cy))
            path.appendRect(NSRect(x: cx + 7, y: cy - 6, width: 2, height: 12))
        case .stop:
            path.appendRect(NSRect(x: cx - 6, y: cy - 6, width: 12, height: 12))
        case .play:
            path.append(triangle(pointingLeft: false, baseX: cx - 4, centerY: cy))
        case .pause:
            path.appendRect(NSRect(x: cx - 5, y: cy - 6, width: 3.5, height: 12))
            path.appendRect(NSRect(x: cx + 1.5, y: cy - 6, width: 3.5, height: 12))
        }
        return path
    }

    /// A 9 × 12 triangle whose flat side sits at baseX.
    private func triangle(pointingLeft: Bool, baseX x: CGFloat, centerY y: CGFloat) -> NSBezierPath {
        let tipX = pointingLeft ? x - 9 : x + 9
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: y + 6))
        path.line(to: NSPoint(x: tipX, y: y))
        path.line(to: NSPoint(x: x, y: y - 6))
        path.close()
        return path
    }
}
