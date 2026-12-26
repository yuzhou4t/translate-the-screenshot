import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum ScreenshotCaptureMode {
    case clipboard
    case translate
    case translateOverlay
    case translateOverlayAPI
    case translateOverlayLocal
    case ocr
    case silentOCR

    var coordinateTranslationEngine: ImageOverlayTranslationEngine? {
        switch self {
        case .translateOverlayAPI:
            .configuredProvider
        case .translateOverlayLocal:
            .appleLocal
        case .clipboard, .translate, .translateOverlay, .ocr, .silentOCR:
            nil
        }
    }

    var usesOverlayWindow: Bool {
        self == .translateOverlay || coordinateTranslationEngine != nil
    }
}

@MainActor
final class ScreenshotCaptureController {
    private let permissionManager: PermissionManager
    private let ocrService: OCRService
    private let ocrResultPanel: OCRResultPanel
    private let translationService: TranslationService
    private let floatingPanel: FloatingTranslatePanel
    private let toastPanel: ToastPanel
    private let clipboardToastPanel: ToastPanel
    private let imageOverlayTranslationWindowController: ImageOverlayTranslationWindowController
    private let providerRegistry: ProviderRegistry
    private let policyStore: VolcengineImageTranslationPolicyStore
    private let settingsWindowController: SettingsWindowController
    private let canBeginCapture: () -> Bool
    private var overlayWindows: [ScreenshotOverlayWindow] = []
    private var annotationWindow: ScreenshotAnnotationWindow?
    private var clipboardEncodingTask: Task<Void, Never>?
    private var noteSession: NoteSession?
    private var isCapturing = false
    private var didHideSystemCursor = false
    private var activeMode: ScreenshotCaptureMode = .translate
    private var activeProcessingTask: Task<Void, Never>?
    private var activeProcessingToken: UUID?
    private var activeProcessingMode: ScreenshotCaptureMode?
    private var activeProcessingAnchorPoint: NSPoint?

    init(
        permissionManager: PermissionManager,
        ocrService: OCRService,
        ocrResultPanel: OCRResultPanel,
        translationService: TranslationService,
        floatingPanel: FloatingTranslatePanel,
        toastPanel: ToastPanel,
        clipboardToastPanel: ToastPanel,
        imageOverlayTranslationWindowController: ImageOverlayTranslationWindowController,
        providerRegistry: ProviderRegistry,
        policyStore: VolcengineImageTranslationPolicyStore,
        settingsWindowController: SettingsWindowController,
        canBeginCapture: @escaping () -> Bool = { true }
    ) {
        self.permissionManager = permissionManager
        self.ocrService = ocrService
        self.ocrResultPanel = ocrResultPanel
        self.translationService = translationService
        self.floatingPanel = floatingPanel
        self.toastPanel = toastPanel
        self.clipboardToastPanel = clipboardToastPanel
        self.imageOverlayTranslationWindowController = imageOverlayTranslationWindowController
        self.providerRegistry = providerRegistry
        self.policyStore = policyStore
        self.settingsWindowController = settingsWindowController
        self.canBeginCapture = canBeginCapture
    }

    var isCaptureInteractionActive: Bool {
        isCapturing || annotationWindow != nil
    }

