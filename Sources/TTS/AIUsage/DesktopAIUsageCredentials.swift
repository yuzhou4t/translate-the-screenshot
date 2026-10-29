import CommonCrypto
import Foundation
import LocalAuthentication
import Security
import SQLite3

/// Reads only the active account's credentials. Never modifies the source apps' stores.
enum DesktopAIUsageCredentials {
    private static let sessionCache = DesktopCredentialSessionCache()
    static func supportDirectory(_ id: AIUsageProviderID) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
            .appendingPathComponent(id == .grokBot ? "Grok Bot" : "Cursor")
    }

    static func isInstalled(_ id: AIUsageProviderID) -> Bool {
        let name = id == .grokBot ? "Grok Bot" : "Cursor"
        return [URL(fileURLWithPath: "/Applications"),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
            .contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent("\(name).app").path) }
    }

    static func accessToken(for id: AIUsageProviderID, allowInteraction: Bool = false) throws -> String {
        let name = id == .grokBot ? "Grok Bot" : "Cursor"
        let stored: String
        if id == .grokBot {
            let url = supportDirectory(id).appendingPathComponent("sand-secrets.json")
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AIUsageFailure.notConfigured("请先在 Grok Bot 中登录。")
            }
            stored = try activeGrokBotToken(in: object)
        } else {
            stored = try cursorValue(key: "cursorAuth/accessToken")
        }
        return try sessionCache.token(for: id, storedBlob: stored, forceReload: allowInteraction) {
            let token: String
            if stored.hasPrefix("cursor-safe-storage:v1:") {
                token = try decrypt(String(stored.dropFirst("cursor-safe-storage:v1:".count)), appName: name, allowInteraction: allowInteraction)
            } else if id == .grokBot {
                token = try decrypt(stored, appName: name, allowInteraction: allowInteraction)
            } else {
                token = stored
            }
            guard !token.isEmpty, !token.contains("\n"), token.split(separator: ".").count == 3 else {
                throw AIUsageFailure.authentication("\(name) 登录格式无法识别，请重新登录后刷新。")
            }
            return token
        }
    }

    static func activeGrokBotToken(in object: [String: Any]) throws -> String {
        // Current Grok Bot stores a JSON account roster with encrypted fields per account.
        if let roster = object["cursor-accounts"] as? String,
           let data = roster.data(using: .utf8),
           let accounts = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let active = accounts["active"] as? String,
           let records = accounts["accounts"] as? [String: [String: String]],
           let token = records[active]?["cursor-access-token"], !token.isEmpty {
            return token
        }
        // Older single-account installs have no roster. Never fall back from an inactive roster.
        if object["cursor-accounts"] == nil, let token = object["cursor-access-token"] as? String {
            if token.hasPrefix("scoped:v1:") {
                return String(token.split(separator: ":", maxSplits: 3).last ?? "")
            }
            return token
        }
        throw AIUsageFailure.notConfigured("请先在 Grok Bot 中选择并登录账号。")
    }

    private static func cursorValue(key: String) throws -> String {
        let path = supportDirectory(.cursor).appendingPathComponent("User/globalStorage/state.vscdb").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            throw AIUsageFailure.notConfigured("请先在 Cursor 中登录。")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM ItemTable WHERE key = ? LIMIT 1", -1, &statement, nil) == SQLITE_OK else {
            throw AIUsageFailure.unavailable("暂时无法读取 Cursor 登录状态。")
        }
        defer { sqlite3_finalize(statement) }
        _ = key.withCString { sqlite3_bind_text(statement, 1, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
            throw AIUsageFailure.notConfigured("请先在 Cursor 中登录。")
        }
        return String(cString: text)
    }

    private static func decrypt(_ encoded: String, appName: String, allowInteraction: Bool) throws -> String {
        let query = safeStorageQuery(appName: appName, allowInteraction: allowInteraction)
        var result: CFTypeRef?
        let status = try KeychainInteractionGate.perform(allowInteraction: allowInteraction) {
            SecItemCopyMatching(query as CFDictionary, &result)
        }
        guard status == errSecSuccess, let password = result as? Data else {
            throw AIUsageFailure.authentication("尚未获得 \(appName) 的钥匙串授权，请点击“连接 \(appName)”。")
        }
        return try decryptSafeStorage(encoded, password: password)
    }

    static func safeStorageQuery(appName: String, allowInteraction: Bool) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = !allowInteraction
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "\(appName) Safe Storage",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: context,
        ]
        if !allowInteraction {
            // Electron uses the legacy login keychain. LAContext alone does not
            // suppress its authorization dialog; the legacy UI policy is also required.
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
        return query
    }

    static func decryptSafeStorage(_ encoded: String, password: Data) throws -> String {
        guard let data = Data(base64Encoded: encoded), data.starts(with: Data("v10".utf8)), data.count > 3 else {
            throw AIUsageFailure.authentication("无法识别应用的安全存储格式。")
        }
        let salt = Array("saltysalt".utf8)
        var key = [UInt8](repeating: 0, count: 16)
        let derived = password.withUnsafeBytes { bytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), bytes.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                                salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        }
        let cipher = Array(data.dropFirst(3))
        let iv = [UInt8](repeating: 0x20, count: 16)
        var output = [UInt8](repeating: 0, count: cipher.count + 16)
        var length = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                             key, key.count, iv, cipher, cipher.count, &output, output.count, &length)
        guard derived == kCCSuccess, status == kCCSuccess,
              let value = String(bytes: output.prefix(length), encoding: .utf8) else {
            throw AIUsageFailure.authentication("无法解密应用登录状态，请重新登录后刷新。")
        }
        return value
    }
}

/// Authorized credentials live only in this process and are invalidated whenever
/// the source app changes its encrypted login record (account switch or logout).
final class DesktopCredentialSessionCache: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var entries: [AIUsageProviderID: (blob: String, token: String)] = [:]

    func token(for id: AIUsageProviderID, storedBlob: String, forceReload: Bool = false,
               load: () throws -> String) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        if !forceReload, let entry = entries[id], entry.blob == storedBlob { return entry.token }
        entries[id] = nil
        let token = try load()
        entries[id] = (storedBlob, token)
        return token
    }
}
