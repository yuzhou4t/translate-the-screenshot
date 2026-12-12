#if canImport(Testing)
@testable import TTS
import AppKit
import Testing

/// Opt-in. Can also be copied unchanged to f92e057 to measure the original code.
@Suite("Interactive hot paths", .serialized)
@MainActor
struct InteractionBenchmarks {
    @Test func selectionPreview() throws {
        guard ProcessInfo.processInfo.environment["TTS_BENCHMARK"] == "1" else { return }
        let canvas = try #require(CGContext(data: nil, width: 3456, height: 2234, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        for x in 0..<3456 {
            canvas.setFillColor(red: CGFloat(x % 256) / 255, green: 0.5, blue: 0.3, alpha: 1)
            canvas.fill(CGRect(x: x, y: 0, width: 1, height: 2234))
        }
        let screen = try #require(canvas.makeImage())
        let screenFrame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let selection = CGRect(x: 100, y: 50, width: 1400, height: 900)
        let arrow = ScreenshotAnnotation.arrow(start: CGPoint(x: 0.1, y: 0.1), end: CGPoint(x: 0.7, y: 0.5))
        for annotations in [[], [arrow]] {
            var lastImage: CGImage?
            var times = [Double]()
            var checksum = 0
            for step in 0..<105 {
                let start = DispatchTime.now().uptimeNanoseconds
                autoreleasepool {
                    let frame = ScreenshotCaptureController.movedSelectionRect(selection,
                        by: CGPoint(x: step, y: step), within: screenFrame)
                    let crop = ScreenshotCaptureController.croppedFrozenScreenshot(screen,
                        screenFrame: screenFrame, selectionRect: frame)!
                    lastImage = ScreenshotAnnotationRenderer.render(baseImage: crop,
                        annotations: annotations, logicalSize: frame.size)
                    checksum += (lastImage?.width ?? 0) + (lastImage?.height ?? 0)
                }
                if step >= 5 { times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1000) }
            }
            #expect(checksum == 105 * (2800 + 1800))
            Self.report("crop+preview annotations=\(annotations.count)", times)
        }
    }

    @Test func textProcessing() throws {
        guard ProcessInfo.processInfo.environment["TTS_BENCHMARK"] == "1" else { return }
        let processor = OCRTextPostProcessor()
        for count in [12, 240] {
            let article = (0..<count).map {
                "Section \($0) 参见 https://docs.example.com/public/\($0)?a=1&b=2 for further details."
            }.joined(separator: "\n")
            var times = [Double]()
            let expected = processor.process(article).text
            for step in 0..<22 {
                let start = DispatchTime.now().uptimeNanoseconds
                let actual = processor.process(article).text
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                #expect(actual == expected)
                if step >= 2 { times.append(Double(elapsed) / 1000) }
            }
            Self.report("OCR text, URLs=\(count)", times)
        }
    }

    @Test nonisolated func overlayCacheHits() async {
        guard ProcessInfo.processInfo.environment["TTS_BENCHMARK"] == "1" else { return }
        let cache = ImageOverlayTranslationCache()
        let keys = (0..<500).map {
            ImageOverlayTranslationCache.Key(sourceText: "Example sentence number \($0).",
                targetLanguage: "zh-CN", providerID: "test", modelName: "local", translationMode: .imageOverlay)
        }
        for key in keys {
            await cache.insert(translatedText: "示例", lineTranslations: [], for: key)
        }
        var times = [Double]()
        var hits = 0
        for step in 0..<1020 {
            let start = DispatchTime.now().uptimeNanoseconds
            let entry = await cache.value(for: keys[step % keys.count])
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if entry?.translatedText == "示例" { hits += 1 }
            if step >= 20 { times.append(Double(elapsed) / 1000) }
        }
        #expect(hits == 1020)
        Self.report("overlay cache lookup, entries=500", times)
    }

    nonisolated static func report(_ name: String, _ values: [Double]) {
        let sorted = values.sorted()
        print(String(format: "TTS_BENCH %@ n=%d median=%.3f us p95=%.3f us", name, values.count,
                     sorted[values.count / 2], sorted[values.count * 95 / 100 - 1]))
    }
}
#endif
