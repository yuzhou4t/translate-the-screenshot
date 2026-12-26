#if canImport(Testing)
@testable import TTS
import AppKit
import SwiftUI
import Synchronization
import Testing

@Suite("Screenshot pipeline")
struct ScreenshotPipelineTests {
    @Test func memoReviewSeparatesRetriesAndNeverUsesLegacySave() {
        var requests = OCRMemoRequests()
        let raw = requests.prepare("原文")
        #expect(requests.prepare("原文") == raw)
        #expect(requests.prepare("处理后") != raw)
        #expect(requests.prepare("原文") == raw)
        #expect(CaptureWire.reviewMemo != 5)
        #expect(CaptureWire.ReviewReply.opened != .alreadySaved)
    }

    @Test @MainActor func renderMemoActionIfRequested() throws {
        guard let path = ProcessInfo.processInfo.environment["TTS_OCR_PREVIEW"], !path.isEmpty else { return }
        let output = URL(fileURLWithPath: path)
        let file = output.pathExtension.lowercased() == "png" && !output.hasDirectoryPath
        let directory = file ? output.deletingLastPathComponent() : output
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func snapshot(_ view: NSView, name: String) throws -> Data {
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let target: URL
            if file {
                target = name == "ocr-linked" ? output :
                    directory.appendingPathComponent(output.deletingPathExtension().lastPathComponent + "-" + name + ".png")
            } else {
                target = directory.appendingPathComponent(name + ".png")
            }
            try png.write(to: target)
            return png
        }
        _ = NSApplication.shared
        let fixture = RecordingInstallation(url: URL(fileURLWithPath: "/synthetic/Notes.app"),
                                            fileID: 1, codeHash: Data([1]))
        let result = OCRResult(rawText: "原文", processedText: "课堂讨论记录\n整理本周学习笔记。", textBlocks: [],
                               confidence: 0.98, processingMode: .plainText)
        let panel = NSPanel(contentRect: NSRect(x: -5000, y: -5000, width: 480, height: 360),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let toolbar = ScreenshotAnnotationToolbarPanel(canCollect: false)
        var previous: Data?
        for linked in [false, true] {
            let state = RecordingAvailability(installation: linked ? fixture : nil) { nil }
            let suffix = linked ? "linked" : "standalone"
            let view = OCRResultView(availability: state, state: .result(result, sourceName: "图片 OCR"),
                                     onCopy: { _ in }, onAICleanup: { $0 }, onTranslate: { _ in },
                                     supportsAICleanup: true, onClose: {})
            let host = NSHostingView(rootView: view)
            panel.contentView = host
            let png = try snapshot(host, name: "ocr-" + suffix)
            #expect(previous != png)
            previous = png
            toolbar.setCollectionAvailable(linked)
            let content = try #require(toolbar.contentView)
            _ = try snapshot(content, name: "toolbar-" + suffix)
            let stack = try #require(content.subviews.compactMap { $0 as? NSStackView }.first)
            let buttons = stack.arrangedSubviews.compactMap { $0 as? NSButton }
            #expect(buttons.contains { $0.title == "收集" } == linked)
            #expect(buttons.contains { $0.toolTip?.contains("⌘Return") == true } == linked)
            #expect(buttons.last?.title == "复制")
            #expect(content.frame.width == (linked ? 704 : 622))
        }
        toolbar.setCollectionAvailable(false)
        #expect(!toolbar.canCollect && toolbar.frame.width == 622)

    }

    @Test @MainActor func liveToolbarTracksInstallationWithoutUsingTheClipboard() async throws {
        _ = NSApplication.shared
        let fixture = RecordingInstallation(url: URL(fileURLWithPath: "/synthetic/Notes.app"),
                                            fileID: 1, codeHash: Data([1]))
        let installed = Mutex(true)
        let availability = RecordingAvailability { installed.withLock { $0 } ? fixture : nil }
        let image = try makeTestImage()
        let rect = CGRect(x: -5000, y: -5000, width: 400, height: 80)
        let window = ScreenshotAnnotationWindow(image: image, selectionRect: rect, frozenImage: image,
                                                screenFrame: rect, availability: availability)
        defer { window.dismissEditor() }
        var collected = 0
        var copied = 0
        var cancelled = 0
        window.onCollectedImage = { _, _, _ in collected += 1 }
        window.onCopiedImage = { _, _, _ in copied += 1 }
        window.onCancelled = { cancelled += 1 }
        func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        let toolbar = try #require(window.childWindows?.compactMap { $0 as? ScreenshotAnnotationToolbarPanel }.first)
        #expect(!toolbar.canCollect && toolbar.frame.width == 622)
        try key(36, .command)
        try key(76, .command)
        #expect(collected == 0 && copied == 0)
        window.makeFirstResponder(window.contentView)
        try key(36)
        try key(53)
        #expect(copied == 1 && cancelled == 1)
        await availability.refresh()
        try key(36, .command)
        #expect(collected == 1 && copied == 1)
        #expect(toolbar.canCollect && toolbar.frame.width == 704)
        installed.withLock { $0 = false }
        await availability.refresh()
        try key(36, .command)
        #expect(collected == 1 && copied == 1)
        #expect(!toolbar.canCollect && toolbar.frame.width == 622)
        installed.withLock { $0 = true }
        await availability.refresh()
        try key(76, .command)
        #expect(collected == 2 && copied == 1)
        #expect(toolbar.canCollect && toolbar.frame.width == 704)
    }

    @Test func urlsSurviveOCRWithoutRewritingUserPlaceholders() {
        let text = "__TTS_URL_0__ https://example.com/__TTS_URL_1__ www.example.com/a?Q=93"
        #expect(OCRTextPostProcessor().process(text).text == text)
        let lines = (0..<300).map { "See https://example.com/path/\($0)" }
        let result = OCRTextPostProcessor().process(lines.joined(separator: "\n"), mode: .article)
        #expect(result.text == lines.joined(separator: " "))
    }

    @Test func paragraphBoundariesAndHyphensSurviveCleanup() {
        let raw = "Trans-\nlation with 中文 术语\n换行\n\n- https://example.org/a\n- item"
        #expect(OCRTextPostProcessor().process(raw, mode: .article).text ==
            "Translation with中文术语换行\n\n- https://example.org/a\n- item")
    }