    func startCapture(mode: ScreenshotCaptureMode) {
        guard canBeginCapture() else {
            let feedbackPanel = mode == .clipboard ? clipboardToastPanel : toastPanel
            feedbackPanel.show("请先结束或取消当前录屏")
            return
        }
        guard !isCapturing else {
            return
        }

        if mode != .clipboard {
            cancelActiveProcessing(showFeedback: false)
        }
        if mode.usesOverlayWindow {
            imageOverlayTranslationWindowController.cancelCurrentWork()
        }

        if mode == .translateOverlay, !prepareVolcengineImageTranslation() {
            return
        }

        guard permissionManager.isScreenRecordingTrusted else {
            permissionManager.requestScreenRecordingIfNeeded()
            permissionManager.openScreenRecordingSettings()
            let feedbackPanel = mode == .clipboard ? clipboardToastPanel : toastPanel
            feedbackPanel.show("请允许 TTS 屏幕录制，授权后重启 TTS")
            print("screenshot cancelled: screen recording permission required")
            return
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            let feedbackPanel = mode == .clipboard ? clipboardToastPanel : toastPanel
            feedbackPanel.show("没有找到可截图的显示器")
            return
        }

        isCapturing = true
        activeMode = mode
        Task { [weak self] in
            guard let self else { return }
            do {
                var excludeRecording = false
                if mode == .clipboard || mode == .ocr || mode == .silentOCR {
                    let session = await NoteCaptureClient.shared.begin(id: UUID(), clipboard: mode == .clipboard)
                    guard self.isCapturing, self.activeMode == mode else {
                        await NoteCaptureClient.shared.signal(session, operation: CaptureWire.finish)
                        return
                    }
                    self.noteSession = session
                    excludeRecording = mode != .clipboard || !session.includesWindow
                }
                let session = self.noteSession
                let frozenScreens = try await self.captureScreenSnapshots(for: screens, excludeRecording: excludeRecording)
                guard self.noteSession?.id == session?.id else { return }
                if !excludeRecording, let session {
                    await NoteCaptureClient.shared.signal(session, operation: CaptureWire.frozen)
                    guard self.noteSession?.id == session.id else { return }
                }
                guard self.isCapturing, self.activeMode == mode else { return }
                self.presentCaptureOverlays(frozenScreens)
            } catch {
                guard self.isCapturing else { return }
                self.endNoteSession()
                self.isCapturing = false
                let feedbackPanel = mode == .clipboard ? self.clipboardToastPanel : self.toastPanel
                feedbackPanel.show("无法冻结屏幕画面，请重试")
                print("screenshot freeze failed: \(error.localizedDescription)")
            }
        }
    }

