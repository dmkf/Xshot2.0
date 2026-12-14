import AppKit
import SwiftUI

private struct Annotation {
    var tool: AnnotationTool
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text: String = ""
    var brushPath: NSBezierPath?
    var paletteColor: Color = .red
    var font: AnnotationFont = .system
    var fontSize: CGFloat = 18
    var shape: AnnotationShape = .rectangle
}

@MainActor
final class CaptureCanvas: NSView, NSTextFieldDelegate {
    var onSelection: ((RecordingRegion) -> Void)?
    var onReselect: (() -> Void)?
    var onPickCorner: (() -> Void)?
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?

    private let screen: NSScreen
    private let image: NSImage
    private let mode: CaptureMode
    private let toolbar: ToolbarModel
    private var toolbarView: NSView?
    private var selection: CGRect?
    private var annotations: [Annotation] = []
    private var history: [[Annotation]] = []
    private var draft: Annotation?
    private var dragStart: CGPoint?
    private var selectionDrag: SelectionDrag?
    private var selectionPreview: CGRect?
    private var pendingCorner: CGPoint?
    private var lastClickAnnotation: (index: Int, historyCount: Int, point: CGPoint, tool: AnnotationTool)?
    private var movedTextIndex: Int?
    private var movedTextOriginal: Annotation?
    private var selectedTextIndex: Int?
    private var editingTextIndex: Int?
    private var synchronizingToolbar = false
    private var textField: NSTextField?
    private var textConfirmMonitor: Any?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var isAdjustingSelection: Bool { selectionDrag != nil || pendingCorner != nil }
    var displayID: CGDirectDisplayID? { screen.displayID }
    var recordingRegion: RecordingRegion? {
        guard let selection, let displayID else { return nil }
        return RecordingRegion(displayID: displayID, rect: selection, scale: screen.backingScaleFactor)
    }

