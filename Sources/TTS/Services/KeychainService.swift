import Foundation
import Security
import LocalAuthentication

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

/// UI and background clients share only credentials that have been read or saved successfully.
final class KeychainService {
    private let userDefaults: UserDefaults
    private let cachePrefix = "tts.localSecretCache."
    private let sessionLock = NSRecursiveLock()
    private var sessionAPIKeys: [String: String] = [:]
    private let items: any KeychainItems

    init(userDefaults: UserDefaults = .standard, items: any KeychainItems = SystemKeychainItems()) {
        self.userDefaults = userDefaults
        self.items = items
    }

    func saveAPIKey(_ apiKey: String, for providerID: TranslationProviderID) throws {
        try saveAPIKey(apiKey, account: providerID.rawValue)
    }

    /// Blank fields are common after cancelling unlock or clearing the editor. Deletion is explicit.
    func saveIfEntered(_ input: String, account: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        try sessionLock.withLock {
            guard sessionAPIKeys[account] != key else { return }
            try saveAPIKey(key, account: account)
        }
    }

    func saveAPIKey(_ apiKey: String, account: String) throws {
        try sessionLock.withLock {
            try items.write(apiKey, account: account)
            sessionAPIKeys[account] = apiKey
            deleteCachedAPIKey(account: account)
        }
    }

    func loadAPIKey(for providerID: TranslationProviderID) throws -> String? {
        try loadAPIKey(account: providerID.rawValue)
    }

    func loadAPIKey(account: String, allowInteraction: Bool = true) throws -> String? {
        try sessionLock.withLock {
            if let key = sessionAPIKeys[account] { return key }
            if let key = try items.read(account: account, allowInteraction: allowInteraction) {
                sessionAPIKeys[account] = key
                deleteCachedAPIKey(account: account)
                return key
            }
            guard let legacy = cachedAPIKey(account: account), !legacy.isEmpty else { return nil }
            // A background lookup cannot migrate or mark the credential as already migrated.
            if allowInteraction { try saveAPIKey(legacy, account: account) }
            return legacy
        }
    }

    func containsAPIKey(account: String) -> Bool {
        sessionLock.withLock {
            sessionAPIKeys[account] != nil || cachedAPIKey(account: account)?.isEmpty == false
                || items.contains(account: account)
        }
    }

    func deleteAPIKey(for providerID: TranslationProviderID) throws {
        try deleteAPIKey(account: providerID.rawValue)
    }

    func deleteAPIKey(account: String) throws {
        try sessionLock.withLock {
            try items.remove(account: account)
            sessionAPIKeys[account] = nil
            deleteCachedAPIKey(account: account)
        }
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

protocol KeychainItems {
    func read(account: String, allowInteraction: Bool) throws -> String?
    func contains(account: String) -> Bool
    func write(_ value: String, account: String) throws
    func remove(account: String) throws
}

private struct SystemKeychainItems: KeychainItems {
    private let service = "tts.translation-providers"

    func read(account: String, allowInteraction: Bool) throws -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: AnyObject?
        let status = try KeychainInteractionGate.perform(allowInteraction: allowInteraction) {
            SecItemCopyMatching(query as CFDictionary, &result)
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainServiceError.unexpectedStatus(status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw KeychainServiceError.invalidData
        }
        return key
    }

    func contains(account: String) -> Bool {
        var query = baseQuery(account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return (try? KeychainInteractionGate.perform(allowInteraction: false) {
            SecItemCopyMatching(query as CFDictionary, nil)
        }) == errSecSuccess
    }

    func write(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let query = baseQuery(account: account)
        let status = try KeychainInteractionGate.perform(allowInteraction: true) {
            let attributes = [kSecValueData as String: data]
            let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard update == errSecItemNotFound else { return update }
            var add = query
            add[kSecValueData as String] = data
            return SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainServiceError.unexpectedStatus(status) }
    }

    func remove(account: String) throws {
        let status = try KeychainInteractionGate.perform(allowInteraction: true) {
            SecItemDelete(baseQuery(account: account) as CFDictionary)
        }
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
