import AppKit
import SwiftUI
@preconcurrency import Translation
import PasteCore

@Observable
@MainActor
final class OCRTranslateViewModel {
    var isRecognizing = false
    var isTranslating = false
    var showTranslationSection = false
    var sourceText = ""
    var translatedText = ""
    var targetLanguage: TranslationTargetLanguage = .zhHans
    var errorMessage: String?
    var translationConfig: TranslationSession.Configuration?

    func resetForOCR(autoTranslate: Bool) {
        isRecognizing = true
        isTranslating = false
        showTranslationSection = autoTranslate
        sourceText = ""
        translatedText = ""
        errorMessage = nil
        translationConfig = nil
    }

    func applyRecognizedText(_ text: String, autoTranslate: Bool) {
        isRecognizing = false
        sourceText = text
        if text.isEmpty {
            errorMessage = "未识别到文字"
            return
        }
        targetLanguage = OCRService.suggestedTargetLanguage(for: text)
        if autoTranslate {
            triggerTranslation()
        }
    }

    func startWithText(_ text: String) {
        isRecognizing = false
        isTranslating = false
        showTranslationSection = true
        sourceText = text
        translatedText = ""
        errorMessage = nil
        targetLanguage = OCRService.suggestedTargetLanguage(for: text)
        triggerTranslation()
    }

    func triggerTranslation() {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        showTranslationSection = true
        errorMessage = nil
        isTranslating = true

        if var existing = translationConfig, existing.target == targetLanguage.localeLanguage {
            existing.invalidate()
            translationConfig = existing
        } else {
            translationConfig = TranslationSession.Configuration(
                source: nil,
                target: targetLanguage.localeLanguage
            )
        }
    }

    func handleLanguageChange() {
        guard showTranslationSection else { return }
        triggerTranslation()
    }

    func clear() {
        sourceText = ""
        translatedText = ""
        errorMessage = nil
        translationConfig = nil
        isRecognizing = false
        isTranslating = false
    }
}

@MainActor
private final class KeyableOCRWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

@MainActor
final class OCRTranslateWindowController: NSObject, NSWindowDelegate {
    private let viewModel = OCRTranslateViewModel()
    private var window: NSWindow?

    func presentOCR(from image: NSImage, autoTranslate: Bool) {
        viewModel.resetForOCR(autoTranslate: autoTranslate)
        showWindow()

        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            viewModel.isRecognizing = false
            viewModel.errorMessage = "无法读取图像"
            return
        }

        Task {
            do {
                let text = try await OCRService.recognizeText(from: cgImage)
                viewModel.applyRecognizedText(text, autoTranslate: autoTranslate)
            } catch {
                viewModel.isRecognizing = false
                viewModel.errorMessage = "识别失败：\(error.localizedDescription)"
            }
        }
    }

    func presentTranslation(text: String) {
        viewModel.startWithText(text)
        showWindow()
    }

    private func showWindow() {
        let win = ensureWindow()
        win.center()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            return window
        }
        let win = KeyableOCRWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 360),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "文字识别与翻译"
        win.titlebarAppearsTransparent = true
        win.level = .floating
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = NSHostingView(rootView: OCRTranslateView(model: viewModel, onClose: { [weak win] in
            win?.close()
        }))
        self.window = win
        return win
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.clear()
        window?.contentView = nil
        window = nil
    }
}

private struct OCRTranslateView: View {
    @Bindable var model: OCRTranslateViewModel
    let onClose: () -> Void
    @State private var copiedSource = false
    @State private var copiedTranslation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top controls row
            HStack(spacing: 8) {
                Text(model.showTranslationSection ? "识别与翻译" : "文字识别")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                if model.showTranslationSection {
                    Picker("", selection: $model.targetLanguage) {
                        ForEach(TranslationTargetLanguage.allCases) { lang in
                            Text(lang.title).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 108)
                }
            }

            // Upper Card: Source / OCR Text
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("原文")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()

                    if !model.showTranslationSection {
                        Button("翻译") {
                            model.triggerTranslation()
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                        .disabled(model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button("重译") {
                            model.triggerTranslation()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    Button(copiedSource ? "已复制" : "复制原文") {
                        copyText(model.sourceText)
                        copiedSource = true
                        if !model.showTranslationSection {
                            onClose()
                            return
                        }
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedSource = false
                        }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(model.sourceText.isEmpty)
                    .keyboardShortcut(.return, modifiers: model.showTranslationSection ? [.command, .shift] : [.command])
                }

                if model.isRecognizing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在识别…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 94)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    TextEditor(text: $model.sourceText)
                        .font(.system(size: 12.5))
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(minHeight: 94, maxHeight: 140)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            // Lower Card: Translated Text (Stacked Compact)
            if model.showTranslationSection {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("译文")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(copiedTranslation ? "已复制" : "复制译文") {
                            copyText(model.translatedText)
                            copiedTranslation = true
                            onClose()
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                        .disabled(model.translatedText.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                    }

                    Group {
                        if model.isTranslating {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在翻译…")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 84)
                        } else if let err = model.errorMessage, model.translatedText.isEmpty {
                            Text(err)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 84)
                        } else {
                            ScrollView {
                                Text(model.translatedText)
                                    .font(.system(size: 13))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                            }
                            .frame(minHeight: 84, maxHeight: 140)
                        }
                    }
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            } else if let err = model.errorMessage {
                Text(err)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(minWidth: 420)
        .onChange(of: model.targetLanguage) { _, _ in
            model.handleLanguageChange()
        }
        .translationTask(model.translationConfig) { session in
            let textToTranslate = model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !textToTranslate.isEmpty else {
                await MainActor.run { model.isTranslating = false }
                return
            }
            do {
                let response = try await session.translate(textToTranslate)
                await MainActor.run {
                    model.translatedText = response.targetText
                    model.errorMessage = nil
                    model.isTranslating = false
                }
            } catch {
                await MainActor.run {
                    model.errorMessage = "翻译失败：\(error.localizedDescription)"
                    model.isTranslating = false
                }
            }
        }
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
