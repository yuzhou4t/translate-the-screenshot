import Foundation
import Security

enum KeychainServiceError: LocalizedError {
    case unexpectedStatus(OSStatus)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                "钥匙串错误：\(message)"
            } else {
                "钥匙串错误：\(status)"
            }
        case .invalidData:
            "无法读取钥匙串中保存的 API Key。"
        }
    }
}

final class KeychainService {
    private let service = "tts.translation-providers"
    private let userDefaults: UserDefaults
    private let cachePrefix = "tts.localSecretCache."
    private let sessionLock = NSRecursiveLock()
    private var sessionAPIKeys: [String: String] = [:]
    private let keychainReader: ((String) throws -> String?)?

    init(
        userDefaults: UserDefaults = .standard,
        keychainReader: ((String) throws -> String?)? = nil
    ) {
        self.userDefaults = userDefaults
        self.keychainReader = keychainReader
    }

    func saveAPIKey(_ apiKey: String, for providerID: TranslationProviderID) throws {
        try saveAPIKey(apiKey, account: providerID.rawValue)
    }

    func saveAPIKey(_ apiKey: String, account: String) throws {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        let data = Data(apiKey.utf8)
        let query = baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let status = try KeychainInteractionGate.perform(allowInteraction: true) {
            SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        }
        if status == errSecSuccess {
            sessionAPIKeys[account] = apiKey
            deleteCachedAPIKey(account: account)
            return
        }

        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            let addStatus = try KeychainInteractionGate.perform(allowInteraction: true) {
                SecItemAdd(addQuery as CFDictionary, nil)
            }
            guard addStatus == errSecSuccess else {
                throw KeychainServiceError.unexpectedStatus(addStatus)
            }
            sessionAPIKeys[account] = apiKey
            deleteCachedAPIKey(account: account)
            return
        }

        throw KeychainServiceError.unexpectedStatus(status)
    }

    func loadAPIKey(for providerID: TranslationProviderID) throws -> String? {
        try loadAPIKey(account: providerID.rawValue)
    }

    func loadAPIKey(account: String) throws -> String? {
        try loadAPIKey(account: account, allowInteraction: true)
    }

    func loadAPIKey(account: String, allowInteraction: Bool) throws -> String? {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if let apiKey = sessionAPIKeys[account] { return apiKey }
        let apiKey: String?
        if let keychainReader {
            apiKey = try keychainReader(account)
        } else {
            apiKey = try readStoredAPIKey(account: account, allowInteraction: allowInteraction)
        }
        if let apiKey { sessionAPIKeys[account] = apiKey }
        return apiKey
    }

    private func readStoredAPIKey(account: String, allowInteraction: Bool) throws -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        if !allowInteraction {
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
        var result: AnyObject?
        let status = try KeychainInteractionGate.perform(allowInteraction: allowInteraction) {
            SecItemCopyMatching(query as CFDictionary, &result)
        }
        if status == errSecItemNotFound {
            guard let cached = cachedAPIKey(account: account),
                  !cached.isEmpty else {
                deleteCachedAPIKey(account: account)
                return nil
            }

            // Migrate legacy data only during an explicit interactive operation.
            if allowInteraction { try saveAPIKey(cached, account: account) }
            return cached
        }

        guard status == errSecSuccess else {
            throw KeychainServiceError.unexpectedStatus(status)
        }

        guard let data = result as? Data,
              let apiKey = String(data: data, encoding: .utf8) else {
            throw KeychainServiceError.invalidData
        }

        deleteCachedAPIKey(account: account)
        return apiKey
    }

    func containsAPIKey(account: String) -> Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if sessionAPIKeys[account] != nil { return true }
        if cachedAPIKey(account: account)?.isEmpty == false {
            return true
        }
        var query = baseQuery(account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return (try? KeychainInteractionGate.perform(allowInteraction: false) {
            SecItemCopyMatching(query as CFDictionary, nil)
        }) == errSecSuccess
    }

    func deleteAPIKey(for providerID: TranslationProviderID) throws {
        try deleteAPIKey(account: providerID.rawValue)
    }

    func deleteAPIKey(account: String) throws {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        sessionAPIKeys[account] = nil
        let status = try KeychainInteractionGate.perform(allowInteraction: true) {
            SecItemDelete(baseQuery(account: account) as CFDictionary)
        }
        deleteCachedAPIKey(account: account)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainServiceError.unexpectedStatus(status)
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private func cachedAPIKey(account: String) -> String? {
        userDefaults.string(forKey: cacheKey(account: account))
    }

    private func deleteCachedAPIKey(account: String) {
        userDefaults.removeObject(forKey: cacheKey(account: account))
    }

    private func cacheKey(account: String) -> String {
        cachePrefix + Data(account.utf8).base64EncodedString()
    }
}

/// Legacy login-keychain items ignore the per-query UI policy. Serialize every
/// TTS keychain call while temporarily suppressing interaction for background work.
enum KeychainInteractionGate {
    private static let lock = NSRecursiveLock()

    static func perform<Value>(allowInteraction: Bool, _ operation: () throws -> Value) throws -> Value {
        lock.lock()
        defer { lock.unlock() }
        var previous = DarwinBoolean(false)
        let readStatus = SecKeychainGetUserInteractionAllowed(&previous)
        guard readStatus == errSecSuccess else { throw KeychainServiceError.unexpectedStatus(readStatus) }
        if !allowInteraction {
            let status = SecKeychainSetUserInteractionAllowed(false)
            guard status == errSecSuccess else { throw KeychainServiceError.unexpectedStatus(status) }
        }
        defer {
            if !allowInteraction { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        }
        return try operation()
    }
}