    init(screen: NSScreen, image: CGImage, mode: CaptureMode, defaults: UserDefaults = .standard) {
        self.screen = screen
        self.image = NSImage(cgImage: image, size: screen.frame.size)
        self.mode = mode
        self.toolbar = ToolbarModel(defaults: defaults)
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
        toolbar.undo = { [weak self] in self?.undo() }
        toolbar.cancel = { [weak self] in self?.onCancel?() }
        toolbar.finish = { [weak self] in self?.onFinish?() }
        toolbar.onToolChanged = { [weak self] in self?.toolChanged() }
        toolbar.onTextStyleChanged = { [weak self] in self?.applyTextStyle() }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        drawBackground()
        let selection = selectionPreview ?? self.selection
        NSColor.black.withAlphaComponent(0.52).setFill()
        let mask = NSBezierPath(rect: bounds)
        if let selection {
            mask.appendRect(selection)
            mask.windingRule = .evenOdd
        }
        mask.fill()

        if let selection {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: selection).addClip()
            drawAnnotations()
            if let draft { drawAnnotation(draft) }
            if toolbar.tool == .text, textField == nil,
               let index = selectedTextIndex, annotations.indices.contains(index) {
                NSColor.controlAccentColor.setStroke()
                let highlight = NSBezierPath(rect: self.dirtyRect(for: annotations[index]).insetBy(dx: 1, dy: 1))
                highlight.lineWidth = 1
                highlight.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
            drawSelectionFrame(selection)
        }
        if selection == nil || pendingCorner != nil {
            let purpose = mode == .recording ? "录屏" : "截图"
            let message = pendingCorner == nil
                ? "拖动选择\(purpose)区域，或在两个对角分别单击或按空格 · Esc 取消"
                : "起点已选，在另一个对角单击或按空格 · Esc 取消"
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 17, weight: .medium),
                .foregroundColor: NSColor.white
            ]
            let textSize = (message as NSString).size(withAttributes: attributes)
            let label = CGRect(origin: CGPoint(x: 30, y: 30), size: textSize).insetBy(dx: -10, dy: -6)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: label, xRadius: 6, yRadius: 6).fill()
            (message as NSString).draw(at: CGPoint(x: 30, y: 30), withAttributes: attributes)
            if let pendingCorner {
                NSColor.systemBlue.setFill()
                NSBezierPath(ovalIn: CGRect(x: pendingCorner.x - 5, y: pendingCorner.y - 5, width: 10, height: 10)).fill()
            }
        }
    }

    private func drawSelectionFrame(_ rect: CGRect) {
        let border = NSBezierPath(rect: rect)
        NSColor.white.setStroke()
        border.lineWidth = 3
        border.stroke()
        NSColor.systemBlue.setStroke()
        border.lineWidth = 1.5
        border.stroke()
        if !isAdjustingSelection {
            for handle in SelectionHandle.allCases {
                let center = handle.center(in: rect)
                let marker = NSBezierPath(roundedRect: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8), xRadius: 2, yRadius: 2)
                NSColor.white.setFill()
                marker.fill()
                marker.stroke()
            }
        }
        guard !rect.isEmpty else { return }
        let scale = screen.backingScaleFactor
        let size = "\(Int((rect.width * scale).rounded())) × \(Int((rect.height * scale).rounded())) px" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = size.size(withAttributes: attributes)
        let labelTop = rect.minY >= 34 ? rect.minY - 26 : rect.minY + 12
        let origin = CGPoint(x: max(10, min(rect.minX + 6, bounds.maxX - textSize.width - 10)),
                             y: min(labelTop, bounds.maxY - textSize.height - 6))
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: CGRect(origin: origin, size: textSize).insetBy(dx: -6, dy: -3), xRadius: 5, yRadius: 5).fill()
        size.draw(at: origin, withAttributes: attributes)
    }

    private func drawBackground() {
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawAnnotations() {
        for annotation in annotations { drawAnnotation(annotation) }
    }

    private func drawAnnotation(_ annotation: Annotation) {
        guard let start = annotation.points.first else { return }
        annotation.color.set()
        if annotation.tool == .text {
            (annotation.text as NSString).draw(at: start, withAttributes: textAttributes(for: annotation))
            return
        }
        if annotation.tool == .brush, let brushPath = annotation.brushPath {
            brushPath.stroke()
            return
        }
        guard let end = annotation.points.last else { return }
        let path = NSBezierPath()
        path.lineWidth = annotation.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch annotation.tool {
        case .rectangle:
            let rect = rectangle(from: start, to: end)
            switch annotation.shape {
            case .rectangle:
                path.appendRect(rect)
            case .roundedRectangle:
                let radius = min(14, rect.width / 4, rect.height / 4)
                path.appendRoundedRect(rect, xRadius: radius, yRadius: radius)
            case .ellipse:
                path.appendOval(in: rect)
            case .bubble:
                appendBubble(to: path, in: rect)
            }
        case .line, .arrow:
            path.move(to: start)
            path.line(to: end)
            if annotation.tool == .arrow {
                let angle = atan2(end.y - start.y, end.x - start.x)
                let length: CGFloat = 14
                path.move(to: end)
                path.line(to: CGPoint(x: end.x - length * cos(angle - .pi / 6), y: end.y - length * sin(angle - .pi / 6)))
                path.move(to: end)
                path.line(to: CGPoint(x: end.x - length * cos(angle + .pi / 6), y: end.y - length * sin(angle + .pi / 6)))
            }
        case .brush:
            path.move(to: start)
            for point in annotation.points.dropFirst() { path.line(to: point) }
            if annotation.points.count == 1 { path.line(to: CGPoint(x: start.x + 0.1, y: start.y)) }
        case .select, .text:
            break
        }
        path.stroke()
    }

    private func appendBubble(to path: NSBezierPath, in rect: CGRect) {
        let tailHeight = min(18, rect.height * 0.25)
        let bottom = rect.maxY - tailHeight
        let radius = min(10, rect.width / 4, (bottom - rect.minY) / 4)
        let curve = radius * 0.55228475
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.line(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.curve(to: CGPoint(x: rect.maxX, y: rect.minY + radius),
                   controlPoint1: CGPoint(x: rect.maxX - radius + curve, y: rect.minY),
                   controlPoint2: CGPoint(x: rect.maxX, y: rect.minY + radius - curve))
        path.line(to: CGPoint(x: rect.maxX, y: bottom - radius))
        path.curve(to: CGPoint(x: rect.maxX - radius, y: bottom),
                   controlPoint1: CGPoint(x: rect.maxX, y: bottom - radius + curve),
                   controlPoint2: CGPoint(x: rect.maxX - radius + curve, y: bottom))
        path.line(to: CGPoint(x: rect.minX + rect.width * 0.54, y: bottom))
        path.line(to: CGPoint(x: rect.minX + rect.width * 0.32, y: rect.maxY))
        path.line(to: CGPoint(x: rect.minX + rect.width * 0.37, y: bottom))
        path.line(to: CGPoint(x: rect.minX + radius, y: bottom))
        path.curve(to: CGPoint(x: rect.minX, y: bottom - radius),
                   controlPoint1: CGPoint(x: rect.minX + radius - curve, y: bottom),
                   controlPoint2: CGPoint(x: rect.minX, y: bottom - radius + curve))
        path.line(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.curve(to: CGPoint(x: rect.minX + radius, y: rect.minY),
                   controlPoint1: CGPoint(x: rect.minX, y: rect.minY + radius - curve),
                   controlPoint2: CGPoint(x: rect.minX + radius - curve, y: rect.minY))
        path.close()
    }

    private func textAttributes(for annotation: Annotation) -> [NSAttributedString.Key: Any] {
        [.font: annotation.font.font(size: annotation.fontSize), .foregroundColor: annotation.color]
    }

    private func rectangle(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    private func pixelAligned(_ rect: CGRect) -> CGRect {
        let scale = screen.backingScaleFactor
        let left = (rect.minX * scale).rounded() / scale
        let top = (rect.minY * scale).rounded() / scale
        let right = (rect.maxX * scale).rounded() / scale
        let bottom = (rect.maxY * scale).rounded() / scale
        return CGRect(x: left, y: top, width: max(0, right - left), height: max(0, bottom - top))
    }

    private func textIndex(at point: CGPoint) -> Int? {
        annotations.indices.reversed().first { index in
            let annotation = annotations[index]
            guard annotation.tool == .text, let origin = annotation.points.first else { return false }
            let size = (annotation.text as NSString).size(withAttributes: textAttributes(for: annotation))
            return CGRect(origin: origin, size: size).insetBy(dx: -4, dy: -4).contains(point)
        }
    }

    private func dirtyRect(for annotation: Annotation) -> CGRect {
        guard let first = annotation.points.first else { return .zero }
        if annotation.tool == .text {
            let size = (annotation.text as NSString).size(withAttributes: textAttributes(for: annotation))
            return CGRect(origin: first, size: size).insetBy(dx: -4, dy: -4)
        }
        let bounds = annotation.points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { current, point in
            current.union(CGRect(origin: point, size: .zero))
        }
        return bounds.insetBy(dx: -annotation.width - 16, dy: -annotation.width - 16)
    }

    private func location(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: max(0, min(bounds.width, point.x)), y: max(0, min(bounds.height, point.y)))
    }

    private func adjustment(at point: CGPoint) -> SelectionDrag.Action? {
        guard let selection else { return nil }
        return SelectionDrag.hitTest(point, in: selection, moveInside: mode == .recording || toolbar.tool == .select)
    }

    private func updateSelectionPreview(_ rect: CGRect) {
        let next = pixelAligned(rect)
        let dirty = (selectionPreview ?? next).union(next).insetBy(dx: -150, dy: -36)
        selectionPreview = next
        setNeedsDisplay(dirty.intersection(bounds))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = location(event)
        if let selectionDrag {
            updateSelectionPreview(selectionDrag.rect(at: point, within: bounds))
        } else if let pendingCorner {
            updateSelectionPreview(rectangle(from: pendingCorner, to: point))
        } else if toolbarView?.frame.contains(point) == true {
            NSCursor.arrow.set()
        } else if textField?.frame.contains(point) == true {
            NSCursor.iBeam.set()
        } else {
            switch adjustment(at: point) {
            case .resize(let handle): handle.cursor.set()
            case .move: NSCursor.openHand.set()
            default: NSCursor.crosshair.set()
            }
        }
    }

    private func beginSelection(_ action: SelectionDrag.Action, at point: CGPoint) {
        let start = pendingCorner ?? point
        pendingCorner = nil
        selectionDrag = SelectionDrag(action: action, start: start, original: selection ?? .zero)
        selectionPreview = selectionDrag?.rect(at: point, within: bounds)
        toolbarView?.isHidden = true
        if case .move = action { NSCursor.closedHand.set() }
        needsDisplay = true
    }

    private func endSelection(_ gesture: SelectionDrag, at point: CGPoint) {
        let rect = pixelAligned(gesture.rect(at: point, within: bounds))
        selectionDrag = nil
        selectionPreview = nil
        pendingCorner = nil
        needsDisplay = true
        NSCursor.arrow.set()
        guard rect.width >= SelectionDrag.minimumSide, rect.height >= SelectionDrag.minimumSide else {
            if selection == nil, hypot(point.x - gesture.start.x, point.y - gesture.start.y) < 5 {
                pendingCorner = gesture.start
                selectionPreview = CGRect(origin: gesture.start, size: .zero)
            }
            toolbarView?.isHidden = false
            return
        }
        let firstSelection = selection == nil
        selection = rect
        if case .create = gesture.action, toolbar.tool == .select {
            toolbar.tool = toolbar.lastDrawingTool
        }
        if firstSelection, let region = recordingRegion {
            onSelection?(region)
            showToolbar()
        } else {
            toolbarView?.isHidden = false
            layoutToolbar()
        }
    }

    func pickCorner(at point: CGPoint) {
        guard selection == nil, selectionDrag == nil, bounds.contains(point) else { return }
        let gesture = SelectionDrag(action: .create, start: pendingCorner ?? point, original: .zero)
        endSelection(gesture, at: point)
    }

    override func mouseDown(with event: NSEvent) {
        commitText()
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = location(event)
        if selection == nil {
            beginSelection(.create, at: point)
            return
        }
        let clickedText = toolbar.tool == .text ? textIndex(at: point) : nil
        if mode == .screenshot, event.clickCount >= 2, selection?.contains(point) == true, clickedText == nil {
            if let click = lastClickAnnotation, click.tool == toolbar.tool,
               click.index == annotations.count - 1, click.historyCount == history.count,
               hypot(click.point.x - point.x, click.point.y - point.y) <= 5 {
                annotations.removeLast()
                history.removeLast()
            }
            lastClickAnnotation = nil
            dragStart = nil
            draft = nil
            onFinish?()
            return
        }
        lastClickAnnotation = nil
        if clickedText == nil, let action = adjustment(at: point) {
            beginSelection(action, at: point)
            return
        }
        if mode == .recording { return }
        if toolbar.tool == .select {
            beginSelection(.create, at: point)
            return
        }
        guard selection?.contains(point) == true else { return }
        dragStart = point
        if toolbar.tool == .text {
            if let index = clickedText {
                selectText(index)
                if event.clickCount >= 2, let origin = annotations[index].points.first {
                    dragStart = nil
                    beginText(at: origin, editing: index)
                    return
                }
                movedTextIndex = index
                movedTextOriginal = annotations[index]
            } else {
                dragStart = nil
                selectedTextIndex = nil
                needsDisplay = true
                beginText(at: point, initialClickTime: event.timestamp)
            }
            return
        }
        let width = toolbar.tool == .brush ? toolbar.brushWidth : toolbar.lineWidth
        var annotation = Annotation(tool: toolbar.tool, points: [point], color: NSColor(toolbar.color).usingColorSpace(.deviceRGB) ?? .red, width: CGFloat(width), shape: toolbar.shape)
        if annotation.tool == .brush {
            let path = NSBezierPath()
            path.lineWidth = annotation.width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: point)
            path.line(to: CGPoint(x: point.x + 0.1, y: point.y))
            annotation.brushPath = path
        }
        draft = annotation
    }

    override func mouseDragged(with event: NSEvent) {
        let point = location(event)
        if let selectionDrag {
            updateSelectionPreview(selectionDrag.rect(at: point, within: bounds))
            return
        }
        guard let start = dragStart else { return }
        var dirty: CGRect?
        if let index = movedTextIndex, let original = movedTextOriginal, let origin = original.points.first, let selection {
            let previous = annotations[index]
            let size = (original.text as NSString).size(withAttributes: textAttributes(for: original))
            let position = CGPoint(
                x: max(selection.minX, min(selection.maxX - min(size.width, selection.width), origin.x + point.x - start.x)),
                y: max(selection.minY, min(selection.maxY - min(size.height, selection.height), origin.y + point.y - start.y))
            )
            annotations[index].points = [position]
            dirty = dirtyRect(for: previous).union(dirtyRect(for: annotations[index]))
        } else if var current = draft {
            let previous = current
            if current.tool == .brush {
                let last = current.points.last ?? point
                current.points.append(point)
                current.brushPath?.line(to: point)
                dirty = rectangle(from: last, to: point).insetBy(dx: -current.width - 3, dy: -current.width - 3)
            } else {
                current.points = [start, point]
                dirty = dirtyRect(for: previous).union(dirtyRect(for: current))
            }
            draft = current
        }
        if let dirty { setNeedsDisplay(dirty.intersection(bounds)) }
    }

    override func mouseUp(with event: NSEvent) {
        let point = location(event)
        if let selectionDrag {
            endSelection(selectionDrag, at: point)
            return
        }
        guard let start = dragStart else { return }
        dragStart = nil
        var dirty: CGRect?
        if let index = movedTextIndex, let original = movedTextOriginal {
            dirty = dirtyRect(for: original).union(dirtyRect(for: annotations[index]))
            if annotations[index].points != original.points {
                var previous = annotations
                previous[index] = original
                history.append(previous)
            }
        } else if let draft {
            if draft.tool == .brush || draft.points.count > 1 {
                dirty = dirtyRect(for: draft)
                history.append(annotations)
                annotations.append(draft)
                if event.clickCount == 1,
                   draft.points.allSatisfy({ hypot($0.x - start.x, $0.y - start.y) <= 2 }) {
                    lastClickAnnotation = (annotations.count - 1, history.count, point, draft.tool)
                }
            }
        }
        movedTextIndex = nil
        movedTextOriginal = nil
        draft = nil
        if let dirty { setNeedsDisplay(dirty.intersection(bounds)) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?(); return }
        if event.keyCode == 49, selection == nil, selectionDrag == nil,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            if !event.isARepeat { onPickCorner?() }
            return
        }
        guard let selection, !isAdjustingSelection, dragStart == nil, textField == nil,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) / screen.backingScaleFactor
        let delta: CGSize
        switch event.keyCode {
        case 123: delta = CGSize(width: -step, height: 0)
        case 124: delta = CGSize(width: step, height: 0)
        case 125: delta = CGSize(width: 0, height: step)
        case 126: delta = CGSize(width: 0, height: -step)
        default: super.keyDown(with: event); return
        }
        self.selection = pixelAligned(SelectionDrag.moved(selection, by: delta, within: bounds))
        layoutToolbar()
        needsDisplay = true
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    private func showToolbar() {
        let view: NSView
        if mode == .recording {
            view = NSHostingView(rootView: RecordingSelectionToolbar(
                reselect: { [weak self] in self?.reselectRecordingRegion() },
                cancel: { [weak self] in self?.onCancel?() },
                start: { [weak self] in self?.onFinish?() }
            ))
        } else {
            view = NSHostingView(rootView: CaptureToolbar(model: toolbar))
        }
        addSubview(view)
        toolbarView = view
        layoutToolbar()
    }

    private func layoutToolbar() {
        guard let selection, let view = toolbarView else { return }
        let width = min(bounds.width - 20, mode == .recording ? 420 : 550)
        let height: CGFloat = mode == .recording ? 56 : (toolbar.tool == .text || toolbar.tool == .rectangle ? 132 : 96)
        let x = max(10, min(selection.minX, bounds.width - width - 10))
        let below = selection.maxY + 10
        let above = selection.minY - height - 40
        let top: CGFloat
        if below + height <= bounds.maxY - 10 {
            top = below
        } else if above >= 10 {
            top = above
        } else {
            top = max(10, selection.maxY - height - 12)
        }
        view.frame = CGRect(x: x, y: top, width: width, height: height)
    }

    func presentRecordingPreview(_ region: RecordingRegion) {
        guard mode == .recording, region.displayID == displayID else { return }
        selection = region.rect
        onSelection?(region)
        showToolbar()
        needsDisplay = true
    }

    private func reselectRecordingRegion() {
        toolbarView?.removeFromSuperview()
        toolbarView = nil
        selection = nil
        onReselect?()
        needsDisplay = true
    }

    private func toolChanged() {
        if toolbar.tool != .text {
            commitText()
            selectedTextIndex = nil
        }
        layoutToolbar()
        needsDisplay = true
    }

    private func selectText(_ index: Int) {
        selectedTextIndex = index
        synchronizeToolbar(with: annotations[index])
        needsDisplay = true
    }

    private func synchronizeToolbar(with annotation: Annotation) {
        synchronizingToolbar = true
        toolbar.withoutPersisting {
            toolbar.color = annotation.paletteColor
            toolbar.textFont = annotation.font
            toolbar.textSize = Double(annotation.fontSize)
        }
        synchronizingToolbar = false
    }

    private func applyTextStyle() {
        guard !synchronizingToolbar, toolbar.tool == .text else { return }
        let color = NSColor(toolbar.color).usingColorSpace(.deviceRGB) ?? .red
        if let field = textField {
            field.font = toolbar.textFont.font(size: CGFloat(toolbar.textSize))
            field.textColor = color
            if let selection {
                var frame = field.frame
                frame.size.height = min(selection.height, max(28, CGFloat(toolbar.textSize) + 12))
                frame.origin.y = max(selection.minY, min(frame.minY, selection.maxY - frame.height))
                field.frame = frame
            }
        }
        guard let index = selectedTextIndex, annotations.indices.contains(index) else { return }
        let previous = annotations[index]
        guard previous.paletteColor != toolbar.color || previous.font != toolbar.textFont || previous.fontSize != CGFloat(toolbar.textSize) else { return }
        history.append(annotations)
        annotations[index].color = color
        annotations[index].paletteColor = toolbar.color
        annotations[index].font = toolbar.textFont
        annotations[index].fontSize = CGFloat(toolbar.textSize)
        setNeedsDisplay(dirtyRect(for: previous).union(dirtyRect(for: annotations[index])).intersection(bounds))
    }

    private func beginText(at point: CGPoint, editing index: Int? = nil, initialClickTime: TimeInterval? = nil) {
        guard let selection else { return }
        let minimumWidth = min(120, selection.width)
        let width = min(selection.width, max(minimumWidth, min(300, selection.maxX - point.x)))
        let height = min(selection.height, max(28, CGFloat(toolbar.textSize) + 12))
        let origin = CGPoint(
            x: max(selection.minX, min(point.x, selection.maxX - width)),
            y: max(selection.minY, min(point.y, selection.maxY - height))
        )
        let field = NSTextField(frame: CGRect(x: origin.x, y: origin.y, width: width, height: height))
        field.placeholderString = "输入文字，回车确认"
        field.font = toolbar.textFont.font(size: CGFloat(toolbar.textSize))
        field.textColor = NSColor(toolbar.color).usingColorSpace(.deviceRGB) ?? .red
        if let index { field.stringValue = annotations[index].text }
        field.backgroundColor = .white
        field.drawsBackground = true
        field.isBordered = true
        field.delegate = self
        addSubview(field)
        textField = field
        editingTextIndex = index
        if index == nil, let initialClickTime {
            textConfirmMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, self.confirmEmptyTextDoubleClick(event, initialPoint: point, initialTime: initialClickTime) else {
                    return event
                }
                return nil
            }
        }
        window?.makeFirstResponder(field)
    }

    func confirmEmptyTextDoubleClick(_ event: NSEvent, initialPoint: CGPoint, initialTime: TimeInterval) -> Bool {
        guard mode == .screenshot, event.clickCount >= 2, let window, event.window === window,
              event.timestamp >= initialTime, event.timestamp - initialTime <= NSEvent.doubleClickInterval,
              editingTextIndex == nil, let field = textField,
              field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let point = location(event)
        guard field.frame.contains(point), selection?.contains(point) == true,
              hypot(point.x - initialPoint.x, point.y - initialPoint.y) <= 5 else { return false }
        discardText()
        onFinish?()
        return true
    }

    private func removeTextConfirmMonitor() {
        if let textConfirmMonitor { NSEvent.removeMonitor(textConfirmMonitor) }
        textConfirmMonitor = nil
    }

    func prepareForClose() {
        removeTextConfirmMonitor()
    }

    private func discardText() {
        removeTextConfirmMonitor()
        let field = textField
        textField = nil
        editingTextIndex = nil
        field?.removeFromSuperview()
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        commitText()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitText()
            window?.makeFirstResponder(self)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            discardText()
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }

    private func commitText() {
        guard let field = textField else { return }
        removeTextConfirmMonitor()
        textField = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let index = editingTextIndex
        editingTextIndex = nil
        if let index, annotations.indices.contains(index) {
            if text.isEmpty {
                history.append(annotations)
                annotations.remove(at: index)
                selectedTextIndex = nil
            } else if annotations[index].text != text {
                history.append(annotations)
                annotations[index].text = text
            }
        } else if !text.isEmpty {
            history.append(annotations)
            annotations.append(Annotation(tool: .text, points: [field.frame.origin], color: field.textColor ?? .red, width: 0, text: text, paletteColor: toolbar.color, font: toolbar.textFont, fontSize: CGFloat(toolbar.textSize)))
            selectedTextIndex = annotations.count - 1
        }
        field.removeFromSuperview()
        needsDisplay = true
    }

    private func undo() {
        commitText()
        guard let previous = history.popLast() else { return }
        annotations = previous
        if let index = selectedTextIndex {
            if annotations.indices.contains(index), annotations[index].tool == .text {
                synchronizeToolbar(with: annotations[index])
            } else {
                selectedTextIndex = nil
            }
        }
        needsDisplay = true
    }

    func renderResult() throws -> (NSImage, Data) {
        commitText()
        guard let selection, selection.width >= 16, selection.height >= 16 else {
            throw XshotError.message("请先选择截图区域。")
        }
        let scale = screen.backingScaleFactor
        let pixelWidth = max(1, Int((selection.width * scale).rounded()))
        let pixelHeight = max(1, Int((selection.height * scale).rounded()))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let bitmapContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw XshotError.message("无法创建截图画布。")
        }
        let context = bitmapContext.cgContext
        NSGraphicsContext.saveGraphicsState()
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -selection.minX, y: -selection.minY)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        drawBackground()
        drawAnnotations()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]), let result = bitmap.cgImage else {
            throw XshotError.message("无法生成 PNG。")
        }
        return (NSImage(cgImage: result, size: selection.size), data)
    }
}
