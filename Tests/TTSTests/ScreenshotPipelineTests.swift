#if canImport(Testing)
@testable import TTS
import AppKit
import Testing

@Suite("Screenshot pipeline")
struct ScreenshotPipelineTests {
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
