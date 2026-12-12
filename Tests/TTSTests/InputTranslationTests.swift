#if canImport(Testing)
@testable import TTS
import AppKit
import SwiftUI
import Testing

@Suite("Input translation")
struct InputTranslationTests {
    @Test func automaticDetectionUsesTheTextAndRespectsExplicitSource() {
        let provider = MyMemoryProvider()
        #expect(provider.sourceLanguageCode(from: nil, sample: "The train will arrive tomorrow morning.") == "en")
        #expect(provider.sourceLanguageCode(from: "auto", sample: "这辆火车明天上午到达。") == "zh-CN")
        #expect(provider.sourceLanguageCode(from: nil, sample: "電車は明日の朝に到着します。") == "ja")
        #expect(provider.sourceLanguageCode(from: nil, sample: "기차는 내일 아침에 도착합니다.") == "ko")
        #expect(provider.sourceLanguageCode(from: "ja", sample: "n/a") == "ja")
    }

    @Test func mixedScreenshotNeverReusesTheWrongSourceLanguage() {
        let provider = MyMemoryProvider()
        let items = [
            IdentifiedTranslationText(id: "one", text: "The train will arrive tomorrow morning."),
            IdentifiedTranslationText(id: "two", text: "这辆火车明天上午九点到达。"),
            IdentifiedTranslationText(id: "three", text: "電車は明日の朝に到着します。")
        ]
        let payloads = MyMemoryProvider.makeBatchPayloads(from: items) {
            provider.sourceLanguageCode(from: nil, sample: $0)
        }
        #expect(payloads.map(\.source) == ["en", "zh-CN", "ja"])
        #expect(payloads.flatMap(\.entries).map(\.id) == items.map(\.id))
    }

    @Test func requestPreservesSpecialCharactersAndConfiguredTimeout() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EchoTranslationURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let provider = MyMemoryProvider(urlSession: session, timeout: 17)
        let result = try await provider.translate(TranslationRequest(
            text: "C++ & coffee", sourceLanguage: "en", targetLanguage: "中文", translationMode: .fast))
        #expect(result.translatedText == "C++ & coffee / en|zh-CN / 17")
    }

    @MainActor @Test func emptyInstallUsesFreeProviderAndHonorsGlobalDirection() async throws {
        let suite = "TTSTests.InputDefaults.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = AppConfigurationStore(userDefaults: defaults)
        #expect(config.defaultProviderID == .myMemory)
        let service = makeService(config, defaults: defaults)
        config.setTranslationDirection(.japaneseToChinese)
        let model = InputTranslateViewModel(translationService: service)
        #expect(model.translationDirection == .japaneseToChinese)
        // Keep this path offline. Auto from the input window must not inherit Japanese.
        let response = try await service.translateTextOnly("这辆火车明天上午到达。", targetLanguage: "zh-CN", scenario: .input)
        #expect(response.detectedSourceLanguage == "zh-CN")
        do {
            _ = try await service.translateTextOnly(String(repeating: "文", count: 167), scenario: .input)
            Issue.record("Too-long text should provide actionable feedback")
        } catch {
            #expect(error.localizedDescription.contains("500"))
        }
    }

    @MainActor @Test func anOlderResponseCannotReplaceEditedInputOrReopenAClosedResult() async throws {
        var delayed: CheckedContinuation<Void, Never>?
        let model = InputTranslateViewModel(direction: .autoToEnglish, target: "en") { text, source, target in
            if text != "new" {
                await withCheckedContinuation { delayed = $0 }
            }
            return TranslationHistoryItem(sourceText: text, translatedText: text.uppercased(),
                providerID: .myMemory, sourceLanguage: source, targetLanguage: target, createdAt: .now, mode: .input)
        }
        #expect(!model.canTranslate)
        model.inputText = "old"
        let old = try #require(model.translate())
        #expect(model.translate() == nil)
        for _ in 0..<1000 where delayed == nil { await Task.yield() }
        try #require(delayed != nil)
        model.inputText = "new"
        let next = try #require(model.translate())
        await next.value
        delayed?.resume()
        delayed = nil
        await old.value
        #expect(model.resultItem?.translatedText == "NEW")
        #expect(!model.isTranslating)
        model.translationDirection = .custom
        #expect(model.resultItem == nil)
        model.targetLanguage = "   "
        #expect(!model.canTranslate)
        model.targetLanguage = "fr"
        model.inputText = "close"
        let closing = try #require(model.translate())
        for _ in 0..<1000 where delayed == nil { await Task.yield() }
        try #require(delayed != nil)
        model.cancel()
        delayed?.resume()
        await closing.value
        #expect(model.resultItem == nil)
        #expect(!model.isTranslating)
        #expect(model.errorMessage == nil)
    }

    @MainActor @Test func optionalFirstRunLiveTranslation() async throws {
        guard ProcessInfo.processInfo.environment["TTS_TEST_MYMEMORY"] == "1" else { return }
        let suite = "TTSTests.LiveInput.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = AppConfigurationStore(userDefaults: defaults)
        let service = makeService(config, defaults: defaults)
        let model = InputTranslateViewModel(translationService: service)
        for (text, direction, expected) in [("The train will arrive at nine tomorrow morning.", TranslationDirection.autoToChinese, "en"),
                                             ("这辆火车明天上午九点到达。", .autoToEnglish, "zh-CN")] {
            model.inputText = text
            model.translationDirection = direction
            await model.translate()?.value
            let result = try #require(model.resultItem, "Live MyMemory request failed: \(model.errorMessage ?? "no result")")
            #expect(result.providerID == .myMemory)
            #expect(result.sourceLanguage == expected)
            #expect(!result.translatedText.isEmpty && result.translatedText != text)
            print("TTS_LIVE", expected, result.targetLanguage, result.translatedText)
        }
    }

    @MainActor @Test func optionalInputWindowRender() throws {
        guard let directory = ProcessInfo.processInfo.environment["TTS_INPUT_RENDER_DIR"] else { return }
        _ = NSApplication.shared
        let model = InputTranslateViewModel(direction: .custom, target: "fr") { _, _, _ in throw CancellationError() }
        model.inputText = "The train will arrive at nine tomorrow morning."
        let view = NSHostingView(rootView: InputTranslateView(viewModel: model, onClose: {}))
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let file = URL(fileURLWithPath: directory).appendingPathComponent("input.png")
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
    }

    @MainActor private func makeService(_ config: AppConfigurationStore, defaults: UserDefaults) -> TranslationService {
        let registry = ProviderRegistry(configStore: config, keychainService: KeychainService(userDefaults: defaults))
        return TranslationService(providerFactory: TranslationProviderFactory(configurationStore: config, providerRegistry: registry))
    }
}

/// Inspect only a fixed synthetic query, without a network request.
private final class EchoTranslationURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil),
              let components = URLComponents(string: url.absoluteString.replacingOccurrences(of: "+", with: "%20")),
              let text = components.queryItems?.first(where: { $0.name == "q" })?.value,
              let pair = components.queryItems?.first(where: { $0.name == "langpair" })?.value else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let output = "\(text) / \(pair) / \(Int(request.timeoutInterval))"
        guard let data = try? JSONSerialization.data(withJSONObject: ["responseStatus": 200, "responseData": ["translatedText": output]]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
