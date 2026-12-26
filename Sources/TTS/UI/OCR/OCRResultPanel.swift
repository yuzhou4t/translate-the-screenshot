import AppKit
import SwiftUI

@MainActor
final class OCRResultPanel {
    private let translationService: TranslationService
    private let providerFactory: TranslationProviderFactory
    private let floatingPanel: FloatingTranslatePanel
    private var panel: NSPanel?
    private var hostingController: NSHostingController<OCRResultView>?
    private var localMouseDownMonitor: Any?
    private var globalMouseDownMonitor: Any?
    private let panelSize = NSSize(width: 480, height: 360)
    private var currentCancelAction: (() -> Void)?

    init(
        translationService: TranslationService,
        providerFactory: TranslationProviderFactory,
        floatingPanel: FloatingTranslatePanel
    ) {
        self.translationService = translationService
        self.providerFactory = providerFactory
        self.floatingPanel = floatingPanel
    }

    func showLoading(near point: NSPoint, onCancel: (() -> Void)? = nil) {
        currentCancelAction = onCancel
        show(state: .loading, near: point)
    }

    func showResult(_ result: OCRResult, sourceName: String, near point: NSPoint) {
        currentCancelAction = nil
        show(state: .result(result, sourceName: sourceName), near: point)
    }

    func showError(_ message: String, near point: NSPoint) {
        currentCancelAction = nil
        show(state: .error(message), near: point)
    }

    func hide() {
        currentCancelAction = nil
        panel?.orderOut(nil)
        removeDismissMonitors()
    }

    private func show(state: OCRResultPanelState, near point: NSPoint) {
        if case .result = state {
            Task { await RecordingAvailability.shared.refresh() }
        }
        let view = OCRResultView(
            state: state,
            onCopy: copyToPasteboard(_:),
            onAICleanup: performAICleanup(text:),
            onTranslate: translateText(_:),
            supportsAICleanup: true,
            onCancelLoading: currentCancelAction,
            onClose: hide
        )

        if panel == nil {
            let newPanel = NSPanel(
                contentRect: NSRect(origin: .zero, size: panelSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = true
            newPanel.level = .floating
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            newPanel.isReleasedWhenClosed = false
            newPanel.isMovableByWindowBackground = true
            panel = newPanel
        }

        if let hostingController {
            hostingController.rootView = view
        } else {
            let controller = NSHostingController(rootView: view)
            hostingController = controller
            panel?.contentViewController = controller
        }

        panel?.setFrame(NSRect(origin: origin(for: point), size: panelSize), display: true)
        panel?.orderFrontRegardless()
        installDismissMonitorsIfNeeded()
    }

    private func installDismissMonitorsIfNeeded() {
        guard localMouseDownMonitor == nil, globalMouseDownMonitor == nil else {
            return
        }

        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            Task { @MainActor in
                self?.hideIfClickIsOutsidePanel()
            }
            return event
        }

        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in
            Task { @MainActor in
                self?.hideIfClickIsOutsidePanel()
            }
        }
    }

    private func removeDismissMonitors() {
        if let localMouseDownMonitor {
            NSEvent.removeMonitor(localMouseDownMonitor)
            self.localMouseDownMonitor = nil
        }

        if let globalMouseDownMonitor {
            NSEvent.removeMonitor(globalMouseDownMonitor)
            self.globalMouseDownMonitor = nil
        }
    }

    private func hideIfClickIsOutsidePanel() {
        guard let panel, panel.isVisible else {
            removeDismissMonitors()
            return
        }

        if !panel.frame.contains(NSEvent.mouseLocation) {
            hide()
        }
    }

    private func origin(for point: NSPoint) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame else {
            return NSPoint(x: point.x + 12, y: point.y - panelSize.height - 12)
        }

        let preferred = NSPoint(x: point.x + 14, y: point.y - panelSize.height - 14)
        let x = min(max(preferred.x, visibleFrame.minX + 8), visibleFrame.maxX - panelSize.width - 8)
        let y = min(max(preferred.y, visibleFrame.minY + 8), visibleFrame.maxY - panelSize.height - 8)
        return NSPoint(x: x, y: y)
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func performAICleanup(text: String) async throws -> String {
        let item = try await translationService.translate(
            text: text,
            translationMode: .ocrCleanup,
            scenario: .ocrCleanup,
            mode: .ocr
        )
        return item.translatedText
    }

    private func translateText(_ text: String) async throws {
        let anchor = actionAnchorPoint()
        let presentationID = floatingPanel.showLoading(sourceText: text, near: anchor)

        do {
            let item = try await translationService.translate(
                text: text,
                scenario: .screenshot,
                mode: .ocrTranslate
            )
            floatingPanel.showResult(item: item, near: anchor, presentationID: presentationID)
            hide()
        } catch {
            floatingPanel.showError(error.localizedDescription, near: anchor, presentationID: presentationID)
            throw error
        }
    }

    private func actionAnchorPoint() -> NSPoint {
        guard let panel else {
            return NSEvent.mouseLocation
        }

        return NSPoint(x: panel.frame.maxX - 18, y: panel.frame.maxY - 18)
    }
}

