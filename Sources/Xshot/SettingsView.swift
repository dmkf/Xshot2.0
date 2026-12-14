import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppDelegate

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "viewfinder")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading) {
                    Text("Xshot").font(.title2.bold())
                    Text("macOS 原生截图与录屏").foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack {
                Button("截图  ⌥A") { model.toggleCapture() }
                    .disabled(model.busy || model.isRecording)
                Button(model.isRecording ? "结束录制  ⌥W" : "准备录制  ⌥W") { model.toggleRecording() }
                    .disabled(model.busy)
                Spacer()
                Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Form {
                Section("通用") {
                    Toggle("开机自动启动", isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    if model.loginItemNeedsApproval {
                        HStack {
                            Text("系统还没有允许 Xshot 在登录时启动。")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("打开登录项设置") { model.openLoginItemsSettings() }
                        }
                    }
                    Text("开启后开机不再自动弹出设置窗口，可以从菜单栏图标打开。建议把 Xshot 放在应用程序文件夹，移动位置后需要重新设置。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("录屏") {
                    Picker("录制范围", selection: $model.area) {
                        ForEach(RecordingArea.allCases) { value in Text(value.rawValue).tag(value) }
                    }
                    .disabled(model.isRecording || model.busy)
                    Text("选择范围后，点击“开始录制”或再次按 ⌥W 开始。")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("导出格式", selection: $model.format) {
                        ForEach(OutputFormat.allCases) { value in Text(value.rawValue).tag(value) }
                    }
                    .disabled(model.isRecording || model.busy)
                    Toggle("录制系统声音（仅 MP4）", isOn: $model.systemAudio)
                        .disabled(model.format == .gif || model.isRecording || model.busy)
                    Text("GIF 不含声音；当前版本暂不支持麦克风。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("保存") {
                    HStack {
                        Text(model.outputPath).lineLimit(2).textSelection(.enabled)
                        Spacer()
                        Button("更改…") { model.chooseDirectory() }
                        Button("打开") { model.openDirectory() }
                    }
                    Toggle("截图完成后复制到剪贴板", isOn: $model.copyScreenshot)
                    if model.hasPendingScreenshot {
                        Button("重新保存截图…") { model.retryScreenshotSave() }
                    }
                }
                Section("权限与快捷键") {
                    HStack {
                        Text("屏幕录制")
                        Spacer()
                        Text(model.screenPermission ? "已授权" : "未授权")
                            .foregroundStyle(model.screenPermission ? .green : .secondary)
                        Button(model.screenPermission ? "系统设置" : "授权…") {
                            if model.screenPermission { model.openScreenSettings() }
                            else { model.requestScreenPermission() }
                        }
                        Button("刷新") { model.refreshStatus() }
                        Button("显示应用") { model.revealApp() }
                    }
                    HStack {
                        Text("全局快捷键")
                        Spacer()
                        Text(model.shortcutStatus).foregroundStyle(.secondary)
                    }
                    Text("截图和录屏需要屏幕录制权限。若系统列表中没有 Xshot，点击“+”并选择 Xshot.app；授权后如系统要求，请重新启动。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("关于") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(model.appVersion).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("开发者")
                        Spacer()
                        Text("熊志勇（xiong）").foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("官网 xshot.phpd.cn") { model.openWebsite() }
                        Button("GitHub") { model.openGitHub() }
                        Spacer()
                    }
                }
            }
            .formStyle(.grouped)
        }
        .padding(22)
        .onChange(of: model.format) { _, _ in model.savePreferences() }
        .onChange(of: model.area) { _, _ in model.savePreferences() }
        .onChange(of: model.systemAudio) { _, _ in model.savePreferences() }
        .onChange(of: model.copyScreenshot) { _, _ in model.savePreferences() }
    }
}
