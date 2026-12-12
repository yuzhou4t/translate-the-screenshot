import Foundation

/// Model discovery uses the endpoint and key currently entered in settings; never persists credentials.
struct ProviderModelCatalog {
    static func request(providerID: TranslationProviderID, endpoint: URL, apiKey: String) throws -> URLRequest {
        let chatURL = try OpenAICompatibleProvider.chatEndpoint(endpoint)
        var components = URLComponents(url: chatURL, resolvingAgainstBaseURL: false)!
        if providerID == .gemini {
            guard let range = components.path.range(of: "/models") else {
                throw TranslationProviderError.invalidEndpoint
            }
            components.path = String(components.path[..<range.lowerBound]) + "/models"
            components.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
        } else {
            guard components.path.hasSuffix("/chat/completions") else {
                throw TranslationProviderError.providerMessage("获取模型需要 Chat Completions 地址或 /v1 基础地址。")
            }
            components.path = String(components.path.dropLast("chat/completions".count)) + "models"
            components.query = nil
        }
        components.fragment = nil
        guard let url = components.url else { throw TranslationProviderError.invalidEndpoint }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if providerID == .gemini {
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        } else {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static func decode(_ data: Data, providerID: TranslationProviderID, officialOpenAI: Bool) throws -> [ModelSuggestion] {
        struct Catalog: Decodable {
            struct Entry: Decodable {
                var id: String?
                var name: String?
                var supportedGenerationMethods: [String]?
            }
            var data: [Entry]?
            var models: [Entry]?
        }
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        let entries = providerID == .gemini ? catalog.models : catalog.data
        guard let entries else { throw TranslationProviderError.invalidResponse }
        let ids = entries.compactMap { entry -> String? in
            if providerID == .gemini {
                guard entry.supportedGenerationMethods?.contains("generateContent") == true else { return nil }
                return entry.name?.replacingOccurrences(of: "models/", with: "")
            }
            guard let id = entry.id else { return nil }
            if officialOpenAI {
                let isText = id.hasPrefix("gpt-") || id.hasPrefix("o1") || id.hasPrefix("o3") || id.hasPrefix("o4")
                let otherModalities = ["audio", "realtime", "transcribe", "tts", "image", "search", "moderation"]
                guard isText, !otherModalities.contains(where: id.contains) else { return nil }
            }
            return id
        }.filter { !$0.isEmpty }
        return Set(ids).sorted().map { ModelSuggestion($0) }
    }

    static func fetch(providerID: TranslationProviderID, endpoint: URL, apiKey: String) async throws -> [ModelSuggestion] {
        let request = try request(providerID: providerID, endpoint: endpoint, apiKey: apiKey)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw TranslationProviderError.invalidResponse }
        if response.statusCode == 401 {
            throw TranslationProviderError.authenticationFailed("\(request.url?.host ?? "服务商") 鉴权失败（HTTP 401）。请填写该平台的有效 API Key；账户余额不代表密钥有效。")
        }
        if response.statusCode == 403 {
            throw TranslationProviderError.authenticationFailed("\(request.url?.host ?? "服务商") 拒绝访问（HTTP 403）。请检查 Key 权限、项目权限或地区限制。")
        }
        guard (200..<300).contains(response.statusCode) else {
            throw TranslationProviderError.providerMessage("获取模型失败（HTTP \(response.statusCode)）。请检查 Key、地址和服务商是否支持模型列表。")
        }
        return try decode(data, providerID: providerID, officialOpenAI: endpoint.host == "api.openai.com")
    }
}
