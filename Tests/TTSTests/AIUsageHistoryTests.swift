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

    @Test @MainActor func repeatedSnapshotReplacesAndOlderImportCannotRegress() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AIUsageHistoryStore(directory: directory)
        try store.save(snapshot())
        try store.save(snapshot())
        #expect(store.total == 120)
        try store.save(snapshot(tokens: 150, time: "2026-10-29T13:00:00Z"))
        #expect(store.total == 150)
        #expect(throws: HistoryError.self) { try store.save(snapshot()) }
        #expect(AIUsageHistoryStore(directory: directory).total == 150)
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

    @Test @MainActor func actualHistoryViewWhenRequested() throws {
        guard let output = ProcessInfo.processInfo.environment["TTS_USAGE_HISTORY_RENDER_PATH"] else { return }
        let store = AIUsageHistoryStore()
        #expect(!store.snapshots.isEmpty)
        let view = NSHostingView(rootView: AIUsageHistoryView(store: store))
        view.frame = NSRect(x: 0,y: 0,width: 860,height: 700)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds,to: bitmap)
        try #require(bitmap.representation(using: .png,properties: [:])).write(to: URL(fileURLWithPath: output))
    }
}
#endif
