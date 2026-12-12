import Foundation

struct ModelSuggestion: Identifiable, Hashable {
    var value: String
    var label: String

    var id: String { "\(value)|\(label)" }

    init(_ value: String, label: String? = nil) {
        self.value = value
        self.label = label ?? value
    }
}

enum TranslationScenario: String, Codable, Equatable {
    case selection
    case input
    case screenshot
    case ocrCleanup
    case imageOverlay
}

enum TranslationProviderID: String, Codable, CaseIterable, Identifiable {
    case appleTranslation = "apple-translation"
    case openAICompatible = "openai-compatible"
    case codexSubscription = "codex-subscription"
    case myMemory = "mymemory"
    case deepL = "deepl"
    case google = "google"
    case bing = "bing"
    case baidu = "baidu"
    case tencent = "tencent"
    case volcengine = "volcengine"
    case glm4Flash = "glm-4-flash"
    case siliconFlow = "siliconflow"
    case deepSeek = "deepseek"
    case gemini = "gemini"
    case localOCR = "local-ocr"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleTranslation:
            "Apple 本地翻译"
        case .openAICompatible:
            "OpenAI 兼容接口"
        case .codexSubscription:
            "GPT-6 Luna"
        case .myMemory:
            "MyMemory 免费测试"
        case .deepL:
            "DeepL"
        case .google:
            "Google"
        case .bing:
            "Bing"
        case .baidu:
            "百度翻译"
        case .tencent:
            "腾讯翻译"
        case .volcengine:
            "火山翻译"
        case .glm4Flash:
            "智谱 GLM"
        case .siliconFlow:
            "硅基流动"
        case .deepSeek:
            "DeepSeek"
        case .gemini:
            "Gemini"
        case .localOCR:
            "本地 OCR"
        }
    }

    var isTranslationProvider: Bool {
        switch self {
        case .appleTranslation, .openAICompatible, .codexSubscription, .myMemory, .deepL, .google, .bing, .baidu, .tencent, .volcengine, .glm4Flash, .siliconFlow, .deepSeek, .gemini:
            true
        case .localOCR:
            false
        }
    }

    var supportsTranslationModePrompts: Bool {
        switch self {
        case .openAICompatible, .codexSubscription, .glm4Flash, .siliconFlow, .deepSeek, .gemini:
            true
        case .appleTranslation, .myMemory, .deepL, .google, .bing, .baidu, .tencent, .volcengine, .localOCR:
            false
        }
    }

    var suggestedModels: [ModelSuggestion] {
        switch self {
        case .codexSubscription:
            [.init(CodexSubscriptionProvider.modelID)]
        case .openAICompatible:
            [
                .init("gpt-6-luna", label: "GPT-6 Luna · 快速 / 经济"),
                .init("gpt-6.1-terra", label: "GPT-6.1 Terra · 高效"),
                .init("gpt-6.1-sol", label: "GPT-6.1 Sol · 均衡"),
                .init("gpt-6-astra", label: "GPT-6 Astra · 高质量"),
                .init("gpt-4.1-mini", label: "gpt-4.1-mini · 旧版兼容")
            ]
        case .glm4Flash:
            [
                .init("glm-5.3-flash"),
                .init("glm-5.3-flashx"),
                .init("glm-5.3"),
                .init("glm-5.2")
            ]
        case .siliconFlow:
            [
                .init("Qwen/Qwen3.8-27B"),
                .init("zai-org/GLM-5.3-Flash"),
                .init("zai-org/GLM-5.3"),
                .init("deepseek-ai/DeepSeek-V4.1-Flash")
            ]
        case .deepSeek:
            [
                .init("deepseek-flash", label: "DeepSeek-V4.1-Flash · 当前别名"),
                .init("deepseek-v4-pro", label: "DeepSeek-V4-Pro")
            ]
        case .gemini:
            [
                .init("gemini-3.8-flash"),
                .init("gemini-3.5-flash-lite"),
                .init("gemini-4-argon")
            ]
        case .appleTranslation, .myMemory, .deepL, .google, .bing, .baidu, .tencent, .volcengine, .localOCR:
            []
        }
    }
}

