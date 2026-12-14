import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

enum OutputFormat: String, CaseIterable, Identifiable {
    case mp4 = "MP4"
    case gif = "GIF"
    var id: String { rawValue }
}

enum RecordingArea: String, CaseIterable, Identifiable {
    case region = "选择区域"
    case display = "整个屏幕"
    var id: String { rawValue }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var format: OutputFormat = .mp4
    @Published var area: RecordingArea = .region
    @Published var systemAudio = false
    @Published var copyScreenshot = true
    @Published var isRecording = false
    @Published var busy = false
    @Published var status = "准备就绪"
    @Published var outputPath = ""
    @Published var screenPermission = false
    @Published var shortcutStatus = "未注册"
    @Published var hasPendingScreenshot = false
    @Published var launchAtLogin = false
    @Published var loginItemNeedsApproval = false

    private let store = OutputStore()
    private let hotKeys = HotKeyManager()
    private let capture = CaptureCoordinator()
    private let recorder = RecordingService()
    private let recordingIndicator = RecordingIndicator()
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var recordingTimer: Timer?
    private var recordingStartedAt: Date?
    private var toastWindow: NSPanel?
    private var pendingScreenshot: (NSImage, Data)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        loadPreferences()
        refreshStatus()
        installMenu()
        hotKeys.onCapture = { [weak self] in Task { @MainActor in self?.toggleCapture() } }
        hotKeys.onRecording = { [weak self] in Task { @MainActor in self?.toggleRecording() } }
        recorder.onUnexpectedStop = { [weak self] error in
            guard let self else { return }
            self.isRecording = false
            self.busy = false
            self.status = "录制意外停止"
            self.recordingIndicator.hide()
            self.stopTimer()
            self.updateMenu()
            self.showError(error)
        }
        do {
            try hotKeys.register()
            shortcutStatus = "已注册"
        } catch {
            shortcutStatus = error.localizedDescription
            showError(error)
        }
        if !launchAtLogin { showSettings() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeys.unregister()
        capture.cancel()
        recorder.cancel()
        recordingIndicator.hide()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshStatus()
    }

