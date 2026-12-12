#if canImport(Testing)
@testable import TTS
import Foundation
import AppKit
import SwiftUI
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
        let service = KeychainService(userDefaults: defaults, items: MemoryKeychain { account in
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
        let service = KeychainService(items: MemoryKeychain { _ in
            attempts += 1
            if attempts == 1 { throw KeychainServiceError.invalidData }
            return "fixture-key"
        })
        #expect(throws: KeychainServiceError.self) { try service.loadAPIKey(account: "fixture") }
        #expect(try service.loadAPIKey(account: "fixture") == "fixture-key")
        #expect(try service.loadAPIKey(account: "fixture") == "fixture-key")
        #expect(attempts == 2)
        let relaunched = KeychainService(items: MemoryKeychain { _ in attempts += 1; return "fixture-key" })
        #expect(try relaunched.loadAPIKey(account: "fixture") == "fixture-key")
        #expect(attempts == 3)
    }

    @Test @MainActor func legacyLookupMigratesOnlyOnInteractiveReadAndSurvivesDeniedDelete() throws {
        let suite = "TTSTests.Legacy.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = "fixture"
        let legacy = "tts.localSecretCache." + Data(account.utf8).base64EncodedString()
        defaults.set("legacy", forKey: legacy)
        let items = MemoryKeychain()
        let service = KeychainService(userDefaults: defaults, items: items)
        #expect(try service.loadAPIKey(account: account, allowInteraction: false) == "legacy")
        #expect(items.values.isEmpty)
        #expect(defaults.string(forKey: legacy) == "legacy")
        items.denyChanges = true
        #expect(throws: KeychainServiceError.self) { try service.deleteAPIKey(account: account) }
        #expect(defaults.string(forKey: legacy) == "legacy")
        #expect(throws: KeychainServiceError.self) { try service.loadAPIKey(account: account) }
        items.denyChanges = false
        #expect(try service.loadAPIKey(account: account) == "legacy")
        #expect(items.values[account] == "legacy")
        #expect(defaults.object(forKey: legacy) == nil)
        items.denyChanges = true
        #expect(throws: KeychainServiceError.self) { try service.deleteAPIKey(account: account) }
        #expect(try service.loadAPIKey(account: account) == "legacy")
        items.denyChanges = false
        try service.deleteAPIKey(account: account)
        #expect(try service.loadAPIKey(account: account) == nil)
    }

    @MainActor @Test func clearThenSaveNeverDeletesOrRewritesExistingProviderSecrets() throws {
        let suite = "TTSTests.SettingsEdit.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let items = MemoryKeychain()
        let keys = KeychainService(userDefaults: defaults, items: items)
        let config = AppConfigurationStore(userDefaults: defaults)
        let model = SettingsViewModel(configurationStore: config, keychainService: keys,
            providerRegistry: ProviderRegistry(configStore: config, keychainService: keys),
            policyStore: VolcengineImageTranslationPolicyStore(userDefaults: defaults), permissionManager: PermissionManager())
        for (id, account) in [(TranslationProviderID.deepSeek, "deepseek"), (.tencent, "tencent.secretKey"),
                              (.baidu, "baidu.secretKey"), (.volcengine, "volcengine.secretKey")] {
            items.values[account] = "fixture-original"
            model.selectProvider(id)
            #expect(model.apiKey == "fixture-original")
            model.clearAPIKeyInput()
            model.timeout = 28
            model.saveSelectedProvider()
            #expect(items.values[account] == "fixture-original")
            #expect(config.providerConfig(for: id)?.timeout == 28)
            #expect(!model.statusIsError)
            model.saveSelectedProvider()
            #expect(items.writes.isEmpty)
            model.apiKey = "  fixture-replacement   "
            model.saveSelectedProvider()
            #expect(items.values[account] == "fixture-replacement")
            #expect(items.writes == [account])
            items.writes = []
            model.deleteSelectedAPIKey()
            #expect(items.values[account] == nil)
            #expect(model.apiKey.isEmpty)
            #expect(config.providerConfig(for: id)?.secretKey == nil)
        }
        let encoded = try #require(defaults.data(forKey: "appConfiguration"))
        #expect(!String(decoding: encoded, as: UTF8.self).contains("fixture-"))
        model.selectProvider(.myMemory)
        #expect(model.selectedProviderConfig?.credentialAccount == nil)
        #expect(!items.reads.contains("mymemory.secretKey"))
    }

    @MainActor @Test func syntheticSettingsRender() async throws {
        guard let output = ProcessInfo.processInfo.environment["TTS_SETTINGS_RENDER_DIR"] else { return }
        _ = NSApplication.shared
        let suite = "TTSTests.SettingsUI.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = KeychainService(userDefaults: defaults, items: MemoryKeychain())
        let config = AppConfigurationStore(userDefaults: defaults)
        let settings = AIUsageSettingsStore(userDefaults: defaults)
        settings.seedInitialProviderVisibility([])
        let registry = AIUsageProviderRegistry(settingsStore: settings, keychainService: keys, configurationStore: config)
        let usage = AIUsageStore(settingsStore: settings, providerRegistry: registry, userDefaults: defaults)
        let usageModel = AIUsageSettingsViewModel(settingsStore: settings, providerRegistry: registry,
                                                  keychainService: keys, usageStore: usage)
        let model = SettingsViewModel(configurationStore: config, keychainService: keys,
            providerRegistry: ProviderRegistry(configStore: config, keychainService: keys),
            policyStore: VolcengineImageTranslationPolicyStore(userDefaults: defaults), permissionManager: PermissionManager())
        for (tab, id, width, height) in [(SettingsTab.translationService, TranslationProviderID.myMemory, 900, 620),
                                         (.translationService, .volcengine, 980, 980),
                                         (.translationService, .deepSeek, 900, 1100),
                                         (.aiUsage, .codexSubscription, 980, 2150)] {
            model.selectedTab = tab
            model.selectProvider(id)
            let view = NSHostingView(rootView: SettingsView(viewModel: model, aiUsageViewModel: usageModel))
            let frame = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            defer { window.close() }
            view.frame = frame
            view.layoutSubtreeIfNeeded()
            await Task.yield()
            window.displayIfNeeded()
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let name = tab == .aiUsage ? "usage" : id.rawValue
            let file = URL(fileURLWithPath: output).appendingPathComponent("settings-\(name).png")
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
        }
    }

    @MainActor @Test func monitoringSecretDeletionIsExplicitAndScoped() throws {
        let suite = "TTSTests.MonitorEdit.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let items = MemoryKeychain()
        let deepSeek = AIUsageProviderRegistry.deepSeekUsageKeyAccount
        let miniMax = AIUsageProviderRegistry.miniMaxUsageKeyAccount
        items.values = [deepSeek: "monitor", miniMax: "coding", "deepseek": "separate"]
        let keys = KeychainService(userDefaults: defaults, items: items)
        let config = AppConfigurationStore(userDefaults: defaults)
        let settings = AIUsageSettingsStore(userDefaults: defaults)
        settings.seedInitialProviderVisibility([])
        let registry = AIUsageProviderRegistry(settingsStore: settings, keychainService: keys, configurationStore: config)
        let usage = AIUsageStore(settingsStore: settings, providerRegistry: registry, userDefaults: defaults)
        let model = AIUsageSettingsViewModel(settingsStore: settings, providerRegistry: registry,
                                             keychainService: keys, usageStore: usage)
        model.deepSeekUsageAPIKey = "  "
        model.miniMaxUsageAPIKey = ""
        model.saveCredentialSettings()
        #expect(items.values[deepSeek] == "monitor")
        #expect(items.values[miniMax] == "coding")
        #expect(items.writes.isEmpty)
        model.deleteCredential(for: .deepSeek)
        #expect(items.values == ["deepseek": "separate", miniMax: "coding"])
        model.deleteCredential(for: .codex)
        #expect(items.values.count == 2)
    }
}

private final class MemoryKeychain: KeychainItems {
    var values: [String: String] = [:]
    var reads: [String] = []
    var writes: [String] = []
    var denyChanges = false
    private let readOverride: ((String) throws -> String?)?

    init(read: ((String) throws -> String?)? = nil) { readOverride = read }

    func read(account: String, allowInteraction: Bool) throws -> String? {
        reads.append(account)
        if let readOverride { return try readOverride(account) }
        return values[account]
    }
    func contains(account: String) -> Bool { values[account] != nil }
    func write(_ value: String, account: String) throws {
        if denyChanges { throw KeychainServiceError.invalidData }
        writes.append(account)
        values[account] = value
    }
    func remove(account: String) throws {
        if denyChanges { throw KeychainServiceError.invalidData }
        values.removeValue(forKey: account)
    }
}
#endif