enum OCRResultPanelState: Equatable {
    case loading
    case result(OCRResult, sourceName: String)
    case error(String)
}

struct OCRMemoRequests {
    private(set) var id = UUID()
    private var requests = [String:UUID]()
    mutating func prepare(_ text: String) -> UUID {
        id = requests[text] ?? UUID()
        requests[text] = id
        return id
    }

}

struct OCRResultView: View {
    @ObservedObject var availability: RecordingAvailability = .shared
    var state: OCRResultPanelState
    var onCopy: (String) -> Void
    var onAICleanup: (String) async throws -> String
    var onTranslate: (String) async throws -> Void
    var supportsAICleanup: Bool
    var onCancelLoading: (() -> Void)?
    var onClose: () -> Void
    @State private var displayedTextMode: OCRDisplayTextMode = .processed
    @State private var aiCleanedText: String?
    @State private var isAICleaning = false
    @State private var activeAICleanupID: UUID?
    @State private var isTranslating = false
    @State private var activeTranslationID: UUID?
    @State private var actionMessage: String?
    @State private var actionIsError = false
    @State private var requests = OCRMemoRequests()
    @State private var activeDraftAttempt: UUID?
    @State private var showingDraftFeedback = false
    private var isOpeningDraft: Bool { activeDraftAttempt != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()

            switch state {
            case .loading:
                loadingView
            case .result(let result, let sourceName):
                resultView(result, sourceName: sourceName)
            case .error(let message):
                errorView(message)
            }
        }
        .padding(16)
        .frame(width: 480, height: 360, alignment: .topLeading)
        .background(TTSWindowBackground())
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(TTSVisualStyle.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 20, y: 10)
        .tint(TTSVisualStyle.accent)
        .onChange(of: availability.installation) {
            // Ignore any late reply and keep the displayed text and retry UUIDs.
            activeDraftAttempt = nil
            if showingDraftFeedback { actionMessage = nil; showingDraftFeedback = false }
        }
        .onChange(of: state) {
            requests = OCRMemoRequests()
            activeDraftAttempt = nil
            showingDraftFeedback = false
            displayedTextMode = .processed
            aiCleanedText = nil
            isAICleaning = false
            activeAICleanupID = nil
            isTranslating = false
            activeTranslationID = nil
            actionMessage = nil
            actionIsError = false
        }
    }

    private var header: some View {
        HStack {
            Text("OCR 识别")
                .font(.headline)
            Spacer()
            if let target = availability.installation, case .result(let result, _) = state {
                let text = displayedText(for: result)
                Button {
                    let request = requests.prepare(text)
                    let attempt = UUID()
                    activeDraftAttempt = attempt
                    actionMessage = nil
                    showingDraftFeedback = false
                    Task { @MainActor in
                        let reply = await NoteCaptureClient.shared.reviewMemo(text, id: request, to: target)
                        guard requests.id == request, activeDraftAttempt == attempt else { return }
                        activeDraftAttempt = nil
                        guard availability.installation == target else { return }
                        showingDraftFeedback = true
                        switch reply {
                        case .opened:
                            onClose()
                        case .alreadySaved:
                            actionIsError = false
                            actionMessage = "这段文字已保存到 ai recording。"
                        case .busy:
                            actionIsError = true
                            actionMessage = "有一份未完成的草稿。请按 ⌥ 空格处理后再试。"
                        case .failed:
                            actionIsError = true
                            actionMessage = text.utf8.count > CaptureWire.textLimit ? "文字过长，请分段复制。" : "未打开草稿，请检查 ai recording 是否已更新。"
                        }
                    }
                } label: {
                    Label(isOpeningDraft ? "打开中…" : "存入备忘录…", systemImage: "note.text.badge.plus")
                }
                .buttonStyle(TTSSecondaryButtonStyle())
                .disabled(isOpeningDraft || isAICleaning || isTranslating || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("在 ai recording 中编辑并确认保存当前文字，保留剪贴板")
            }
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 26, height: 26)
                    .background(TTSVisualStyle.controlSurface, in: Circle())
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
    }

    private var loadingView: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("正在识别截图文字...")
                .foregroundStyle(.secondary)

            if let onCancelLoading {
                Button {
                    onCancelLoading()
                } label: {
                    Label("停止任务", systemImage: "stop.fill")
                }
                .buttonStyle(TTSSecondaryButtonStyle())
                .controlSize(.small)
            }
        }
    }

    private func resultView(_ result: OCRResult, sourceName: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("置信度 \(Int(result.confidence * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(result.textBlocks.count) 个文本块")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(modeTitle(result.processingMode))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            HStack {
                Picker("", selection: $displayedTextMode) {
                    Text("处理后文本").tag(OCRDisplayTextMode.processed)
                    if aiCleanedText != nil {
                        Text("AI 修复").tag(OCRDisplayTextMode.aiCleaned)
                    }
                    Text("原始 OCR").tag(OCRDisplayTextMode.raw)
                }
                .pickerStyle(.segmented)
                .disabled(isOpeningDraft)
                .onChange(of: displayedTextMode) { actionMessage = nil }
                .frame(width: aiCleanedText == nil ? 220 : 300)

                Spacer()

                Text(displayModeTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                Text(displayedText(for: result).isEmpty ? "未识别到文字" : displayedText(for: result))
                    .font(.system(size: 15))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(TTSVisualStyle.raisedSurface.opacity(0.72))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(TTSVisualStyle.subtleBorder, lineWidth: 1)
            }

            HStack(spacing: 8) {
                Button {
                    onCopy(preferredCopyText(for: result))
                } label: {
                    Label(copyButtonTitle, systemImage: "doc.on.doc")
                }
                .buttonStyle(TTSSecondaryButtonStyle())
                .disabled(preferredCopyText(for: result).isEmpty)

                Button {
                    Task {
                        await triggerAICleanup(using: result)
                    }
                } label: {
                    if isAICleaning {
                        Label("AI 修复中...", systemImage: "sparkles")
                    } else {
                        Label("AI 修复", systemImage: "sparkles")
                    }
                }
                .buttonStyle(TTSSecondaryButtonStyle())
                .disabled(isOpeningDraft || isAICleaning || isTranslating || preferredCleanupInput(for: result).isEmpty)

                Button {
                    Task {
                        await triggerTranslate(using: result)
                    }
                } label: {
                    if isTranslating {
                        Label("翻译中...", systemImage: "arrow.right.circle")
                    } else {
                        Label("继续翻译", systemImage: "arrow.right.circle")
                    }
                }
                .buttonStyle(TTSPrimaryButtonStyle())
                .disabled(isOpeningDraft || isAICleaning || isTranslating || preferredTranslationInput(for: result).isEmpty)

                Text(sourceName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()
            }
            .controlSize(.small)

            if let actionMessage, !actionMessage.isEmpty {
                Text(actionMessage)
                    .font(.caption)
                    .foregroundStyle(actionIsError ? .red : .secondary)
                    .lineLimit(2)
            }
        }
    }

    private func errorView(_ message: String) -> some View {
        Text(message)
            .foregroundStyle(.red)
            .textSelection(.enabled)
    }

    private func displayedText(for result: OCRResult) -> String {
        switch displayedTextMode {
        case .processed:
            result.processedText
        case .aiCleaned:
            aiCleanedText ?? result.processedText
        case .raw:
            result.rawText
        }
    }

    private var displayModeTitle: String {
        switch displayedTextMode {
        case .processed:
            "当前显示：处理后文本"
        case .aiCleaned:
            "当前显示：AI 修复文本"
        case .raw:
            "当前显示：原始 OCR 文本"
        }
    }

    private var copyButtonTitle: String {
        aiCleanedText == nil ? "复制处理后文本" : "复制 AI 修复文本"
    }

    private func preferredCopyText(for result: OCRResult) -> String {
        aiCleanedText ?? result.processedText
    }

    private func preferredCleanupInput(for result: OCRResult) -> String {
        result.processedText
    }

    private func preferredTranslationInput(for result: OCRResult) -> String {
        aiCleanedText ?? result.processedText
    }

    private func triggerAICleanup(using result: OCRResult) async {
        actionMessage = nil
        showingDraftFeedback = false

        guard supportsAICleanup else {
            actionIsError = true
            actionMessage = "当前默认服务不支持 AI 修复，请切换到 AI 大模型服务。"
            return
        }

        let requestID = UUID()
        let presentationState = state
        activeAICleanupID = requestID
        isAICleaning = true
        defer {
            if activeAICleanupID == requestID {
                activeAICleanupID = nil
                isAICleaning = false
            }
        }

        do {
            let cleaned = try await onAICleanup(preferredCleanupInput(for: result))
            guard activeAICleanupID == requestID, state == presentationState else { return }
            aiCleanedText = cleaned
            displayedTextMode = .aiCleaned
            actionIsError = false
            actionMessage = "AI 修复完成。"
        } catch {
            guard activeAICleanupID == requestID, state == presentationState else { return }
            actionIsError = true
            actionMessage = error.localizedDescription
        }
    }

    private func triggerTranslate(using result: OCRResult) async {
        actionMessage = nil
        showingDraftFeedback = false
        let requestID = UUID()
        let presentationState = state
        activeTranslationID = requestID
        isTranslating = true
        defer {
            if activeTranslationID == requestID {
                activeTranslationID = nil
                isTranslating = false
            }
        }

        do {
            try await onTranslate(preferredTranslationInput(for: result))
            guard activeTranslationID == requestID, state == presentationState else { return }
            actionIsError = false
        } catch {
            guard activeTranslationID == requestID, state == presentationState else { return }
            actionIsError = true
            actionMessage = error.localizedDescription
        }
    }

    private func modeTitle(_ mode: OCRTextProcessingMode) -> String {
        switch mode {
        case .plainText:
            "纯文本整理"
        case .article:
            "文章整理"
        case .code:
            "代码整理"
        case .markdown:
            "Markdown 整理"
        case .auto:
            "自动整理"
        }
    }
}

private enum OCRDisplayTextMode {
    case processed
    case aiCleaned
    case raw
}
