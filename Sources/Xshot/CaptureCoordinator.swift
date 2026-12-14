import AppKit
import CoreGraphics
import ScreenCaptureKit
import SwiftUI

struct RecordingRegion {
    let displayID: CGDirectDisplayID
    let rect: CGRect
    let scale: CGFloat

    static func currentDisplay() -> RecordingRegion? {
        let location = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) ?? NSScreen.main,
              let displayID = screen.displayID else { return nil }
        return RecordingRegion(displayID: displayID, rect: CGRect(origin: .zero, size: screen.frame.size), scale: screen.backingScaleFactor)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

enum CaptureMode {
    case screenshot
    case recording
}

enum CapturePayload {
    case image(NSImage, Data)
    case region(RecordingRegion)
}

enum CaptureResult {
    case success(CapturePayload)
    case failure(Error)
    case cancelled
}

@MainActor
final class CaptureCoordinator {
    private var windows: [OverlayWindow] = []
    private var activeView: CaptureCanvas?
    private var completion: ((CaptureResult) -> Void)?
    private var mode: CaptureMode?
    var isActive: Bool { completion != nil }
    var isRecordingPreview: Bool { isActive && mode == .recording }
    var isScreenshot: Bool { isActive && mode == .screenshot }

    func start(mode: CaptureMode, initialRegion: RecordingRegion? = nil, completion: @escaping (CaptureResult) -> Void) async throws {
        guard self.completion == nil else { throw XshotError.message("已有截图正在进行。") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var captures: [(NSScreen, CGImage)] = []
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID,
                  let display = content.displays.first(where: { $0.displayID == displayID }) else { continue }
            let configuration = Self.screenshotConfiguration(for: screen)
            let ownApplications = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: ownApplications, exceptingWindows: [])
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            captures.append((screen, image))
        }
        guard !captures.isEmpty else { throw XshotError.message("无法获取屏幕画面，请检查屏幕录制权限。") }
        if let initialRegion, !captures.contains(where: { $0.0.displayID == initialRegion.displayID }) {
            throw XshotError.message("无法预览所选屏幕，请重新选择录制范围。")
        }

        self.completion = completion
        self.mode = mode
        for (screen, image) in captures {
            let window = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .popUpMenu
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.sharingType = .readOnly
            window.acceptsMouseMovedEvents = true
            window.isMovable = false
            let view = CaptureCanvas(screen: screen, image: image, mode: mode)
            view.onPickCorner = { [weak self] in
                guard let self else { return }
                let cursor = NSEvent.mouseLocation
                guard let target = self.windows.first(where: { $0.isVisible && $0.frame.contains(cursor) }),
                      let canvas = target.contentView as? CaptureCanvas else { return }
                target.makeKey()
                target.makeFirstResponder(canvas)
                canvas.pickCorner(at: canvas.convert(target.convertPoint(fromScreen: cursor), from: nil))
            }
            view.onSelection = { [weak self, weak view] _ in
                guard let self, let view else { return }
                self.activeView = view
                self.windows.filter { $0 !== view.window }.forEach { $0.orderOut(nil) }
                view.window?.makeKey()
            }
            view.onReselect = { [weak self] in
                guard let self else { return }
                self.activeView = nil
                self.showSelectionWindows()
            }
            view.onFinish = { [weak self] in self?.finish() }
            view.onCancel = { [weak self] in self?.cancel() }
            window.contentView = view
            window.initialFirstResponder = view
            windows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        showSelectionWindows()
        if let initialRegion,
           let view = windows.compactMap({ $0.contentView as? CaptureCanvas }).first(where: { $0.displayID == initialRegion.displayID }) {
            view.presentRecordingPreview(initialRegion)
        }
    }

    private func showSelectionWindows() {
        for window in windows { window.orderFrontRegardless() }
        let location = NSEvent.mouseLocation
        let target = windows.first { $0.frame.contains(location) } ?? windows.first
        guard let target else { return }
        target.makeKey()
        target.makeFirstResponder(target.contentView)
    }

    func finish() {
        guard let activeView, !activeView.isAdjustingSelection else { return }
        if mode == .recording {
            guard let region = activeView.recordingRegion else { return }
            complete(.success(.region(region)))
            return
        }
        do {
            let (image, data) = try activeView.renderResult()
            complete(.success(.image(image, data)))
        } catch {
            complete(.failure(error))
        }
    }

    static func screenshotConfiguration(for screen: NSScreen) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((screen.frame.width * screen.backingScaleFactor).rounded()))
        configuration.height = max(1, Int((screen.frame.height * screen.backingScaleFactor).rounded()))
        configuration.showsCursor = false
        return configuration
    }

    func cancel() {
        guard completion != nil else { return }
        complete(.cancelled)
    }

    private func complete(_ result: CaptureResult) {
        let callback = completion
        completion = nil
        mode = nil
        activeView = nil
        for window in windows {
            (window.contentView as? CaptureCanvas)?.prepareForClose()
            window.orderOut(nil)
        }
        windows.removeAll()
        callback?(result)
    }
}

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select = "选区"
    case line = "直线"
    case arrow = "箭头"
    case rectangle = "形状"
    case text = "文字"
    case brush = "遮挡"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .select: return "arrow.up.and.down.and.arrow.left.and.right"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .text: return "character.cursor.ibeam"
        case .brush: return "paintbrush.pointed"
        }
    }
}

