import Carbon
import Foundation

final class HotKeyManager {
    private var eventHandler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    var onCapture: (() -> Void)?
    var onRecording: (() -> Void)?

    func register() throws {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard result == noErr else { return result }
            let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            switch identifier.id {
            case 1: manager.onCapture?()
            case 2: manager.onRecording?()
            default: return OSStatus(eventNotHandledErr)
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard status == noErr else { throw XshotError.message("无法安装快捷键监听器（\(status)）。") }

        do {
            try register(key: UInt32(kVK_ANSI_A), identifier: 1)
            try register(key: UInt32(kVK_ANSI_W), identifier: 2)
        } catch {
            unregister()
            throw error
        }
    }

    private func register(key: UInt32, identifier: UInt32) throws {
        var hotKey: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x58534854, id: identifier)
        let status = RegisterEventHotKey(key, UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
        guard status == noErr, let hotKey else {
            throw XshotError.message("快捷键注册失败（\(status)），请检查是否被其他应用占用。")
        }
        hotKeys.append(hotKey)
    }

    func unregister() {
        for hotKey in hotKeys { UnregisterEventHotKey(hotKey) }
        hotKeys.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
    }

    deinit { unregister() }
}