    private func prepareVolcengineImageTranslation() -> Bool {
        do {
            _ = try providerRegistry.makeVolcengineImageTranslationProvider()
        } catch {
            toastPanel.show("请先配置火山翻译的 AccessKey ID 与 Secret Access Key")
            NSApp.activate(ignoringOtherApps: true)
            settingsWindowController.show(
                tab: .translationService,
                providerID: .volcengine
            )
            return false
        }

        let usage = policyStore.snapshot
        guard usage.remainingCount > 0 else {
            toastPanel.show("火山图片翻译本月安全计数已达 \(usage.limit) 张上限；可使用 API 或 Apple 坐标翻译")
            return false
        }

        guard !policyStore.hasUploadConsent else {
            return true
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "启用火山图片翻译 Beta？"
        alert.informativeText = """
        从菜单或已配置的火山快捷键启动后，框选的完整截图会上传到火山引擎进行 OCR、翻译和整图回填。

        你只需同意一次；之后再次主动启动时会直接上传。每次提交前会同步火山账号当月图片用量，并与本机保守计数取较大值；免费 100 张用完后直接阻止。失败或超时也计入本机限额。
        """
        alert.addButton(withTitle: "同意并继续")
        alert.addButton(withTitle: "取消")

        guard alert.runModal() == .alertFirstButtonReturn else {
            toastPanel.show("已取消；截图没有上传")
            return false
        }

        policyStore.grantUploadConsent()
        return true
    }

    func openImageFileOCR() {
        cancelActiveProcessing(showFeedback: false)

        let panel = NSOpenPanel()
        panel.title = "选择图片文件"
        panel.message = "选择一张图片进行 OCR 识别"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            .png,
            .jpeg,
            UTType(filenameExtension: "jpg") ?? .jpeg,
            UTType(filenameExtension: "webp") ?? .image,
            UTType(filenameExtension: "heic") ?? .heic
        ]

        NSApp.activate(ignoringOtherApps: true)

        guard panel.runModal() == .OK, let imageURL = panel.url else {
            return
        }

        let anchorPoint = NSEvent.mouseLocation
        ocrResultPanel.showLoading(
            near: anchorPoint,
            onCancel: { [weak self] in
                self?.cancelActiveWork()
            }
        )

        let taskToken = UUID()
        let task = Task { [self] in
            defer { finishActiveProcessingTask(ifMatches: taskToken) }
            do {
                let result = try await ocrService.recognizeText(from: imageURL)
                guard activeProcessingToken == taskToken, !Task.isCancelled else { return }
                guard !result.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ScreenshotCaptureError.noRecognizedText
                }
                ocrResultPanel.showResult(result, sourceName: imageURL.lastPathComponent, near: anchorPoint)
            } catch {
                guard activeProcessingToken == taskToken, !Task.isCancelled else { return }
                ocrResultPanel.showError(error.localizedDescription, near: anchorPoint)
            }
        }
        beginActiveProcessingTask(
            task,
            token: taskToken,
            mode: .ocr,
            anchorPoint: anchorPoint
        )
    }

    func cancelActiveWork() {
        let hadProcessingTask = activeProcessingTask != nil
        let didCancel = cancelActiveProcessing(showFeedback: false)
        let didCancelWindow = hadProcessingTask
            ? false
            : imageOverlayTranslationWindowController.cancelCurrentWork()
        if didCancel || didCancelWindow {
            toastPanel.show("已停止当前截图任务")
        } else {
            toastPanel.show("当前没有正在运行的截图任务")
        }
    }

    private func finishCapture(
        selectionRect: CGRect,
        frozenImage: CGImage,
        screenFrame: CGRect
    ) {
        guard isCapturing else {
            return
        }

        let mode = activeMode

        guard selectionRect.width >= 2, selectionRect.height >= 2 else {
            closeOverlays()
            print("screenshot cancelled")
            return
        }

        do {
            let image = try cropFrozenScreenshot(
                frozenImage,
                screenFrame: screenFrame,
                selectionRect: selectionRect
            )
            closeOverlays(continuing: mode == .clipboard)
            if mode == .clipboard {
                presentAnnotationEditor(
                    image: image,
                    selectionRect: selectionRect,
                    frozenImage: frozenImage,
                    screenFrame: screenFrame
                )
                return
            }

            handleScreenshot(
                image: image,
                near: NSPoint(x: selectionRect.maxX, y: selectionRect.maxY),
                mode: mode,
                captureDisplaySize: selectionRect.size
            )
        } catch {
            closeOverlays()
            let feedback = mode == .clipboard ? clipboardToastPanel : toastPanel
            feedback.show("截图失败：\(error.localizedDescription)",
                          near: NSPoint(x: selectionRect.maxX, y: selectionRect.maxY))
            print("screenshot failed: \(error.localizedDescription)")
        }
    }

    private func cancelCapture() {
        guard isCapturing else {
            return
        }

        if annotationWindow != nil {
            closeAnnotationEditor()
        } else {
            closeOverlays()
        }
        print("screenshot cancelled")
    }

    private func endNoteSession() {
        guard let session = noteSession else { return }
        noteSession = nil
        Task { await NoteCaptureClient.shared.signal(session, operation: CaptureWire.finish) }
    }

    private func closeOverlays(continuing: Bool = false) {
        if !continuing { endNoteSession() }
        overlayWindows.forEach { $0.orderOut(nil) }
        overlayWindows.removeAll()
        showSystemCursorIfNeeded()
        isCapturing = false
    }

    private func hideSystemCursor() {
        guard !didHideSystemCursor else {
            return
        }

        NSCursor.hide()
        didHideSystemCursor = true
    }

    private func showSystemCursorIfNeeded() {
        guard didHideSystemCursor else {
            return
        }

        NSCursor.unhide()
        didHideSystemCursor = false
    }

    private func handleScreenshot(
        image: CGImage,
        near point: NSPoint,
        mode: ScreenshotCaptureMode,
        captureDisplaySize: CGSize
    ) {
        guard mode != .clipboard else { return }
        if mode == .translateOverlay {
            imageOverlayTranslationWindowController.showVolcengineTranslation(
                originalImage: Self.pixelSizedImage(image),
                onUseLocalFallback: { [weak self] in
                    self?.cancelActiveProcessing(showFeedback: false)
                    self?.handleScreenshot(image: image, near: point, mode: .translateOverlayLocal,
                                           captureDisplaySize: captureDisplaySize)
                }
            )
            return
        }

        let presentationID: UUID?
        switch mode {
        case .clipboard:
            presentationID = nil
        case .translate:
            presentationID = floatingPanel.showLoading(
                sourceText: "正在识别截图文字...",
                near: point,
                onCancel: { [weak self] in
                    self?.cancelActiveWork()
                }
            )
        case .translateOverlay:
            presentationID = nil
        case .translateOverlayAPI:
            presentationID = nil
            toastPanel.showLoading(
                "正在准备 API 高质量坐标翻译...",
                near: point,
                onCancel: { [weak self] in
                    self?.cancelActiveWork()
                }
            )
        case .translateOverlayLocal:
            presentationID = nil
            toastPanel.showLoading(
                "正在准备 Apple 本地坐标翻译...",
                near: point,
                onCancel: { [weak self] in
                    self?.cancelActiveWork()
                }
            )
        case .ocr:
            presentationID = nil
            ocrResultPanel.showLoading(
                near: point,
                onCancel: { [weak self] in
                    self?.cancelActiveWork()
                }
            )
        case .silentOCR:
            presentationID = nil
            break
        }

        let taskToken = UUID()
        let task = Task { [self] in
            defer { finishActiveProcessingTask(ifMatches: taskToken) }
            guard activeProcessingToken == taskToken, !Task.isCancelled else { return }
            do {
                if let engine = mode.coordinateTranslationEngine {
                    let original = Self.pixelSizedImage(image)
                    let title = engine == .configuredProvider ? "API 高质量坐标翻译" : "Apple 本地坐标翻译"
                    toastPanel.hide()
                    imageOverlayTranslationWindowController.showProgress(
                        originalImage: original,
                        message: "正在 OCR 版式识别...",
                        title: title,
                        translationEngine: engine,
                        onCancel: { [weak self] in self?.cancelActiveWork() }
                    )
                    let snapshot = try await ocrService.recognizeOverlaySnapshot(
                        from: image, displayPointSize: captureDisplaySize
                    )
                    guard activeProcessingToken == taskToken, !Task.isCancelled else { return }
                    guard var segmentation = snapshot.layoutSnapshot?.segmentation else {
                        throw ScreenshotCaptureError.noRecognizedText
                    }
                    segmentation.overlaySegments.removeAll {
                        $0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                    guard !segmentation.overlaySegments.isEmpty else {
                        throw ScreenshotCaptureError.noRecognizedText
                    }
                    imageOverlayTranslationWindowController.show(
                        originalImage: original, ocrSnapshot: snapshot, segmentation: segmentation,
                        stage: .accurate, title: title, translationEngine: engine, autoStart: true
                    )
                    return
                }

                let result = try await ocrService.recognizeText(from: image)
                guard activeProcessingToken == taskToken, !Task.isCancelled else { return }
                let text = result.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw ScreenshotCaptureError.noRecognizedText }
                switch mode {
                case .ocr:
                    ocrResultPanel.showResult(result, sourceName: "截图", near: point)
                case .silentOCR:
                    copyToPasteboard(text)
                    toastPanel.show("已复制 OCR 文本", near: point)
                case .translate:
                    guard let presentationID else { return }
                    floatingPanel.updateLoading(sourceText: text, near: point, presentationID: presentationID)
                    let item = try await translationService.translate(
                        text: text, scenario: .screenshot, mode: .ocrTranslate
                    )
                    guard activeProcessingToken == taskToken, !Task.isCancelled else { return }
                    floatingPanel.showResult(item: item, near: point, presentationID: presentationID)
                case .clipboard, .translateOverlay, .translateOverlayAPI, .translateOverlayLocal:
                    break
                }
            } catch {
                guard activeProcessingToken == taskToken, !Task.isCancelled else { return }
                let message = error.localizedDescription
                switch mode {
                case .translate:
                    if let presentationID {
                        floatingPanel.showError(message, near: point, presentationID: presentationID)
                    }
                case .translateOverlay, .translateOverlayAPI, .translateOverlayLocal:
                    toastPanel.hide()
                    imageOverlayTranslationWindowController.showError(message)
                case .ocr:
                    ocrResultPanel.showError(message, near: point)
                case .clipboard, .silentOCR:
                    toastPanel.show(message, near: point)
                }
            }
        }
        beginActiveProcessingTask(
            task,
            token: taskToken,
            mode: mode,
            anchorPoint: point
        )
    }

    @discardableResult
    private func cancelActiveProcessing(showFeedback: Bool) -> Bool {
        let hadActiveTask = activeProcessingTask != nil
        activeProcessingTask?.cancel()
        activeProcessingTask = nil
        activeProcessingToken = nil

        if let mode = activeProcessingMode {
            switch mode {
            case .clipboard:
                break
            case .translate:
                floatingPanel.hide()
            case .translateOverlay:
                imageOverlayTranslationWindowController.cancelCurrentWork()
            case .translateOverlayAPI, .translateOverlayLocal:
                toastPanel.hide()
                imageOverlayTranslationWindowController.showCancelled()
            case .ocr:
                ocrResultPanel.hide()
            case .silentOCR:
                toastPanel.hide()
            }
        }

        let anchorPoint = activeProcessingAnchorPoint
        activeProcessingMode = nil
        activeProcessingAnchorPoint = nil

        if showFeedback, hadActiveTask {
            toastPanel.show("已停止当前截图任务", near: anchorPoint)
        }

        return hadActiveTask
    }

    private func beginActiveProcessingTask(
        _ task: Task<Void, Never>,
        token: UUID,
        mode: ScreenshotCaptureMode,
        anchorPoint: NSPoint
    ) {
        activeProcessingTask = task
        activeProcessingToken = token
        activeProcessingMode = mode
        activeProcessingAnchorPoint = anchorPoint
    }

    private func finishActiveProcessingTask(ifMatches token: UUID) {
        guard activeProcessingToken == token else {
            return
        }

        activeProcessingTask = nil
        activeProcessingToken = nil
        activeProcessingMode = nil
        activeProcessingAnchorPoint = nil
    }

    private func captureScreenSnapshots(
        for screens: [NSScreen], excludeRecording: Bool
    ) async throws -> [(screen: NSScreen, image: CGImage)] {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: true
        )
        var snapshots: [(screen: NSScreen, image: CGImage)] = []
        snapshots.reserveCapacity(screens.count)
        for screen in screens {
            guard let displayID = ScreenRecordingGeometry.displayID(for: screen),
                  let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw ScreenshotCaptureError.captureFailed
            }
            let filter = SCContentFilter(
                display: display,
                excludingApplications: excludeRecording ? content.applications.filter { $0.bundleIdentifier == RecordingInstallation.appID } : [],
                exceptingWindows: []
            )
            let configuration = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            configuration.width = Int(ceil(screen.frame.width * max(scale, 1)))
            configuration.height = Int(ceil(screen.frame.height * max(scale, 1)))
            configuration.showsCursor = false
            configuration.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
            snapshots.append((screen, image))
        }
        return snapshots
    }

    private func presentCaptureOverlays(_ frozenScreens: [(screen: NSScreen, image: CGImage)]) {
        hideSystemCursor()
        overlayWindows = frozenScreens.map { frozenScreen in
            let screen = frozenScreen.screen
            let image = frozenScreen.image
            let window = ScreenshotOverlayWindow(
                screen: screen,
                frozenImage: image
            )
            window.onFinished = { [weak self] selectionRect in
                self?.finishCapture(
                    selectionRect: selectionRect,
                    frozenImage: image,
                    screenFrame: screen.frame
                )
            }
            window.onCancelled = { [weak self] in
                self?.cancelCapture()
            }
            return window
        }

        overlayWindows.forEach { $0.orderFrontRegardless() }
        overlayWindows.forEach { $0.updateCrosshair(globalPoint: NSEvent.mouseLocation) }
        overlayWindows.first?.makeKey()
    }

    private func cropFrozenScreenshot(
        _ image: CGImage,
        screenFrame: CGRect,
        selectionRect: CGRect
    ) throws -> CGImage {
        guard let croppedImage = Self.croppedFrozenScreenshot(
            image,
            screenFrame: screenFrame,
            selectionRect: selectionRect
        ) else {
            throw ScreenshotCaptureError.captureFailed
        }
        return croppedImage
    }

    static func croppedFrozenScreenshot(
        _ image: CGImage,
        screenFrame: CGRect,
        selectionRect: CGRect
    ) -> CGImage? {
        guard let cropRect = frozenScreenshotCropRect(
            imagePixelSize: CGSize(width: image.width, height: image.height),
            screenFrame: screenFrame,
            selectionRect: selectionRect
        ) else {
            return nil
        }
        return image.cropping(to: cropRect)
    }

    static func frozenScreenshotCropRect(
        imagePixelSize: CGSize,
        screenFrame: CGRect,
        selectionRect: CGRect
    ) -> CGRect? {
        let normalizedScreen = screenFrame.standardized
        let normalizedSelection = selectionRect.standardized
        guard imagePixelSize.width.isFinite,
              imagePixelSize.height.isFinite,
              imagePixelSize.width > 0,
              imagePixelSize.height > 0,
              normalizedScreen.width.isFinite,
              normalizedScreen.height.isFinite,
              normalizedScreen.width > 0,
              normalizedScreen.height > 0 else {
            return nil
        }

        let clippedSelection = normalizedSelection.intersection(normalizedScreen)
        guard !clippedSelection.isNull,
              clippedSelection.width >= 1,
              clippedSelection.height >= 1 else {
            return nil
        }

        let scaleX = imagePixelSize.width / normalizedScreen.width
        let scaleY = imagePixelSize.height / normalizedScreen.height
        let rawMinX = (clippedSelection.minX - normalizedScreen.minX) * scaleX
        let rawMaxX = (clippedSelection.maxX - normalizedScreen.minX) * scaleX
        let rawMinY = (normalizedScreen.maxY - clippedSelection.maxY) * scaleY
        let rawMaxY = (normalizedScreen.maxY - clippedSelection.minY) * scaleY

        let minX = max(0, floor(rawMinX))
        let minY = max(0, floor(rawMinY))
        let maxX = min(imagePixelSize.width, ceil(rawMaxX))
        let maxY = min(imagePixelSize.height, ceil(rawMaxY))
        guard maxX > minX, maxY > minY else {
            return nil
        }

        return CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY
        )
    }

    static func movedSelectionRect(
        _ selectionRect: CGRect,
        by delta: CGPoint,
        within screenFrame: CGRect
    ) -> CGRect {
        let selection = selectionRect.standardized
        let screen = screenFrame.standardized
        guard selection.width > 0,
              selection.height > 0,
              screen.width > 0,
              screen.height > 0 else {
            return selection
        }

        let maximumX = max(screen.minX, screen.maxX - selection.width)
        let maximumY = max(screen.minY, screen.maxY - selection.height)
        return CGRect(
            x: min(max(selection.minX + delta.x, screen.minX), maximumX),
            y: min(max(selection.minY + delta.y, screen.minY), maximumY),
            width: selection.width,
            height: selection.height
        )
    }

    static func resizedSelectionRect(
        _ selectionRect: CGRect,
        edges: ScreenshotSelectionResizeEdges,
        by delta: CGPoint,
        within screenFrame: CGRect,
        minimumSize: CGSize = CGSize(width: 40, height: 40)
    ) -> CGRect {
        let selection = selectionRect.standardized
        let screen = screenFrame.standardized
        guard !edges.isEmpty,
              selection.width > 0,
              selection.height > 0,
              screen.width > 0,
              screen.height > 0 else {
            return selection
        }

        let minimumWidth = min(max(minimumSize.width, 1), screen.width)
        let minimumHeight = min(max(minimumSize.height, 1), screen.height)
        var minX = max(selection.minX, screen.minX)
        var maxX = min(selection.maxX, screen.maxX)
        var minY = max(selection.minY, screen.minY)
        var maxY = min(selection.maxY, screen.maxY)

        if edges.contains(.minX) {
            minX = min(max(minX + delta.x, screen.minX), maxX - minimumWidth)
        }
        if edges.contains(.maxX) {
            maxX = max(min(maxX + delta.x, screen.maxX), minX + minimumWidth)
        }
        if edges.contains(.minY) {
            minY = min(max(minY + delta.y, screen.minY), maxY - minimumHeight)
        }
        if edges.contains(.maxY) {
            maxY = max(min(maxY + delta.y, screen.maxY), minY + minimumHeight)
        }

        return CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY
        )
    }

    private static func pixelSizedImage(_ image: CGImage) -> NSImage {
        NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
    }

    private func presentAnnotationEditor(
        image: CGImage,
        selectionRect: CGRect,
        frozenImage: CGImage,
        screenFrame: CGRect
    ) {
        let window = ScreenshotAnnotationWindow(
            image: image,
            selectionRect: selectionRect,
            frozenImage: frozenImage,
            screenFrame: screenFrame
        )
        let initialAnchorPoint = NSPoint(x: selectionRect.maxX, y: selectionRect.maxY)
        window.onCopiedImage = { [weak self] image, logicalSize, finalSelectionRect in
            guard let self else {
                return
            }
            let anchorPoint = NSPoint(
                x: finalSelectionRect.maxX,
                y: finalSelectionRect.maxY
            )
            guard self.clipboardEncodingTask == nil else { return }
            let changeCount = NSPasteboard.general.changeCount
            self.clipboardEncodingTask = Task {
                let data = await Task.detached(priority: .userInitiated) {
                    Self.pngData(for: image, logicalSize: logicalSize)
                }.value
                guard !Task.isCancelled else { return }
                self.clipboardEncodingTask = nil
                guard self.annotationWindow?.stillDisplays(image) == true else {
                    self.clipboardToastPanel.show("选区或标注已变化，请重新复制", near: anchorPoint)
                    return
                }
                let pasteboard = NSPasteboard.general
                guard pasteboard.changeCount == changeCount else {
                    self.clipboardToastPanel.show("剪贴板已更新，请重新复制截图", near: anchorPoint)
                    return
                }
                guard let data, Self.copyImageToPasteboard(data) else {
                    self.clipboardToastPanel.show("复制截图失败，请重试", near: anchorPoint)
                    return
                }
                self.closeAnnotationEditor()
                self.clipboardToastPanel.show("截图已复制", near: anchorPoint)
            }
        }
        window.onCollectedImage = { [weak self, weak window] image, size, rect in
            guard let self, let window, let session = self.noteSession,
                  let target = RecordingAvailability.shared.installation,
                  self.clipboardEncodingTask == nil, !window.isCollecting else { return }
            window.isCollecting = true
            let append = session.append
            let point = NSPoint(x: rect.maxX, y: rect.maxY)
            self.clipboardEncodingTask = Task {
                let png = await Task.detached(priority: .userInitiated) {
                    Self.pngData(for: image, logicalSize: size)
                }.value
                var success = false
                if let png, !Task.isCancelled, window.stillDisplays(image) {
                    success = await NoteCaptureClient.shared.save(png, session: session, to: target)
                }
                guard self.noteSession?.id == session.id else { return }
                self.clipboardEncodingTask = nil
                window.isCollecting = false
                guard success else {
                    let message = RecordingAvailability.shared.installation == target
                        ? "收集失败，请检查 ai recording 后重试" : "收集目标已变更，截图已保留"
                    self.clipboardToastPanel.show(message, near: point)
                    return
                }
                self.closeAnnotationEditor()
                self.clipboardToastPanel.show(append ? "已追加到随手记" : "已收进随手记", near: point)
            }
        }
        window.onCopyFailed = { [weak self] in
            self?.clipboardToastPanel.show("生成标注截图失败，请重试", near: initialAnchorPoint)
        }
        window.onCancelled = { [weak self] in
            guard self?.annotationWindow?.isCollecting != true else { return }
            self?.closeAnnotationEditor()
            self?.clipboardToastPanel.show("已取消截图", near: initialAnchorPoint)
        }
        annotationWindow = window
        isCapturing = true
        window.orderFrontRegardless()
    }

    private func closeAnnotationEditor() {
        endNoteSession()
        clipboardEncodingTask?.cancel()
        clipboardEncodingTask = nil
        annotationWindow?.dismissEditor()
        annotationWindow = nil
        isCapturing = false
    }

    nonisolated static func pngData(
        for image: CGImage,
        logicalSize: CGSize
    ) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let pointWidth = logicalSize.width.isFinite && logicalSize.width > 0
            ? logicalSize.width
            : CGFloat(image.width)
        let pointHeight = logicalSize.height.isFinite && logicalSize.height > 0
            ? logicalSize.height
            : CGFloat(image.height)
        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * CGFloat(image.width) / pointWidth,
            kCGImagePropertyDPIHeight: 72 * CGFloat(image.height) / pointHeight
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    private static func copyImageToPasteboard(_ data: Data) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setData(data, forType: .png)
    }
}

private enum ScreenshotCaptureError: LocalizedError {
    case captureFailed
    case noRecognizedText

    var errorDescription: String? {
        switch self {
        case .captureFailed:
            "无法截取所选区域。"
        case .noRecognizedText:
            "没有识别到文字，请重新选择包含文字的区域。"
        }
    }
}

@MainActor
private func copyToPasteboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}
