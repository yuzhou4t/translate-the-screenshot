#if canImport(Testing)
@testable import TTS
import Foundation
import Testing

@Suite("Provider model discovery")
struct ProviderModelCatalogTests {
    @Test func endpointsAndAuthentication() throws {
        for base in ["https://api.openai.com", "https://api.openai.com/v1/", "https://api.openai.com/v1/chat/completions"] {
            let request = try ProviderModelCatalog.request(providerID: .openAICompatible, endpoint: URL(string: base)!, apiKey: "fixture")
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/models")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            #expect(request.httpMethod == "GET")
        }
        let request = try ProviderModelCatalog.request(providerID: .gemini, endpoint: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/old:generateContent?key=stale")!, apiKey: "fixture")
        #expect(request.url?.path == "/v1beta/models")
        #expect(request.url?.query == "pageSize=1000")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "fixture")
        #expect(throws: TranslationProviderError.self) {
            try ProviderModelCatalog.request(providerID: .openAICompatible, endpoint: URL(string: "file:///tmp/test")!, apiKey: "fixture")
        }
        #expect(try OpenAICompatibleProvider.chatEndpoint(URL(string: "https://proxy.example/api/v1/")!).path == "/api/v1/chat/completions")
    }

    @Test func catalogDeduplicationAndModalityFiltering() throws {
        let data = Data(#"{"data":[{"id":"gpt-6-luna"},{"id":"gpt-6-luna"},{"id":"gpt-image-2"},{"id":"text-embedding-3-small"},{"id":"o3"}]}"#.utf8)
        let models = try ProviderModelCatalog.decode(data, providerID: .openAICompatible, officialOpenAI: true)
        #expect(models.map(\.value) == ["gpt-6-luna", "o3"])
        let gemini = Data(#"{"models":[{"name":"models/gemini-3.8-flash","supportedGenerationMethods":["generateContent"]},{"name":"models/embedding","supportedGenerationMethods":["embedContent"]}]}"#.utf8)
        #expect(try ProviderModelCatalog.decode(gemini, providerID: .gemini, officialOpenAI: false).map(\.value) == ["gemini-3.8-flash"])
        #expect(throws: TranslationProviderError.self) {
            try ProviderModelCatalog.decode(Data("{}".utf8), providerID: .openAICompatible, officialOpenAI: true)
        }
    }
}
#endif