enum AnnotationShape: String, CaseIterable, Identifiable {
    case rectangle = "矩形"
    case roundedRectangle = "圆角矩形"
    case ellipse = "椭圆"
    case bubble = "气泡"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .rectangle: return "rectangle"
        case .roundedRectangle: return "capsule"
        case .ellipse: return "oval"
        case .bubble: return "bubble.left"
        }
    }
}

enum AnnotationFont: String, CaseIterable, Identifiable {
    case system = "系统"
    case pingFang = "苹方"
    case songti = "宋体"
    case menlo = "等宽"

    var id: String { rawValue }

    func font(size: CGFloat) -> NSFont {
        let family: String
        switch self {
        case .system: return NSFont.systemFont(ofSize: size, weight: .semibold)
        case .pingFang: family = "PingFang SC"
        case .songti: family = "Songti SC"
        case .menlo: family = "Menlo"
        }
        return NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
            ?? NSFont.systemFont(ofSize: size)
    }
}

enum AnnotationPalette: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, white, black

    var id: String { rawValue }

    var name: String {
        switch self {
        case .red: return "红色"
        case .orange: return "橙色"
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .white: return "白色"
        case .black: return "黑色"
        }
    }

    var color: Color {
        switch self {
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        case .white: return .white
        case .black: return .black
        }
    }
}

@MainActor
final class ToolbarModel: ObservableObject {
    private enum Key {
        static let tool = "annotation.tool"
        static let shape = "annotation.shape"
        static let color = "annotation.color"
        static let brushWidth = "annotation.brushWidth"
        static let lineWidth = "annotation.lineWidth"
        static let textFont = "annotation.textFont"
        static let textSize = "annotation.textSize"
    }

    private let defaults: UserDefaults
    private var suppressPersistence = false
    private(set) var lastDrawingTool: AnnotationTool
    @Published var tool: AnnotationTool {
        didSet {
            if tool != .select {
                lastDrawingTool = tool
                persist(tool.rawValue, forKey: Key.tool)
            }
            onToolChanged?()
        }
    }
    @Published var shape: AnnotationShape { didSet { persist(shape.rawValue, forKey: Key.shape) } }
    @Published var color: Color { didSet { persistTextStyle(); onTextStyleChanged?() } }
    @Published var brushWidth: Double { didSet { persist(brushWidth, forKey: Key.brushWidth) } }
    @Published var lineWidth: Double { didSet { persist(lineWidth, forKey: Key.lineWidth) } }
    @Published var textFont: AnnotationFont { didSet { persistTextStyle(); onTextStyleChanged?() } }
    @Published var textSize: Double { didSet { persistTextStyle(); onTextStyleChanged?() } }
    var onToolChanged: (() -> Void)?
    var onTextStyleChanged: (() -> Void)?
    var undo: () -> Void = {}
    var cancel: () -> Void = {}
    var finish: () -> Void = {}

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedTool = defaults.string(forKey: Key.tool).flatMap(AnnotationTool.init(rawValue:))
        let drawingTool = storedTool == .select ? nil : storedTool
        self.tool = drawingTool ?? .rectangle
        self.lastDrawingTool = drawingTool ?? .rectangle
        self.shape = defaults.string(forKey: Key.shape).flatMap(AnnotationShape.init(rawValue:)) ?? .rectangle
        self.color = (defaults.string(forKey: Key.color).flatMap(AnnotationPalette.init(rawValue:)) ?? .red).color
        self.brushWidth = Self.readNumber(defaults, key: Key.brushWidth, range: 1...40, fallback: 20)
        self.lineWidth = Self.readNumber(defaults, key: Key.lineWidth, range: 1...40, fallback: 3)
        self.textFont = defaults.string(forKey: Key.textFont).flatMap(AnnotationFont.init(rawValue:)) ?? .system
        self.textSize = Self.readNumber(defaults, key: Key.textSize, range: 12...72, fallback: 18)
    }

    func withoutPersisting(_ action: () -> Void) {
        let previous = suppressPersistence
        suppressPersistence = true
        defer { suppressPersistence = previous }
        action()
    }

    private func persist(_ value: Any, forKey key: String) {
        guard !suppressPersistence else { return }
        defaults.set(value, forKey: key)
    }

    private func persistTextStyle() {
        guard !suppressPersistence else { return }
        if let selectedColor = AnnotationPalette.allCases.first(where: { $0.color == color }) {
            defaults.set(selectedColor.rawValue, forKey: Key.color)
        }
        defaults.set(textFont.rawValue, forKey: Key.textFont)
        defaults.set(textSize, forKey: Key.textSize)
    }

    private static func readNumber(_ defaults: UserDefaults, key: String, range: ClosedRange<Double>, fallback: Double) -> Double {
        guard let number = defaults.object(forKey: key) as? NSNumber else { return fallback }
        let value = number.doubleValue
        return value.isFinite && range.contains(value) ? value : fallback
    }
}

