#if canImport(Testing)
@testable import TTS
import Foundation
import Security
import Testing

@Suite("Keychain session cache")
struct KeychainSessionCacheTests {
    @Test func backgroundSafeStorageReadsExplicitlyDisableLegacyAuthorizationUI() {
        let background = DesktopAIUsageCredentials.safeStorageQuery(appName: "Cursor", allowInteraction: false)
        #expect(background[kSecUseAuthenticationUI as String] as? String == kSecUseAuthenticationUIFail as String)
        let interactive = DesktopAIUsageCredentials.safeStorageQuery(appName: "Cursor", allowInteraction: true)
        #expect(interactive[kSecUseAuthenticationUI as String] == nil)
    }

    @Test func legacyInteractionGateRestoresPolicyAfterFailure() throws {
        var original = DarwinBoolean(false)
        #expect(SecKeychainGetUserInteractionAllowed(&original) == errSecSuccess)
        #expect(throws: KeychainServiceError.self) {
            try KeychainInteractionGate.perform(allowInteraction: false) {
                var during = DarwinBoolean(true)
                #expect(SecKeychainGetUserInteractionAllowed(&during) == errSecSuccess)
                #expect(!during.boolValue)
                throw KeychainServiceError.invalidData
            }
        }
        var after = DarwinBoolean(false)
        #expect(SecKeychainGetUserInteractionAllowed(&after) == errSecSuccess)
        #expect(after.boolValue == original.boolValue)
        if ProcessInfo.processInfo.environment["TTS_SAFE_STORAGE_NO_UI_LIVE"] == "1" {
            for id in [AIUsageProviderID.grokBot, .cursor] {
                let start = Date.now
                do {
                    _ = try DesktopAIUsageCredentials.accessToken(for: id)
                    print("Background keychain verified: \(id.rawValue), authorized")
                } catch let failure as AIUsageFailure {
                    #expect(failure.category == .authentication)
                    print("Background keychain verified: \(id.rawValue), authorization required without UI")
                }
                #expect(Date.now.timeIntervalSince(start) < 3)
            }
        }
    }

    @Test func desktopConnectionIsReusedUntilTheSourceLoginChanges() throws {
        let cache = DesktopCredentialSessionCache()
        var reads = 0
        let loader = { reads += 1; return "fixture-token" }
        #expect(try cache.token(for: .cursor, storedBlob: "login-a", forceReload: true, load: loader) == "fixture-token")
        #expect(try cache.token(for: .cursor, storedBlob: "login-a", load: loader) == "fixture-token")
        #expect(reads == 1)
        #expect(throws: AIUsageFailure.self) {
            try cache.token(for: .cursor, storedBlob: "login-b") {
                reads += 1
                throw AIUsageFailure.authentication("Permission needed")
            }
        }
        #expect(reads == 2)
        #expect(try cache.token(for: .cursor, storedBlob: "login-b", load: loader) == "fixture-token")
        #expect(reads == 3)
        _ = try cache.token(for: .cursor, storedBlob: "login-b", forceReload: true, load: loader)
        #expect(reads == 4)
        _ = try cache.token(for: .grokBot, storedBlob: "login-b", load: loader)
        #expect(reads == 5)
    }

    @Test @MainActor func repeatedSettingsAndTranslationReadsUseOneAuthorizedRead() throws {
        let suite = "TTSTests.KeychainSession.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var reads: [String: Int] = [:]
        let service = KeychainService(userDefaults: defaults, keychainReader: { account in
            reads[account, default: 0] += 1
            return "fixture-\(account)"
        })
        #expect(try service.loadAPIKey(for: .deepSeek) == "fixture-deepseek")
        #expect(try service.loadAPIKey(account: "deepseek") == "fixture-deepseek")
        #expect(service.containsAPIKey(account: "deepseek"))
        #expect(reads["deepseek"] == 1)
        #expect(try service.loadAPIKey(account: "another-provider") == "fixture-another-provider")
        #expect(reads["another-provider"] == 1)
        #expect(defaults.persistentDomain(forName: suite)?.isEmpty != false)
    }

    @Test @MainActor func deniedReadsCanBeRetriedAndSecretsDoNotPersistAcrossInstances() throws {
        var attempts = 0
        let service = KeychainService(keychainReader: { _ in
            attempts += 1
            if attempts == 1 { throw KeychainServiceError.invalidData }
            return "fixture-key"
        })
        #expect(throws: KeychainServiceError.self) { try service.loadAPIKey(account: "fixture") }
        #expect(try service.loadAPIKey(account: "fixture") == "fixture-key")
        #expect(try service.loadAPIKey(account: "fixture") == "fixture-key")
        #expect(attempts == 2)
        let relaunched = KeychainService(keychainReader: { _ in attempts += 1; return "fixture-key" })
        #expect(try relaunched.loadAPIKey(account: "fixture") == "fixture-key")
        #expect(attempts == 3)
    }
}
#endif
