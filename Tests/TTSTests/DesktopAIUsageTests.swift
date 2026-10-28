#if canImport(Testing)
@testable import TTS
import Foundation
import Testing

@Suite("Desktop AI usage")
struct DesktopAIUsageTests {
    @Test func requestAndAuthenticationFailure() async throws {
        for id in [AIUsageProviderID.grokBot, .cursor] {
            let provider = DesktopAIUsageProvider(id: id, client: DesktopUsageHTTPFixture(status: 401), tokenReader: { _ in "test-token" })
            do {
                _ = try await provider.fetchUsage()
                Issue.record("Expected authentication failure")
            } catch let error as AIUsageFailure {
                #expect(error.category == .authentication)
            }
        }
    }

    @Test func grokWeeklyQuota() throws {
        let data = Data(#"{"usagePercent":37.5,"hasNonZeroIncludedLimit":true,"nextResetTimestampUtc":"2026-11-01T00:00:00Z"}"#.utf8)
        let result = try DesktopAIUsageProvider.parse(data: data, id: .grokBot, now: .now)
        #expect(result.providerID == .grokBot)
        #expect(result.metrics.first?.remainingFraction == 0.625)
        guard case .quotaWindow(_, _, let reset) = result.metrics[0] else { Issue.record("Expected quota"); return }
        #expect(reset != nil)
        let unused = try DesktopAIUsageProvider.parse(data: Data(#"{"hasNonZeroIncludedLimit":true}"#.utf8), id: .grokBot, now: .now)
        #expect(unused.metrics.first?.remainingFraction == 1)
    }

    @Test func invalidQuotasAreNotShownAsFull() {
        for json in [#"{}"#, #"{"usagePercent":true}"#, #"{"usagePercent":-1}"#, #"{"usagePercent":20,"usesPooledEnterpriseAllowance":true}"#] {
            #expect(throws: AIUsageFailure.self) {
                try DesktopAIUsageProvider.parse(data: Data(json.utf8), id: .grokBot, now: .now)
            }
        }
    }

    @Test func cursorCentsAndBudget() throws {
        let data = Data(#"{"billingCycleEnd":"1793491200000","planUsage":{"limit":2000,"includedSpend":800},"spendLimitUsage":{"individualLimit":1000,"individualUsed":900}}"#.utf8)
        let result = try DesktopAIUsageProvider.parse(data: data, id: .cursor, now: .now)
        #expect(result.metrics.count == 2)
        #expect(result.metrics[0].remainingFraction == 0.6)
        #expect(!result.metrics[1].needsAttention)
        guard case .amount(_, let remaining, let limit, let unit, let reset, _, _) = result.metrics[0] else { Issue.record("Expected amount"); return }
        #expect(remaining == 12)
        #expect(limit == 20)
        #expect(unit == "USD")
        #expect(reset != nil)
        #expect(throws: AIUsageFailure.self) {
            try DesktopAIUsageProvider.parse(data: Data(#"{"enabled":false}"#.utf8), id: .cursor, now: .now)
        }
    }

    @Test func activeAccountOnly() throws {
        let roster = #"{"active":"b","accounts":{"a":{"cursor-access-token":"wrong"},"b":{"cursor-access-token":"right"}}}"#
        #expect(try DesktopAIUsageCredentials.activeGrokBotToken(in: ["cursor-accounts": roster]) == "right")
        #expect(throws: AIUsageFailure.self) {
            try DesktopAIUsageCredentials.activeGrokBotToken(in: ["cursor-accounts": #"{"active":null,"accounts":{}}"#, "cursor-access-token": "stale"])
        }
    }

    @Test func safeStorageCompatibility() throws {
        #expect(try DesktopAIUsageCredentials.decryptSafeStorage("djEw2ExK0AO8jnns1lXGt4gABQ==", password: Data("test-password".utf8)) == "fixture-token")
        #expect(throws: AIUsageFailure.self) {
            try DesktopAIUsageCredentials.decryptSafeStorage("djEw2ExK0AO8jnns1lXGt4gABQ==", password: Data("wrong".utf8))
        }
    }

    @Test @MainActor func migrationPreservesUserChoice() throws {
        let name = "TTSTests.DesktopMigration.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = AIUsageSettingsStore(userDefaults: defaults)
        store.seedInitialProviderVisibility([.codex])
        store.enableDesktopProvidersIfNeeded(detected: [.grokBot, .cursor])
        #expect(Set(store.visibleProviderIDs) == [.codex, .grokBot, .cursor])
        store.setProviderVisible(false, id: .cursor)
        let reloaded = AIUsageSettingsStore(userDefaults: defaults)
        reloaded.enableDesktopProvidersIfNeeded(detected: [.grokBot, .cursor])
        #expect(!reloaded.visibleProviderIDs.contains(.cursor))
    }
}
private struct DesktopUsageHTTPFixture: AIUsageHTTPClient {
    var status: Int
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        #expect(request.url?.host == "api2.cursor.sh")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
        #expect(request.value(forHTTPHeaderField: "Connect-Protocol-Version") == "1")
        #expect(request.httpBody == Data("{}".utf8))
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
#endif
