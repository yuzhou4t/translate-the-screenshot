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
