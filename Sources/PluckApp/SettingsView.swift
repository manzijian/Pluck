import SwiftUI
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import UniformTypeIdentifiers
import PasteCore

struct SettingsView: View {
    @Bindable var appState: AppState
    @State private var copiedMCPConfig = false
    @State private var copiedMCPPath = false
    @State private var isCheckingUpdate = false
    @State private var updateStatus: UpdateCheckStatus?

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("通用", systemImage: "gearshape") }

            storageTab
                .tabItem { Label("存储", systemImage: "internaldrive") }

            privacyTab
                .tabItem { Label("隐私", systemImage: "hand.raised") }

            mcpTab
                .tabItem { Label("MCP", systemImage: "cpu") }

            aboutTab
                .tabItem { Label("关于", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 470)
        .onAppear {
            appState.refreshStats()
        }
    }

    private var generalTab: some View {
        Form {
            Section {
                HStack {
                    Text("剪贴板快捷键")
                    Spacer()
                    ShortcutRecorderButton(
                        keyCode: appState.config.shortcutKeyCode,
                        modifiers: appState.config.shortcutModifiers,
                        onChange: { code, mods in
                            appState.updateShortcut(keyCode: code, modifiers: mods)
                        }
                    )
                }

                HStack {
                    Text("截图快捷键")
                    Spacer()
                    ShortcutRecorderButton(
                        keyCode: appState.config.screenshotKeyCode,
                        modifiers: appState.config.screenshotModifiers,
                        onChange: { code, mods in
                            appState.updateScreenshotShortcut(keyCode: code, modifiers: mods)
                        }
                    )
                }

                Picker("呼出位置", selection: Binding(
                    get: { appState.config.popupPosition },
                    set: {
                        appState.config.popupPosition = $0
                        appState.saveConfig()
                    }
                )) {
                    ForEach(PopupPositionMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Toggle("复制后自动收起主面板", isOn: Binding(
                    get: { appState.config.autoCloseAfterCopy },
                    set: {
                        appState.config.autoCloseAfterCopy = $0
                        appState.saveConfig()
                    }
                ))

                Toggle("选中后自动粘贴到当前焦点", isOn: Binding(
                    get: { appState.config.autoPasteAfterSelect },
                    set: {
                        appState.config.autoPasteAfterSelect = $0
                        appState.saveConfig()
                    }
                ))

                if appState.config.autoPasteAfterSelect && !AXIsProcessTrusted() {
                    HStack(spacing: 8) {
                        Text("需要辅助功能权限")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("授权") {
                            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Picker("状态栏点击", selection: Binding(
                    get: { appState.config.menuBarClickMode },
                    set: {
                        appState.config.menuBarClickMode = $0
                        appState.saveConfig()
                    }
                )) {
                    ForEach(MenuBarClickMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Toggle("登录时启动", isOn: Binding(
                    get: { appState.config.launchAtLogin },
                    set: { appState.updateLaunchAtLogin($0) }
                ))

                Toggle("在 Dock 中显示图标", isOn: Binding(
                    get: { appState.config.showInDock },
                    set: { appState.updateShowInDock($0) }
                ))
            }

            Section {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("版本 \(UpdateChecker.currentAppVersion())")
                        if let updateStatus {
                            updateStatusLabel(updateStatus)
                        }
                    }

                    Spacer()

                    if case .updateAvailable(_, let release) = updateStatus {
                        Button("前往下载") {
                            NSWorkspace.shared.open(release.htmlURL)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button(isCheckingUpdate ? "检查中..." : "检查更新") {
                        checkUpdates()
                    }
                    .disabled(isCheckingUpdate)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func updateStatusLabel(_ status: UpdateCheckStatus) -> some View {
        switch status {
        case .upToDate:
            Text("已是最新版本")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .updateAvailable(_, let release):
            Text("发现新版本 v\(release.version)")
                .font(.caption)
                .foregroundStyle(.blue)
        case .unavailable(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func checkUpdates() {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        Task { @MainActor in
            let result = await appState.checkForUpdatesInBackground()
            updateStatus = result
            isCheckingUpdate = false
        }
    }

    private var storageTab: some View {
        Form {
            Picker("保留时间", selection: Binding(
                get: { appState.config.retentionDays },
                set: {
                    appState.config.retentionDays = $0
                    appState.saveConfig()
                    appState.pruneExpiredNow()
                }
            )) {
                ForEach(RetentionDaysOption.allCases, id: \.self) { opt in
                    Text(opt.title).tag(opt)
                }
            }

            Picker("最大条数", selection: Binding(
                get: { appState.config.maxCount },
                set: {
                    appState.config.maxCount = $0
                    appState.saveConfig()
                    appState.pruneExpiredNow()
                }
            )) {
                ForEach(RetentionMaxCountOption.allCases, id: \.self) { opt in
                    Text(opt.title).tag(opt)
                }
            }

            HStack {
                Text("本地占用")
                Spacer()
                Text("\(appState.formattedStorageUsage())（\(appState.totalCount) 条）")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("清空未置顶记录", role: .destructive) {
                    appState.clearUnpinned()
                }
            }
        }
        .formStyle(.grouped)
    }

    private var privacyTab: some View {
        Form {
            Toggle("忽略密码管理器内容", isOn: Binding(
                get: { appState.config.ignorePasswordManagers },
                set: {
                    appState.config.ignorePasswordManagers = $0
                    appState.saveConfig()
                }
            ))

            Section("应用黑名单") {
                ForEach(appState.config.blacklistBundleIDs, id: \.self) { bundleID in
                    HStack {
                        Text(bundleID)
                            .font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Button {
                            appState.config.blacklistBundleIDs.removeAll { $0 == bundleID }
                            appState.saveConfig()
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button("添加应用…") {
                    addBlacklistApp()
                }
            }
        }
        .formStyle(.grouped)
    }

    private var mcpTab: some View {
        Form {
            Toggle("启用 MCP 服务", isOn: Binding(
                get: { appState.config.mcpEnabled },
                set: {
                    appState.config.mcpEnabled = $0
                    appState.saveConfig()
                }
            ))

            Picker("读取范围", selection: Binding(
                get: { appState.config.mcpReadScope },
                set: {
                    appState.config.mcpReadScope = $0
                    appState.saveConfig()
                }
            )) {
                ForEach(MCPReadScope.allCases, id: \.self) { scope in
                    Text(scope.title).tag(scope)
                }
            }

            Toggle("敏感内容正则脱敏", isOn: Binding(
                get: { appState.config.mcpRedactSensitive },
                set: {
                    appState.config.mcpRedactSensitive = $0
                    appState.saveConfig()
                }
            ))

            Toggle("允许读取图片元数据", isOn: Binding(
                get: { appState.config.mcpAllowImages },
                set: {
                    appState.config.mcpAllowImages = $0
                    appState.saveConfig()
                }
            ))

            Toggle("允许写入剪贴板", isOn: Binding(
                get: { appState.config.mcpAllowWrite },
                set: {
                    appState.config.mcpAllowWrite = $0
                    appState.saveConfig()
                }
            ))

            Text("开启脱敏后，密码、Token、私钥及银行卡号条目不会返回给外部 AI。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Section("MCP 地址与配置") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("服务路径")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Button(copiedMCPPath ? "已复制路径" : "复制路径") {
                            copyToClipboard(mcpBinaryPath)
                            copiedMCPPath = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.8))
                                copiedMCPPath = false
                            }
                        }
                    }

                    Text(mcpBinaryPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("客户端配置 JSON")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Button(copiedMCPConfig ? "已复制 JSON" : "复制 JSON") {
                            copyToClipboard(mcpConfigJSON)
                            copiedMCPConfig = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.8))
                                copiedMCPConfig = false
                            }
                        }
                    }

                    Text(mcpConfigJSON)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .formStyle(.grouped)
    }

    private var aboutTab: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Text("Pluck")
                        .font(.title2.weight(.semibold))

                    Text("版本 \(UpdateChecker.currentAppVersion())")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Text("轻量 macOS 剪贴板、截图贴图与离线 OCR 工具")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section {
                aboutLinkRow(
                    title: "GitHub 项目主页",
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    urlString: "https://github.com/manzijian/Pluck"
                )
                aboutLinkRow(
                    title: "版本更新 (Releases)",
                    systemImage: "arrow.down.circle",
                    urlString: "https://github.com/manzijian/Pluck/releases"
                )
                aboutLinkRow(
                    title: "问题反馈 (Issues)",
                    systemImage: "exclamationmark.bubble",
                    urlString: "https://github.com/manzijian/Pluck/issues"
                )
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func aboutLinkRow(title: String, systemImage: String, urlString: String) -> some View {
        if let url = URL(string: urlString) {
            Link(destination: url) {
                HStack {
                    Label(title, systemImage: systemImage)
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var mcpBinaryPath: String {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/pluck-mcp").path
        if FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        let sibling = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("pluck-mcp").path
        return sibling ?? "pluck-mcp"
    }

    private var mcpConfigJSON: String {
        """
        {
          "mcpServers": {
            "pluck": {
              "command": "\(mcpBinaryPath)",
              "args": []
            }
          }
        }
        """
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func addBlacklistApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url,
           let bundleID = Bundle(url: url)?.bundleIdentifier {
            if !appState.config.blacklistBundleIDs.contains(bundleID) {
                appState.config.blacklistBundleIDs.append(bundleID)
                appState.saveConfig()
            }
        }
    }
}

private struct ShortcutRecorderButton: View {
    let keyCode: UInt32
    let modifiers: UInt32
    let onChange: (UInt32, UInt32) -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button(isRecording ? "按下新快捷键…" : displayText) {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        }
        .buttonStyle(.bordered)
        .onDisappear {
            stopRecording()
        }
    }

    private var displayText: String {
        var result = ""
        if (modifiers & UInt32(controlKey)) != 0 { result += "⌃" }
        if (modifiers & UInt32(optionKey)) != 0 { result += "⌥" }
        if (modifiers & UInt32(shiftKey)) != 0 { result += "⇧" }
        if (modifiers & UInt32(cmdKey)) != 0 { result += "⌘" }
        result += KeyCodeMapper.displayName(for: keyCode)
        return result
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            var carbonMods: UInt32 = 0
            let flags = event.modifierFlags
            if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
            if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
            if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
            if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }

            guard carbonMods != 0 else { return nil }
            onChange(UInt32(event.keyCode), carbonMods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