enum TranslationProviderType: String, Codable, CaseIterable, Identifiable {
    case openAICompatible
    case codexSubscription
    case myMemory
    case deepL
    case google
    case bing
    case baidu
    case tencent
    case volcengine
    case glm4Flash
    case siliconFlow
    case deepSeek
    case gemini

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAICompatible:
            "OpenAI 兼容接口"
        case .codexSubscription:
            "ChatGPT 订阅"
        case .myMemory:
            "MyMemory 免费测试"
        case .deepL:
            "DeepL"
        case .google:
            "Google"
        case .bing:
            "Bing"
        case .baidu:
            "百度翻译"
        case .tencent:
            "腾讯翻译"
        case .volcengine:
            "火山翻译"
        case .glm4Flash:
            "智谱 GLM"
        case .siliconFlow:
            "硅基流动"
        case .deepSeek:
            "DeepSeek"
        case .gemini:
            "Gemini"
        }
    }
}

struct ProviderConfig: Identifiable, Codable, Equatable {
    var id: TranslationProviderID
    var displayName: String
    var type: TranslationProviderType
    var isEnabled: Bool
    var priority: Int
    var endpoint: URL?
    var apiKeyRef: String?
    var appID: String?
    var secretKey: String?
    var timeout: TimeInterval
    var model: String?
    var shouldFallbackOnAuthFailure: Bool

    var usesSecretKey: Bool {
        switch type {
        case .tencent, .baidu, .volcengine: true
        default: false
        }
    }

    var credentialAccount: String? {
        switch type {
        case .myMemory, .codexSubscription: nil
        case .tencent, .baidu, .volcengine: "\(id.rawValue).secretKey"
        default: apiKeyRef
        }
    }

    var credentialLabel: String {
        if type == .volcengine { return "Secret Access Key" }
        return usesSecretKey ? "Secret Key" : "API Key"
    }

    static let openAICompatibleDefault = ProviderConfig(
        id: .openAICompatible,
        displayName: TranslationProviderID.openAICompatible.displayName,
        type: .openAICompatible,
        isEnabled: false,
        priority: 10,
        endpoint: URL(string: "https://api.openai.com/v1/chat/completions"),
        apiKeyRef: TranslationProviderID.openAICompatible.rawValue,
        appID: nil,
        secretKey: nil,
        timeout: 30,
        model: "gpt-6-luna",
        shouldFallbackOnAuthFailure: true
    )

    static let myMemoryDefault = ProviderConfig(
        id: .myMemory,
        displayName: TranslationProviderID.myMemory.displayName,
        type: .myMemory,
        isEnabled: true,
        priority: 20,
        endpoint: URL(string: "https://api.mymemory.translated.net/get"),
        apiKeyRef: nil,
        appID: nil,
        secretKey: nil,
        timeout: 30,
        model: nil,
        shouldFallbackOnAuthFailure: true
    )

    static let codexSubscriptionDefault = ProviderConfig(
        id: .codexSubscription,
        displayName: TranslationProviderID.codexSubscription.displayName,
        type: .codexSubscription,
        isEnabled: false,
        priority: 15,
        endpoint: nil,
        apiKeyRef: nil,
        appID: nil,
        secretKey: nil,
        timeout: 45,
        model: CodexSubscriptionProvider.modelID,
        shouldFallbackOnAuthFailure: true
    )

    static func placeholder(id: TranslationProviderID, type: TranslationProviderType, priority: Int) -> ProviderConfig {
        let endpoint: URL?
        let model: String?

        switch type {
        case .deepL:
            endpoint = URL(string: "https://api-free.deepl.com/v2/translate")
            model = nil
        case .google:
            endpoint = URL(string: "https://translation.googleapis.com/language/translate/v2")
            model = nil
        case .bing:
            endpoint = URL(string: "https://api.cognitive.microsofttranslator.com/translate")
            model = nil
        case .baidu:
            endpoint = URL(string: "https://fanyi-api.baidu.com/api/trans/vip/translate")
            model = nil
        case .tencent:
            endpoint = URL(string: "https://tmt.tencentcloudapi.com")
            model = "ap-guangzhou"
        case .volcengine:
            endpoint = URL(string: "https://translate.volcengineapi.com")
            model = "cn-north-1"
        case .glm4Flash:
            endpoint = URL(string: "https://open.bigmodel.cn/api/paas/v4/chat/completions")
            model = "glm-5.3-flash"
        case .siliconFlow:
            endpoint = URL(string: "https://api.siliconflow.cn/v1/chat/completions")
            model = "Qwen/Qwen3.8-27B"
        case .deepSeek:
            endpoint = URL(string: "https://api.deepseek.com/chat/completions")
            model = "deepseek-flash"
        case .gemini:
            endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent")
            model = "gemini-3.8-flash"
        case .codexSubscription:
            endpoint = nil
            model = CodexSubscriptionProvider.modelID
        case .openAICompatible, .myMemory:
            endpoint = nil
            model = nil
        }

        return ProviderConfig(
            id: id,
            displayName: id.displayName,
            type: type,
            isEnabled: false,
            priority: priority,
            endpoint: endpoint,
            apiKeyRef: type == .codexSubscription ? nil : id.rawValue,
            appID: nil,
            secretKey: nil,
            timeout: 30,
            model: model,
            shouldFallbackOnAuthFailure: true
        )
    }
}

