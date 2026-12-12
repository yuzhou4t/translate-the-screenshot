import AppKit
import SwiftUI

@MainActor
final class InputTranslateWindowController {
    private let translationService: TranslationService
    private var window: InputTranslatePanel?

    init(translationService: TranslationService) {
        self.translationService = translationService
    }

    func show() {
        if window == nil {
            let panel = InputTranslatePanel(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.title = "输入翻译"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            let model = InputTranslateViewModel(translationService: translationService)
            panel.onDismiss = { [weak model] in model?.cancel() }
            panel.contentViewController = NSHostingController(
                rootView: InputTranslateView(
                    viewModel: model,
                    onClose: { [weak self] in
                        self?.close()
                    }
                )
            )
            panel.center()
            window = panel
        }

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.orderOut(nil)
    }
}

private final class InputTranslatePanel: NSPanel {
    var onDismiss: (() -> Void)?

    override func orderOut(_ sender: Any?) {
        onDismiss?()
        super.orderOut(sender)
    }

    override func close() {
        onDismiss?()
        super.close()
    }

    override var canBecomeKey: Bool {
        true
    }

    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }
}