struct CaptureToolbar: View {
    @ObservedObject var model: ToolbarModel

    private var width: Binding<Double> {
        Binding(
            get: { model.tool == .brush ? model.brushWidth : model.lineWidth },
            set: { value in
                if model.tool == .brush { model.brushWidth = value }
                else { model.lineWidth = value }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(AnnotationTool.allCases) { tool in
                    Button {
                        model.tool = tool
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: tool.symbol)
                            if tool == .text || tool == .select { Text(tool.rawValue).font(.caption) }
                        }
                        .frame(minWidth: 32, minHeight: 30)
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle())
                        .background(model.tool == tool ? Color.accentColor.opacity(0.18) : .clear)
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .help(tool == .select ? "拖动框内移动，拖动框外重选。方向键微调，按住 Shift 加快。" : tool.rawValue)
                    .accessibilityLabel(tool.rawValue)
                }
                Spacer(minLength: 8)
                Button(action: model.undo) { Image(systemName: "arrow.uturn.backward") }
                    .help("撤销").accessibilityLabel("撤销")
                Button("取消", action: model.cancel)
                Button("完成", action: model.finish)
            }
            HStack(spacing: 7) {
                if model.tool == .select {
                    Text("框内拖动 · 拖控制点缩放 · 框外重选").font(.caption)
                } else {
                    swatches
                }
                Spacer(minLength: 8)
                if model.tool == .select {
                    Text("方向键 1 px · ⇧ + 方向键 10 px").font(.caption).foregroundStyle(.secondary)
                } else if model.tool == .text {
                    Text("字号").font(.caption).foregroundStyle(.secondary)
                    Button("−") { model.textSize = max(12, model.textSize - 2) }
                        .disabled(model.textSize <= 12)
                        .help("减小字号").accessibilityLabel("减小字号")
                    Text("\(Int(model.textSize))").font(.caption.monospacedDigit()).frame(width: 24)
                    Button("+") { model.textSize = min(72, model.textSize + 2) }
                        .disabled(model.textSize >= 72)
                        .help("增大字号").accessibilityLabel("增大字号")
                } else {
                    Text("粗细").font(.caption).foregroundStyle(.secondary)
                    Slider(value: width, in: 1...40, step: 1).frame(width: 92)
                    Text("\(Int(width.wrappedValue))").font(.caption.monospacedDigit()).frame(width: 22)
                }
            }
            if model.tool == .text {
                HStack(spacing: 6) {
                    Text("字体").font(.caption).foregroundStyle(.secondary)
                    ForEach(AnnotationFont.allCases) { font in
                        Button(font.rawValue) { model.textFont = font }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(model.textFont == font ? Color.accentColor.opacity(0.18) : .clear)
                            .cornerRadius(5)
                            .accessibilityAddTraits(model.textFont == font ? .isSelected : [])
                    }
                    Spacer(minLength: 5)
                    Text("单击选中 · 双击编辑").font(.caption2).foregroundStyle(.secondary)
                }
            } else if model.tool == .rectangle {
                HStack(spacing: 8) {
                    Text("形状").font(.caption).foregroundStyle(.secondary)
                    ForEach(AnnotationShape.allCases) { shape in
                        Button {
                            model.shape = shape
                        } label: {
                            Label(shape.rawValue, systemImage: shape.symbol)
                                .font(.caption)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(model.shape == shape ? Color.accentColor.opacity(0.18) : .clear)
                                .cornerRadius(5)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(shape.rawValue)
                        .accessibilityAddTraits(model.shape == shape ? .isSelected : [])
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var swatches: some View {
        HStack(spacing: 7) {
            Text("颜色").font(.caption).foregroundStyle(.secondary)
            ForEach(AnnotationPalette.allCases) { swatch in
                Button {
                    model.color = swatch.color
                } label: {
                    Circle()
                        .fill(swatch.color)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1))
                        .padding(3)
                        .overlay(Circle().strokeBorder(model.color == swatch.color ? Color.accentColor : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .help(swatch.name)
                .accessibilityLabel(swatch.name)
                .accessibilityAddTraits(model.color == swatch.color ? .isSelected : [])
            }
        }
    }
}

struct RecordingSelectionToolbar: View {
    var reselect: () -> Void
    var cancel: () -> Void
    var start: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("确认录制区域").font(.callout.weight(.medium))
            Spacer(minLength: 8)
            Button("重新选择", action: reselect)
            Button("取消", action: cancel)
            Button("开始录制", action: start)
                .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}