    @Test @MainActor func unannotatedPreviewReusesCropAndFailedRedactionCannotExport() throws {
        let image = try makeTestImage()
        let crop = try #require(image.cropping(to: CGRect(x: 30, y: 30, width: 200, height: 60)))
        #expect(ScreenshotAnnotationRenderer.render(baseImage: crop, annotations: []) === crop)
        let invalid = ScreenshotAnnotation.mosaic(start: .zero, end: .zero)
        #expect(ScreenshotAnnotationRenderer.render(baseImage: crop, annotations: [invalid]) == nil)
        let mosaic = ScreenshotAnnotation.mosaic(start: .zero, end: CGPoint(x: 1, y: 1))
        let redacted = try #require(ScreenshotAnnotationRenderer.render(baseImage: crop, annotations: [mosaic]))
        #expect(redacted !== crop)
        #expect(redacted.width == crop.width)
        let cloudPayload = try VolcengineImagePayloadEncoder.encode(image: crop)
        #expect(cloudPayload.pixelWidth == crop.width)
        #expect(cloudPayload.pixelHeight == crop.height)
        #expect(cloudPayload.format == .png)
        let decoded = try #require(NSImage(data: cloudPayload.data))
        let pixels = try #require(decoded.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(pixels.width == crop.width && pixels.height == crop.height)
    }

    @Test @MainActor func visionAcceptsMemoryAndFileInputs() async throws {
        guard ProcessInfo.processInfo.environment["TTS_TEST_VISION"] == "1" else { return }
        let image = try makeTestImage()
        let service = OCRService()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let png = try #require(ScreenshotCaptureController.pngData(for: image, logicalSize: .zero))
        try png.write(to: file)
        let memory = try await service.recognizeText(from: image)
        let disk = try await service.recognizeText(from: file)
        #expect(memory.plainText.contains("Translation"))
        #expect(memory.plainText == disk.plainText)
        let snapshot = try await service.recognizeOverlaySnapshot(from: image,
            displayPointSize: CGSize(width: 400, height: 80))
        #expect(snapshot.backingScaleFactor == 2)
        #expect(snapshot.ocrObservationCount > 0)
        #expect(snapshot.layoutSnapshot?.segmentation.overlaySegments.isEmpty == false)
    }

    @MainActor private func makeTestImage() throws -> CGImage {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 160,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 800, height: 160).fill()
        ("Translation preview 2026" as NSString).draw(at: CGPoint(x: 36, y: 46), withAttributes: [
            .font: NSFont.systemFont(ofSize: 54), .foregroundColor: NSColor.black
        ])
        context.flushGraphics()
        return try #require(bitmap.cgImage)
    }
}
#endif