    func loadPreferences() {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: "format"), let value = OutputFormat(rawValue: saved) { format = value }
        if let saved = defaults.string(forKey: "area"), let value = RecordingArea(rawValue: saved) { area = value }
        systemAudio = defaults.bool(forKey: "systemAudio")
        copyScreenshot = defaults.object(forKey: "copyScreenshot") as? Bool ?? true
    }

    func savePreferences() {
        let defaults = UserDefaults.standard
        defaults.set(format.rawValue, forKey: "format")
        defaults.set(area.rawValue, forKey: "area")
        defaults.set(systemAudio, forKey: "systemAudio")
        defaults.set(copyScreenshot, forKey: "copyScreenshot")
        if format == .gif { systemAudio = false }
    }

    func refreshStatus() {
        screenPermission = CGPreflightScreenCaptureAccess()
        outputPath = store.displayPath
        refreshLoginItem()
    }

    func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        loginItemNeedsApproval = status == .requiresApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            refreshLoginItem()
            status = "设置开机启动失败"
            showError(XshotError.message("设置开机启动失败：\(error.localizedDescription)"))
            return
        }
        refreshLoginItem()
        if enabled && loginItemNeedsApproval {
            status = "请在系统设置的登录项中允许 Xshot"
        } else {
            status = launchAtLogin ? "已开启开机启动" : "已关闭开机启动"
        }
    }

    func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestScreenPermission() {
        if CGRequestScreenCaptureAccess() {
            refreshStatus()
        } else {
            showScreenPermissionHelp()
        }
    }

    private func showScreenPermissionHelp() {
        let alert = NSAlert()
        alert.messageText = "需要屏幕录制权限"
        alert.informativeText = "请在系统设置的「录屏与系统录音」中允许 Xshot。若列表中没有 Xshot，请点击“+”并选择 Xshot.app。授权后可能需要退出并重新打开应用。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "在访达中显示 Xshot")
        alert.addButton(withTitle: "稍后")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: openScreenSettings()
        case .alertSecondButtonReturn: revealApp()
        default: break
        }
    }

    func openScreenSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    func openWebsite() { openURL("https://xshot.phpd.cn") }

    func openGitHub() { openURL("https://github.com/dmkf/Xshot2.0") }

    private func openURL(_ string: String) {
        guard let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }

    func showAbout() {
        let alert = NSAlert()
        alert.messageText = "Xshot \(appVersion)"
        alert.informativeText = "macOS 原生截图与录屏\n开发者：熊志勇（xiong）\n官网：xshot.phpd.cn\nGitHub：github.com/dmkf/Xshot2.0"
        alert.addButton(withTitle: "打开官网")
        alert.addButton(withTitle: "GitHub")
        alert.addButton(withTitle: "关闭")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: openWebsite()
        case .alertSecondButtonReturn: openGitHub()
        default: break
        }
    }

    @discardableResult
    func chooseDirectory() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "选择保存目录"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try store.setDirectory(url)
                refreshStatus()
                return true
            } catch { showError(error) }
        }
        return false
    }

    func openDirectory() {
        do {
            _ = try store.withDirectory { url in NSWorkspace.shared.open(url) }
        } catch { showError(error) }
    }

    func retryScreenshotSave() {
        guard pendingScreenshot != nil else { return }
        guard chooseDirectory() else { return }
        savePendingScreenshot()
    }

    private func savePendingScreenshot() {
        guard let (image, data) = pendingScreenshot else { return }
        do {
            let destination = try store.save(data: data, extension: "png")
            if copyScreenshot {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            }
            pendingScreenshot = nil
            hasPendingScreenshot = false
            status = "截图已保存：\(destination.lastPathComponent)"
            updateMenu()
            showToast(status)
        } catch {
            status = "保存截图失败，可选择目录重试"
            updateMenu()
            showError(XshotError.message("截图保存失败：\(error.localizedDescription)\n截图暂存在内存中，请通过菜单或设置中的「重新保存截图」重试。"))
        }
    }

    private func requireScreenPermission() -> Bool {
        refreshStatus()
        if screenPermission { return true }
        if CGRequestScreenCaptureAccess() { refreshStatus(); return true }
        showScreenPermissionHelp()
        return false
    }

    func toggleCapture() {
        if capture.isActive {
            if capture.isScreenshot { capture.finish() }
            else { status = "请先确认或取消录屏选区" }
            return
        }
        if hasPendingScreenshot {
            showError(XshotError.message("上一次截图尚未保存，请先通过菜单或设置中的「重新保存截图」重试。"))
            return
        }
        guard !isRecording, !busy else { status = "请先结束当前操作"; return }
        guard requireScreenPermission() else { return }
        settingsWindow?.orderOut(nil)
        busy = true
        status = "准备截图…"
        Task {
            do {
                try await capture.start(mode: .screenshot) { [weak self] result in
                    guard let self else { return }
                    self.busy = false
                    switch result {
                    case .success(.image(let image, let data)):
                        self.pendingScreenshot = (image, data)
                        self.hasPendingScreenshot = true
                        self.savePendingScreenshot()
                    case .success(.region):
                        break
                    case .failure(let error):
                        self.status = "截图失败"
                        self.showError(error)
                    case .cancelled:
                        self.status = "已取消截图"
                    }
                }
                status = "拖动选择截图区域；再次按 ⌥A 完成"
            } catch {
                busy = false
                status = "截图失败"
                showError(error)
            }
        }
    }

    func toggleRecording() {
        if isRecording {
            stopRecording()
            return
        }
        if capture.isRecordingPreview {
            capture.finish()
            return
        }
        guard !busy, !capture.isActive else { status = "请先完成当前操作"; return }
        guard requireScreenPermission() else { return }
        settingsWindow?.orderOut(nil)
        let initialRegion: RecordingRegion?
        if area == .display {
            guard let region = RecordingRegion.currentDisplay() else {
                showError(XshotError.message("没有找到可录制的屏幕。"))
                return
            }
            initialRegion = region
        } else {
            initialRegion = nil
        }
        busy = true
        status = initialRegion == nil ? "拖动选择录制区域，选好后点击开始录制" : "确认屏幕范围后点击开始录制"
        Task {
            do {
                try await capture.start(mode: .recording, initialRegion: initialRegion) { [weak self] result in
                    guard let self else { return }
                    self.busy = false
                    switch result {
                    case .success(.region(let region)):
                        self.beginRecording(region)
                    case .success(.image):
                        break
                    case .failure(let error):
                        self.status = "选择录制区域失败"
                        self.showError(error)
                    case .cancelled:
                        self.status = "已取消录制"
                    }
                }
            } catch {
                busy = false
                status = "准备录制失败"
                showError(error)
            }
        }
    }

    private func beginRecording(_ region: RecordingRegion) {
        busy = true
        status = "正在启动录制…"
        let selectedFormat = format
        let audio = systemAudio && selectedFormat == .mp4
        Task {
            do {
                try await recorder.start(region: region, capturesAudio: audio)
                isRecording = true
                busy = false
                status = "录制中；按 ⌥W 结束"
                recordingIndicator.show(region: region)
                startTimer()
                updateMenu()
            } catch {
                busy = false
                status = "录制启动失败"
                showError(error)
            }
        }
    }

    private func stopRecording() {
        guard !busy else { return }
        busy = true
        status = "正在结束录制并导出…"
        recordingIndicator.hide()
        let selectedFormat = format
        Task {
            do {
                let temporaryURL = try await recorder.stop(format: selectedFormat)
                isRecording = false
                stopTimer()
                updateMenu()
                do {
                    let destination = try store.save(file: temporaryURL, extension: selectedFormat.rawValue.lowercased())
                    try? FileManager.default.removeItem(at: temporaryURL)
                    status = "录屏已保存：\(destination.lastPathComponent)"
                    showToast(status)
                    busy = false
                } catch {
                    busy = false
                    status = "保存失败，临时文件已保留"
                    showError(XshotError.message("保存失败：\(error.localizedDescription)\n临时文件保留在：\(temporaryURL.path)"))
                }
            } catch {
                isRecording = false
                busy = false
                stopTimer()
                status = "导出失败"
                updateMenu()
                showError(error)
            }
        }
    }

    private func installMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "Xshot")
        updateMenu()
    }

    private func updateMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "截图  ⌥A", action: #selector(captureAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: isRecording ? "结束录制  ⌥W" : "准备录制  ⌥W", action: #selector(recordAction), keyEquivalent: "").target = self
        if hasPendingScreenshot {
            menu.addItem(withTitle: "重新保存截图…", action: #selector(retryScreenshotAction), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "打开保存目录", action: #selector(openDirectoryAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "设置…", action: #selector(settingsAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "关于 Xshot", action: #selector(aboutAction), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Xshot", action: #selector(quitAction), keyEquivalent: "").target = self
        statusItem?.menu = menu
        statusItem?.button?.image = NSImage(systemSymbolName: isRecording ? "record.circle.fill" : "viewfinder", accessibilityDescription: isRecording ? "Xshot 录制中" : "Xshot")
        statusItem?.button?.contentTintColor = isRecording ? .systemRed : nil
        if !isRecording { statusItem?.button?.title = "" }
    }

    private func startTimer() {
        recordingStartedAt = Date()
        recordingTimer?.invalidate()
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let started = self.recordingStartedAt else { return }
                let seconds = Int(Date().timeIntervalSince(started))
                self.statusItem?.button?.title = String(format: " %02d:%02d", seconds / 60, seconds % 60)
            }
        }
    }

    private func stopTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
        recordingStartedAt = nil
        statusItem?.button?.title = ""
    }

    private func showToast(_ message: String) {
        guard let screen = NSScreen.main else { return }
        toastWindow?.orderOut(nil)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 410, height: 44), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96)
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let label = NSTextField(labelWithString: message)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.frame = NSRect(x: 12, y: 11, width: 386, height: 22)
        panel.contentView?.addSubview(label)
        panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - 205, y: screen.visibleFrame.minY + 35))
        panel.orderFrontRegardless()
        toastWindow = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak panel] in
            panel?.orderOut(nil)
            if self?.toastWindow === panel { self?.toastWindow = nil }
        }
    }

    @objc private func captureAction() { toggleCapture() }
    @objc private func recordAction() { toggleRecording() }
    @objc private func openDirectoryAction() { openDirectory() }
    @objc private func retryScreenshotAction() { retryScreenshotSave() }
    @objc private func settingsAction() { showSettings() }
    @objc private func aboutAction() { showAbout() }
    @objc private func quitAction() {
        if isRecording {
            let alert = NSAlert()
            alert.messageText = "正在录制"
            alert.informativeText = "退出会中断当前录制，且不会导出视频。请先结束录制，或确认直接退出。"
            alert.addButton(withTitle: "继续录制")
            alert.addButton(withTitle: "直接退出")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        } else if hasPendingScreenshot {
            let alert = NSAlert()
            alert.messageText = "截图尚未保存"
            alert.informativeText = "退出会丢失未保存的截图。请先重新保存，或确认直接退出。"
            alert.addButton(withTitle: "返回")
            alert.addButton(withTitle: "直接退出")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        NSApp.terminate(nil)
    }

    func showSettings() {
        refreshStatus()
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Xshot"
            window.contentView = NSHostingView(rootView: SettingsView(model: self))
            window.minSize = NSSize(width: 540, height: 540)
            window.center()
            window.isReleasedWhenClosed = false
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func showError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert(error: error)
        alert.runModal()
    }
}
