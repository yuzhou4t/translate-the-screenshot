#if canImport(Testing)
@testable import TTS
import AppKit
import Foundation
import SwiftUI
import Testing

@Suite("Imported AI usage history")
struct AIUsageHistoryTests {
    func snapshot(tokens: Int64 = 120, time: String = "2026-10-29T12:00:00Z") -> AIUsageHistorySnapshot {
        AIUsageHistorySnapshot(version: 1, sourceID: "cc-switch:test", label: "Mac", scope: "device", capturedAt: time,
            records: [AIUsageHistoryRecord(day: "2026-10-28", tool: "codex", model: "test", requests: 1,
                inputTokens: 40, outputTokens: 20, cacheReadTokens: 60, cacheWriteTokens: 0,
                totalTokens: tokens, missingTokenRows: 0)])
    }

    @Test @MainActor func repeatedSnapshotReplacesAndOlderImportCannotRegress() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AIUsageHistoryStore(directory: directory)
        try await store.save(snapshot())
        try await store.save(snapshot())
        #expect(store.report.summary.tokens == 120)
        try await store.save(snapshot(tokens: 150, time: "2026-10-29T13:00:00Z"))
        #expect(store.report.summary.tokens == 150)
        await #expect(throws: HistoryError.self) { try await store.save(snapshot()) }
        let reopened = AIUsageHistoryStore(directory: directory)
        #expect(reopened.snapshots.isEmpty)
        await reopened.reload()
        #expect(reopened.report.summary.tokens == 150)
    }

    @Test func invalidCountersAndDuplicateBucketsAreRejected() throws {
        var value = snapshot(tokens: -1)
        #expect(throws: HistoryError.self) { try AIUsageHistorySnapshot.decode(JSONEncoder().encode(value)) }
        value = snapshot()
        value.records.append(value.records[0])
        #expect(throws: HistoryError.self) { try AIUsageHistorySnapshot.decode(JSONEncoder().encode(value)) }
        value = snapshot(tokens: Int64.max)
        #expect(throws: HistoryError.self) { try AIUsageHistorySnapshot.decode(JSONEncoder().encode(value)) }
    }

    @Test @MainActor func actualHistoryViewWhenRequested() async throws {
        guard let output = ProcessInfo.processInfo.environment["TTS_USAGE_HISTORY_RENDER_PATH"] else { return }
        let store = AIUsageHistoryStore()
        await store.reload()
        #expect(!store.snapshots.isEmpty)
        let view = NSHostingView(rootView: AIUsageHistoryView(store: store))
        view.frame = NSRect(x: 0,y: 0,width: 860,height: 700)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds,to: bitmap)
        try #require(bitmap.representation(using: .png,properties: [:])).write(to: URL(fileURLWithPath: output))
    }

    @Test func overlappingProxyClocksRemainComparableAndCalendarDaysMustExist() throws {
        var value = snapshot(tokens: 600)
        value.records[0].outputTokens = 500
        value.records[0].speedOutputTokens = 500
        value.records[0].speedGenerationMs = 1000
        value.records[0].speedSamples = 1
        value.records[0].estimatedSpeedOutputTokens = 500
        value.records[0].estimatedSpeedDurationMs = 2000
        value.records[0].estimatedSpeedSamples = 1
        try value.validate()
        let speed = AIUsageHistorySpeed(value.records)
        #expect(speed.estimatedRate == 250)
        #expect(speed.measuredRate == 500)
        value.records[0].day = "2026-02-29"
        #expect(throws: HistoryError.self) { try value.validate() }
        value.records[0].day = "2024-02-29"
        try value.validate()
        value.records[0].estimatedSpeedSamples = 2
        #expect(throws: HistoryError.self) { try value.validate() }
    }

    @Test func speedUsesCombinedTimeAndKeepsEstimatedSamplesSeparate() {
        var first = snapshot().records[0]
        first.speedOutputTokens = 1000; first.speedGenerationMs = 1000; first.speedSamples = 1
        var second = first
        second.speedGenerationMs = 9000
        var estimate = snapshot().records[0]
        estimate.estimatedSpeedOutputTokens = 5000; estimate.estimatedSpeedDurationMs = 1000; estimate.estimatedSpeedSamples = 1
        let speed = AIUsageHistorySpeed([first,second,estimate])
        #expect(speed.measuredRate == 200)
        #expect(speed.estimatedRate == 5000)
        #expect(!speed.isEstimated)
        #expect(speed.text == "200.0")
        #expect(speed.samples == 2)
    }

    @Test func sessionSpeedIsWeightedAndMissingTimingRemainsUnknown() {
        var first = snapshot().records[0]
        first.estimatedSpeedOutputTokens = 1000; first.estimatedSpeedDurationMs = 10000; first.estimatedSpeedSamples = 1
        var second = first
        second.estimatedSpeedDurationMs = 1000
        let speed = AIUsageHistorySpeed([first,second])
        #expect(abs((speed.estimatedRate ?? 0)-2000.0/11.0) < 0.00001)
        #expect(!speed.isEstimated)
        #expect(speed.text == "—")
        #expect(AIUsageHistorySpeed([snapshot().records[0]]).text == "—")
    }

    @Test func codexGenerationIgnoresElapsedTimeAndUnmeasuredRows() throws {
        var item = snapshot(tokens: 1200)
        var row = item.records[0]
        row.tool = "codex"; row.outputTokens = 600; row.reasoningTokens = 200
        row.speedTimingSource = "codex-native"
        row.speedOutputTokens = 400; row.speedGenerationMs = 4000; row.speedSamples = 1
        row.estimatedSpeedOutputTokens = 600; row.estimatedSpeedDurationMs = 90000; row.estimatedSpeedSamples = 1
        item.records = [row]
        try item.validate()
        let speed = AIUsageHistorySpeed([row, snapshot().records[0]])
        #expect(speed.text == "≈100.0")
        #expect(speed.sampleCount == 1)
        item.records[0].reasoningTokens = 601
        #expect(throws: HistoryError.self) { try item.validate() }
    }

    @Test func incompleteSpeedCountersAreRejected() throws {
        var value = snapshot(tokens: 600)
        value.records[0].outputTokens = 500
        value.records[0].speedOutputTokens = 500
        value.records[0].speedGenerationMs = 0
        value.records[0].speedSamples = 1
        #expect(throws: HistoryError.self) { try AIUsageHistorySnapshot.decode(JSONEncoder().encode(value)) }
    }

    @Test func nativeTextSpeedDoesNotMixThinkingTokensOrProxyClocks() throws {
        var value = snapshot(tokens: 1300)
        var r = value.records[0]
        r.tool = "agy"; r.outputTokens = 1200
        r.speedOutputTokens = 200; r.speedGenerationMs = 2000; r.speedSamples = 1
        r.estimatedSpeedOutputTokens = 1200; r.estimatedSpeedDurationMs = 5000; r.estimatedSpeedSamples = 1
        r.speedTimingSource = "antigravity-native"
        value.records = [r]
        let decoded = try AIUsageHistorySnapshot.decode(JSONEncoder().encode(value))
        let native = AIUsageHistorySpeed(decoded.records)
        #expect(native.nativeTextRate == 100)
        #expect(native.estimatedRate == 240)
        #expect(native.measuredRate == nil)
        #expect(native.text == "100.0")
        #expect(native.explanation.contains("纯文本流式速度 100.0"))
        var proxy = snapshot(tokens: 400).records[0]
        proxy.outputTokens = 300; proxy.speedOutputTokens = 300; proxy.speedGenerationMs = 1000; proxy.speedSamples = 1
        let combined = AIUsageHistorySpeed([r,proxy])
        #expect(combined.measuredRate == 300)
        #expect(combined.nativeTextRate == 100)
        #expect(combined.text == "166.7")
        #expect(combined.explanation.contains("代理生成样本 1"))

        r.estimatedSpeedOutputTokens = nil
        r.estimatedSpeedDurationMs = nil
        r.estimatedSpeedSamples = nil
        let generationOnly = AIUsageHistorySpeed([r,proxy])
        #expect(generationOnly.text == "166.7")
        #expect(generationOnly.hasValue)
        #expect(generationOnly.explanation.contains("纯文本流式速度 100.0"))
    }

    @Test @MainActor func failedNativeRefreshPreservesPreviouslyMeasuredSamples() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AIUsageHistoryStore(directory: directory)
        var old = snapshot(tokens: 1300)
        old.records[0].tool = "agy"; old.records[0].outputTokens = 1200
        old.records[0].speedOutputTokens = 200; old.records[0].speedGenerationMs = 2000
        old.records[0].speedSamples = 1; old.records[0].speedTimingSource = "antigravity-native"
        try await store.save(old)
        var update = snapshot(tokens: 1300, time: "2026-10-29T13:00:00Z")
        update.records[0].tool = "agy"; update.records[0].outputTokens = 1200
        update.timingWarning = "Native timing unavailable"
        try await store.save(update)
        #expect(AIUsageHistorySpeed(store.snapshots.flatMap(\.records)).nativeTextRate == 100)
        #expect(store.report.summary.tokens == 1300)
    }
}
#endif