struct TranslationRequest: Codable, Equatable {
    var text: String
    var sourceLanguage: String?
    var targetLanguage: String
    var translationMode: TranslationMode
}

struct TranslationResponse: Codable, Equatable {
    var translatedText: String
    var providerID: TranslationProviderID
    var detectedSourceLanguage: String?
}

enum TranslationHistoryMode: String, Codable, Equatable {
    case selectedText
    case ocr
    case ocrTranslate
    case imageOverlay
    case input

    var displayName: String {
        switch self {
        case .selectedText:
            "划词翻译"
        case .ocr:
            "截图 OCR"
        case .ocrTranslate:
            "截图翻译"
        case .imageOverlay:
            "截图覆盖翻译"
        case .input:
            "输入翻译"
        }
    }
}

struct TranslationHistoryItem: Identifiable, Codable, Equatable {
    var id: UUID
    var sourceText: String
    var translatedText: String
    var providerID: TranslationProviderID
    var sourceLanguage: String?
    var targetLanguage: String
    var createdAt: Date
    var mode: TranslationHistoryMode
    var translationMode: TranslationMode

    init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        providerID: TranslationProviderID,
        sourceLanguage: String?,
        targetLanguage: String,
        createdAt: Date,
        mode: TranslationHistoryMode = .selectedText,
        translationMode: TranslationMode = .accurate
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.providerID = providerID
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.createdAt = createdAt
        self.mode = mode
        self.translationMode = translationMode
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceText
        case translatedText
        case providerID
        case sourceLanguage
        case targetLanguage
        case createdAt
        case mode
        case translationMode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        sourceText = try container.decode(String.self, forKey: .sourceText)
        translatedText = try container.decode(String.self, forKey: .translatedText)
        providerID = try container.decode(TranslationProviderID.self, forKey: .providerID)
        sourceLanguage = try container.decodeIfPresent(String.self, forKey: .sourceLanguage)
        targetLanguage = try container.decode(String.self, forKey: .targetLanguage)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        mode = try container.decodeIfPresent(TranslationHistoryMode.self, forKey: .mode) ?? .selectedText
        translationMode = try container.decodeIfPresent(TranslationMode.self, forKey: .translationMode) ?? .accurate
    }
}

struct AppConfiguration: Codable, Equatable {
    var providerID: TranslationProviderID
    var openAICompatibleEndpoint: URL
    var openAICompatibleModel: String
    var targetLanguage: String
    var translationDirection: TranslationDirection
    var providerConfigs: [ProviderConfig]
    var defaultProviderID: TranslationProviderID
    var fallbackEnabled: Bool
    var fallbackProviderID: TranslationProviderID?
    var fallbackModel: String?
    var defaultTranslationMode: TranslationMode

    static let `default` = AppConfiguration(
        providerID: .myMemory,
        openAICompatibleEndpoint: URL(string: "https://api.openai.com/v1/chat/completions")!,
        openAICompatibleModel: "gpt-6-luna",
        targetLanguage: "zh-CN",
        translationDirection: .autoToChinese,
        providerConfigs: [.openAICompatibleDefault, .codexSubscriptionDefault, .myMemoryDefault],
        defaultProviderID: .myMemory,
        fallbackEnabled: false,
        fallbackProviderID: nil,
        fallbackModel: nil,
        defaultTranslationMode: .accurate
    )

    private enum CodingKeys: String, CodingKey {
        case providerID
        case openAICompatibleEndpoint
        case openAICompatibleModel
        case targetLanguage
        case translationDirection
        case providerConfigs
        case defaultProviderID
        case fallbackEnabled
        case fallbackProviderID
        case fallbackModel
        case defaultTranslationMode
    }

