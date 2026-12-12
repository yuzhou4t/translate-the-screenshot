import AppKit
import SwiftUI

struct InputTranslateView: View {
    @StateObject var viewModel: InputTranslateViewModel
    var onClose: () -> Void

    @FocusState private var isInputFocused: Bool

    var body: some View {
        ZStack {
            TTSWindowBackground()

            VStack(alignment: .leading, spacing: 14) {
                header

                TextEditor(text: $viewModel.inputText)
                    .font(.system(size: 16))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 120, maxHeight: 180)
                    .background(TTSVisualStyle.raisedSurface.opacity(0.72))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(TTSVisualStyle.border, lineWidth: 1)
                    )
                    .focused($isInputFocused)

                controls

                Divider()

                resultArea
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .ttsGlassSurface(cornerRadius: 14)
            }
            .padding(18)
        }
        .frame(width: 640, height: 520, alignment: .topLeading)
        .tint(TTSVisualStyle.accent)
        .onAppear {
            isInputFocused = true
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("输入翻译")
                    .font(.title3.weight(.semibold))
                Text("按 Command + Enter 翻译，按 Esc 关闭")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Text("翻译方向")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("", selection: $viewModel.translationDirection) {
                ForEach(TranslationDirection.allCases) { direction in
                    Text(direction.displayName)
                        .tag(direction)
                }
            }
            .pickerStyle(.menu)
            .buttonStyle(.bordered)
            .labelsHidden()
            .frame(width: 205)

            if viewModel.translationDirection == .custom {
                TextField("目标语言", text: $viewModel.targetLanguage)
                    .frame(width: 115)
                    .accessibilityLabel("自定义目标语言")
            }
            Spacer()

            if viewModel.isTranslating {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                viewModel.translate()
            } label: {
                Label("翻译", systemImage: "arrow.right.circle")
            }
            .buttonStyle(TTSPrimaryButtonStyle())
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(!viewModel.canTranslate)
        }
    }

    @ViewBuilder
    private var resultArea: some View {
        if let errorMessage = viewModel.errorMessage {
            Text(errorMessage)
                .foregroundStyle(.red)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let item = viewModel.resultItem {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(item.providerID.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(item.mode.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                ScrollView {
                    Text(item.translatedText)
                        .font(.system(size: 16))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)

                HStack(spacing: 8) {
                    Button {
                        viewModel.copyToPasteboard(item.translatedText)
                    } label: {
                        Label("复制译文", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(TTSPrimaryButtonStyle())

                    Button {
                        viewModel.copyToPasteboard(item.sourceText)
                    } label: {
                        Label("复制原文", systemImage: "doc")
                    }
                    .buttonStyle(TTSSecondaryButtonStyle())

                    Spacer()
                }
                .controlSize(.small)
            }
        } else {
            Text("翻译结果会显示在这里")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

@MainActor
final class InputTranslateViewModel: ObservableObject {
    @Published var inputText = "" { didSet { if inputText != oldValue { invalidateResult() } } }
    @Published var targetLanguage: String { didSet { if targetLanguage != oldValue { invalidateResult() } } }
    @Published var translationDirection: TranslationDirection {
        didSet { if translationDirection != oldValue { invalidateResult() } }
    }
    @Published private(set) var resultItem: TranslationHistoryItem?
    @Published private(set) var isTranslating = false
    @Published private(set) var errorMessage: String?

    typealias Translate = @MainActor (String, String?, String) async throws -> TranslationHistoryItem
    private let request: Translate
    private var pending: Task<Void, Never>?

    convenience init(translationService: TranslationService) {
        self.init(direction: translationService.defaultTranslationDirection, target: translationService.defaultTargetLanguage) {
            text, source, target in
            try await translationService.translate(text: text, sourceLanguage: source, targetLanguage: target,
                                                   scenario: .input, mode: .input)
        }
    }

    init(direction: TranslationDirection, target: String, request: @escaping Translate) {
        targetLanguage = target
        translationDirection = direction
        self.request = request
    }

    deinit { pending?.cancel() }

    private var target: String {
        (translationDirection.targetLanguage ?? targetLanguage).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canTranslate: Bool {
        !isTranslating && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !target.isEmpty
    }

    @discardableResult
    func translate() -> Task<Void, Never>? {
        guard canTranslate else { return nil }
        isTranslating = true
        errorMessage = nil
        let source = translationDirection.sourceLanguage
        let task = Task { [weak self, request, inputText, target] in
            do {
                try Task.checkCancellation()
                let item = try await request(inputText, source, target)
                try Task.checkCancellation()
                self?.resultItem = item
            } catch {
                guard !Task.isCancelled else { return }
                if !(error is CancellationError) { self?.errorMessage = error.localizedDescription }
            }
            self?.isTranslating = false
            self?.pending = nil
        }
        pending = task
        return task
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        if isTranslating { isTranslating = false }
    }

    private func invalidateResult() {
        cancel()
        if resultItem != nil { resultItem = nil }
        if errorMessage != nil { errorMessage = nil }
    }

    func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
