import AppKit

@MainActor
final class RecordingIndicator {
    private var panel: NSPanel?

    func show(region: RecordingRegion) {
        hide()
        guard let screen = NSScreen.screens.first(where: { $0.displayID == region.displayID }) else { return }
        let frame = NSRect(
            x: screen.frame.minX + region.rect.minX,
            y: screen.frame.maxY - region.rect.maxY,
            width: region.rect.width,
            height: region.rect.height
        )
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.sharingType = .none
        panel.contentView = RecordingBorderView(frame: NSRect(origin: .zero, size: frame.size))
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class RecordingBorderView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width >= 4, bounds.height >= 4 else { return }
        NSColor.systemRed.setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
        border.lineWidth = 4
        border.stroke()
        guard bounds.width >= 100, bounds.height >= 40 else { return }
        let badge = NSRect(x: 8, y: 8, width: 66, height: 23)
        NSColor.systemRed.setFill()
        NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        ("● 录制中" as NSString).draw(at: NSPoint(x: 14, y: 12), withAttributes: attributes)
    }
}