    init(
        providerID: TranslationProviderID,
        openAICompatibleEndpoint: URL,
        openAICompatibleModel: String,
        targetLanguage: String,
        translationDirection: TranslationDirection,
        providerConfigs: [ProviderConfig],
        defaultProviderID: TranslationProviderID,
        fallbackEnabled: Bool,
        fallbackProviderID: TranslationProviderID?,
        fallbackModel: String?,
        defaultTranslationMode: TranslationMode
    ) {
        self.providerID = providerID
        self.openAICompatibleEndpoint = openAICompatibleEndpoint
        self.openAICompatibleModel = openAICompatibleModel
        self.targetLanguage = targetLanguage
        self.translationDirection = translationDirection
        self.providerConfigs = providerConfigs
        self.defaultProviderID = defaultProviderID
        self.fallbackEnabled = fallbackEnabled
        self.fallbackProviderID = fallbackProviderID
        self.fallbackModel = fallbackModel
        self.defaultTranslationMode = defaultTranslationMode.userSelectableFallback
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providerID = try container.decodeIfPresent(TranslationProviderID.self, forKey: .providerID) ?? AppConfiguration.default.providerID
        openAICompatibleEndpoint = try container.decodeIfPresent(URL.self, forKey: .openAICompatibleEndpoint) ?? AppConfiguration.default.openAICompatibleEndpoint
        openAICompatibleModel = try container.decodeIfPresent(String.self, forKey: .openAICompatibleModel) ?? AppConfiguration.default.openAICompatibleModel
        targetLanguage = try container.decodeIfPresent(String.self, forKey: .targetLanguage) ?? AppConfiguration.default.targetLanguage
        translationDirection = try container.decodeIfPresent(TranslationDirection.self, forKey: .translationDirection) ??
            TranslationDirection.inferred(from: targetLanguage)
        defaultProviderID = try container.decodeIfPresent(TranslationProviderID.self, forKey: .defaultProviderID) ?? providerID
        fallbackEnabled = try container.decodeIfPresent(Bool.self, forKey: .fallbackEnabled) ?? false
        fallbackProviderID = try container.decodeIfPresent(TranslationProviderID.self, forKey: .fallbackProviderID)
        fallbackModel = try container.decodeIfPresent(String.self, forKey: .fallbackModel)
        defaultTranslationMode = (
            try container.decodeIfPresent(TranslationMode.self, forKey: .defaultTranslationMode) ?? .accurate
        ).userSelectableFallback

        let decodedConfigs = try container.decodeIfPresent([ProviderConfig].self, forKey: .providerConfigs) ?? []
        providerConfigs = AppConfiguration.normalizedConfigs(
            decodedConfigs,
            providerID: providerID,
            endpoint: openAICompatibleEndpoint,
            model: openAICompatibleModel
        )
        if fallbackProviderID == defaultProviderID {
            fallbackProviderID = nil
            fallbackModel = nil
        }
    }

    static func normalizedConfigs(
        _ configs: [ProviderConfig],
        providerID: TranslationProviderID,
        endpoint: URL,
        model: String
    ) -> [ProviderConfig] {
        var next = configs

        if !next.contains(where: { $0.id == .openAICompatible }) {
            var openAI = ProviderConfig.openAICompatibleDefault
            openAI.endpoint = endpoint
            openAI.model = model
            openAI.isEnabled = providerID == .openAICompatible
            next.append(openAI)
        }

        if !next.contains(where: { $0.id == .myMemory }) {
            var myMemory = ProviderConfig.myMemoryDefault
            myMemory.isEnabled = providerID == .myMemory
            next.append(myMemory)
        }

        if !next.contains(where: { $0.id == .codexSubscription }) {
            next.append(.codexSubscriptionDefault)
        }

        let placeholders: [ProviderConfig] = [
            .placeholder(id: .deepL, type: .deepL, priority: 30),
            .placeholder(id: .google, type: .google, priority: 40),
            .placeholder(id: .bing, type: .bing, priority: 50),
            .placeholder(id: .baidu, type: .baidu, priority: 60),
            .placeholder(id: .tencent, type: .tencent, priority: 70),
            .placeholder(id: .volcengine, type: .volcengine, priority: 80),
            .placeholder(id: .glm4Flash, type: .glm4Flash, priority: 90),
            .placeholder(id: .siliconFlow, type: .siliconFlow, priority: 100),
            .placeholder(id: .deepSeek, type: .deepSeek, priority: 110),
            .placeholder(id: .gemini, type: .gemini, priority: 120)
        ]

        for placeholder in placeholders where !next.contains(where: { $0.id == placeholder.id }) {
            next.append(placeholder)
        }

        for index in next.indices {
            next[index].displayName = next[index].id.displayName
            if next[index].id == .codexSubscription {
                next[index].type = .codexSubscription
                next[index].endpoint = nil
                next[index].apiKeyRef = nil
                next[index].model = CodexSubscriptionProvider.modelID
            }
        }

        return next.sorted { $0.priority < $1.priority }
    }

}
