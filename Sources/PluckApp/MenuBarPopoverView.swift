import SwiftUI
import AppKit
import PasteCore

struct MenuBarPopoverView: View {
    @Bindable var appState: AppState
    let onOpenPanel: () -> Void
    let onStartScreenshot: () -> Void
    let onStartDelayedScreenshot: () -> Void
    let onOpenAnalytics: () -> Void
    let onOpenSettings: () -> Void
    let onClosePopover: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            // Top Header: Real Scheme B AppIcon + Memory + Pause Capsule
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text("Pluck")
                    .font(.system(size: 13, weight: .semibold))

                Text(String(format: "· %.0f MB", appState.memoryMB))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    if let url = URL(string: "https://github.com/manzijian/Pluck") {
                        onClosePopover()
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Image(systemName: "link")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("GitHub 项目主页")

                Button {
                    appState.togglePaused()
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(appState.isPaused ? Color.orange : Color.green)
                            .frame(width: 6, height: 6)
                        Text(appState.isPaused ? "已暂停" : "监听中")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // Style B: Sleek Dual Glass Capsules (Screenshot & Clipboard)
            HStack(spacing: 8) {
                Button {
                    onClosePopover()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(100))
                        onStartScreenshot()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.blue)
                        Text("截图")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(appState.config.screenshotShortcutDisplayString)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    onClosePopover()
                    onOpenPanel()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.indigo)
                        Text("剪贴板")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(appState.config.shortcutDisplayString)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // 4-Item Segmented Utility Strip
            HStack(spacing: 4) {
                segmentButton(title: "延时3s") {
                    onClosePopover()
                    onStartDelayedScreenshot()
                }

                segmentButton(
                    title: appState.pinnedScreenCount == 0
                        ? "贴图(0)"
                        : (appState.arePinnedScreensHidden ? "显贴图" : "贴图(\(appState.pinnedScreenCount))")
                ) {
                    appState.onToggleHidePinnedScreens?()
                }
                .contextMenu {
                    if appState.pinnedScreenCount > 0 {
                        Button(appState.arePinnedScreensHidden ? "显示全部贴图" : "隐藏全部贴图") {
                            appState.onToggleHidePinnedScreens?()
                        }
                        Button("恢复贴图可交互") {
                            appState.onResetPinnedPassthrough?()
                        }
                        Button("关闭全部贴图", role: .destructive) {
                            appState.onClearPinnedScreens?()
                        }
                    }
                }

                segmentButton(title: "看板") {
                    onClosePopover()
                    onOpenAnalytics()
                }

                segmentButton(title: "设置") {
                    onClosePopover()
                    onOpenSettings()
                }
            }
            .padding(3)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            // Recent 3 Items with Micro Thumbnail & Quick Pin
            if !appState.items.isEmpty {
                VStack(spacing: 5) {
                    ForEach(appState.items.prefix(3)) { item in
                        HStack(spacing: 8) {
                            if item.type == .image {
                                MicroThumbnailView(path: item.thumbnailPath)
                                    .frame(width: 22, height: 22)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            } else {
                                Circle()
                                    .fill(dotColor(for: item.type))
                                    .frame(width: 6, height: 6)
                                    .padding(.horizontal, 4)
                            }

                            Text(item.title.isEmpty ? item.previewText : item.title)
                                .font(.system(size: 12))
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            if item.type == .image {
                                Button("贴图") {
                                    onClosePopover()
                                    appState.pinImageToScreen(item)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            } else {
                                Text(RelativeTimeFormatter.string(for: item.lastCopiedAt))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .onTapGesture {
                            appState.copyItem(item)
                            onClosePopover()
                        }
                    }
                }
            }

            Divider().opacity(0.3)

            // Minimal Footer
            if let update = appState.availableUpdate {
                Button {
                    onClosePopover()
                    NSWorkspace.shared.open(update.htmlURL)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.blue)
                        Text("发现新版本 v\(update.version)")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        Text("前往更新")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.blue)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 12) {
                Toggle("开机自启", isOn: Binding(
                    get: { appState.config.launchAtLogin },
                    set: { appState.updateLaunchAtLogin($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5))

                Spacer()

                Button("清空") {
                    appState.clearUnpinned()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                Button("退出") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(width: 304)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear {
            appState.refreshStats()
        }
    }

    private func segmentButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func dotColor(for type: ClipboardItemType) -> Color {
        switch type {
        case .image: return .orange
        case .link: return .blue
        case .code: return .purple
        case .color: return .pink
        case .file: return .indigo
        case .text: return .green
        }
    }
}

private struct MicroThumbnailView: View {
    let path: String?
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 22, height: 22)
                    .clipped()
            } else {
                Rectangle()
                    .fill(.primary.opacity(0.08))
            }
        }
        .task(id: path) {
            guard let path else { return }
            image = await ThumbnailCache.shared.loadImageAsync(forPath: path)
        }
    }
}
