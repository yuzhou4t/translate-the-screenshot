#if canImport(Testing)
@testable import TTS
import AppKit
import SwiftUI
import Testing

@Suite("Usage report and archive")
struct HistoryReportTests {
    private func example(_ days: Int, now: Date = .now) -> AIUsageHistorySnapshot {
        var records: [AIUsageHistoryRecord] = []
        for offset in 0..<days {
            let day = HistoryCalendar.dayKey(now.addingTimeInterval(Double(-offset * 86400)))
            for tool in ["codex", "cursor", "claude", "grokbuild"] {
                for model in 0..<6 {
                    let count = Int64((offset * 100 + model * 5) % 2000)
                    records.append(AIUsageHistoryRecord(day: day, tool: tool, model: "M-\(model)", requests: 3,
                        inputTokens: 100, outputTokens: 200, cacheReadTokens: count, cacheWriteTokens: 0,
                        totalTokens: 300 + count, missingTokenRows: 0, costUSD: Double(count) * 0.00005))
                }
            }
        }
        return AIUsageHistorySnapshot(version: 1, sourceID: "cc-switch:example", label: "测试设备",
            scope: "device", capturedAt: ISO8601DateFormatter().string(from: now), records: records)
    }

    @Test func shanghaiFiltersAndBreakdownsAgreeAcrossDevices() throws {
        let now = try #require(historyDate("2026-10-31T16:01:00Z"))
        let calendar = HistoryCalendar(now: now)
        #expect(calendar.today == "2026-11-01")
        let first = example(42, now: now)
        var second = example(2, now: now)
        second.sourceID = "cc-switch:second"
        second.label = "Windows"
        let future = example(1, now: now.addingTimeInterval(86400))
        let all = try HistoryReport.build([first, future], filter: HistoryFilter(), calendar: calendar)
        #expect(all.summary.requests == 42 * 24 * 3)
        #expect(all.daily.count == 42)
        var filter = HistoryFilter(period: .month)
        let report = try HistoryReport.build([first, second, future], filter: filter, calendar: calendar)
        #expect(report.summary.requests == 2 * 24 * 3)
        #expect(report.rows.count == 4)
        #expect(report.daily.count == 1)
        #expect(report.daily[calendar.today]?.topTools.map(\.id) == ["claude", "codex", "cursor"])
        filter.period = .last30
        filter.tab = .sources
        filter.day = "2026-10-28"
        let selected = try HistoryReport.build([first, second], filter: filter, calendar: calendar)
        #expect(selected.summary.requests == 32 * 24 * 3)
        #expect(selected.rows.map(\.id) == [first.sourceID])
        #expect(selected.rows.first?.summary.tokens == selected.daily["2026-10-28"]?.summary.tokens)
        filter.source = second.sourceID
        filter.day = nil
        filter.tool = "cursor"
        filter.tab = .models
        let models = try HistoryReport.build([first, second], filter: filter, calendar: calendar)
        #expect(models.rows.count == 6)
        #expect(models.toolOptions.count == 4)
        #expect(models.rows.reduce(0) { $0 + $1.summary.tokens } == models.summary.tokens)
        #expect(models.summary.requests == 2 * 6 * 3)
        filter.tab = .months
        let months = try HistoryReport.build([first, second], filter: filter, calendar: calendar)
        #expect(months.rows.map(\.id) == ["2026-11", "2026-10"])
    }

    @Test func localAndAccountCoveragePrecedesProjectAndToolFilters() throws {
        let calendar = HistoryCalendar()
        var cc = example(1)
        cc.records = [cc.records[0]]
        var native = cc
        native.scope = "native"
        native.sourceID = "native:example"
        native.records[0].project = "例子"
        native.records[0].projectID = String(repeating: "a", count: 24)
        var other = native.records[0]
        other.projectID = String(repeating: "b", count: 24)
        native.records.append(other)
        try native.validate()
        let filter = HistoryFilter(tab: .projects)
        let all = try HistoryReport.build([cc, native], filter: filter, calendar: calendar)
        #expect(all.summary.tokens == 600)
        #expect(all.rows.count == 2)
        #expect(all.rows.allSatisfy { !$0.subtitle.isEmpty })
        var cloud = cc
        cloud.scope = "account"
        cloud.sourceID = "cursor-account:test"
        cloud.records[0].tool = "cursor"
        cloud.records[0].model = "grok-4.7-high"
        cloud.records[0].totalTokens = 601
        for i in native.records.indices {
            native.records[i].tool = "grokbuild"
            native.records[i].model = "grok-4.7"
        }
        let near = try HistoryReport.build([cloud, native], filter: filter, calendar: calendar)
        #expect(near.summary.tokens == 600)
        #expect(near.rows.count == 2)
        cloud.records[0].totalTokens = 800
        let partial = try HistoryReport.build([native, cloud], filter: filter, calendar: calendar)
        #expect(partial.summary.tokens == 800)
        #expect(partial.rows.first?.name == "未归属项目")
        let raw = try HistoryReport.build([native, cloud], filter: HistoryFilter(source: native.sourceID), calendar: calendar)
        #expect(raw.summary.tokens == 600)
    }

    @Test func modelGroupingAndHistoricalAttribution() throws {
        var data = example(1)
        var row = data.records[0]
        row.model = "gpt-test"
        row.projectParts = [.init(projectID: String(repeating: "a", count: 24), project: "Example",
                                  counts: [2, 70, 150, 0, 0]),
                            .init(counts: [1, 30, 50, 0, 0])]
        var another = row
        another.tool = "cursor"
        another.projectParts = nil
        another.totalTokens = 900
        var third = another
        third.model = "claude-test"
        third.totalTokens = 100
        data.records = [row, another, third]
        try data.validate()
        var filter = HistoryFilter(tab: .projects)
        let projects = try HistoryReport.build([data], filter: filter, calendar: HistoryCalendar())
        #expect(projects.rows.last?.summary.tokens == 220)
        #expect(projects.rows.reduce(0) { $0 + $1.summary.tokens } == 1300)
        filter.tab = .models
        for grouping in HistoryFilter.Group.allCases {
            filter.grouping = grouping
            for sort in HistoryFilter.Sort.allCases {
                filter.sorting = sort
                let model = try HistoryReport.build([data], filter: filter, calendar: HistoryCalendar())
                #expect(model.rows.count == (grouping == .agent ? 3 : 2))
                #expect(model.rows.reduce(0) { $0 + $1.summary.tokens } == 1300)
                if grouping == .none && sort == .least { #expect(model.rows.first?.summary.tokens == 100) }
                if grouping == .vendor { #expect(model.rows.map(\.section) == ["Anthropic", "OpenAI"]) }
            }
        }
        data.records[0].projectParts?[0].counts[0] = 4
        #expect(throws: HistoryError.self) { try data.validate() }
    }

    @Test func gridMatchesDateBoundariesAtAllWindowSizes() throws {
        let calendar = HistoryCalendar(now: try #require(historyDate("2026-11-04T04:00:00Z")))
        #expect(calendar.days.count == 371)
        #expect(calendar.days[366].key == calendar.today)
        for width: CGFloat in [800, 980, 1600] {
            let layout = HistoryGridLayout(width: width)
            for i in calendar.days.indices {
                let rect = layout.rect(i)
                let center = CGPoint(x: rect.midX, y: rect.midY)
                #expect(layout.cell(at: center, days: calendar.days) == (i <= 366 ? i : nil))
                #expect(layout.cell(at: CGPoint(x: rect.maxX + 1, y: center.y), days: calendar.days) == nil)
                #expect(layout.cell(at: CGPoint(x: center.x, y: rect.maxY + 1), days: calendar.days) == nil)
            }
        }
    }

    @Test @MainActor func inactiveGridTracksHoverAndClicksWithoutSelectingDrags() throws {
        _ = NSApplication.shared
        let layout = HistoryGridLayout(width: 980)
        let frame = NSRect(x: 0, y: 0, width: layout.width, height: layout.height)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = HistoryGridPointer.TrackingView(frame: frame)
        window.contentView = view
        let days = HistoryCalendar().days
        var hover: Int?
        var taps: [Int] = []
        view.hover = { point in hover = point.flatMap { layout.cell(at: $0, days: days) } }
        view.select = { if let cell = layout.cell(at: $0, days: days) { taps.append(cell) } }
        func event(_ kind: NSEvent.EventType, cell: Int) throws -> NSEvent {
            let rect = layout.rect(cell)
            let point = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            return try #require(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
        }
        #expect(view.acceptsFirstMouse(for: nil))
        #expect(view.trackingAreas.count == 1)
        view.mouseMoved(with: try event(.mouseMoved, cell: 14))
        #expect(hover == 14)
        view.mouseDown(with: try event(.leftMouseDown, cell: 14))
        view.mouseUp(with: try event(.leftMouseUp, cell: 14))
        #expect(taps == [14])
        view.mouseDown(with: try event(.leftMouseDown, cell: 15))
        view.mouseDragged(with: try event(.leftMouseDragged, cell: 21))
        #expect(hover == 21)
        view.mouseUp(with: try event(.leftMouseUp, cell: 15))
        #expect(taps == [14])
        view.mouseExited(with: try event(.mouseMoved, cell: 14))
        #expect(hover == nil)
    }

    @Test func independentReaderSeesNewerDataAndNeverOverwritesCorruptFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = AIUsageHistoryArchive(directory: dir)
        let reader = AIUsageHistoryArchive(directory: dir)
        let now = Date.now
        let old = example(3, now: now.addingTimeInterval(-3600))
        _ = try await writer.save(old)
        let original = try await reader.load()
        #expect(try await reader.load().revision == original.revision)
        let new = example(1, now: now)
        let updated = try await writer.save(new)
        #expect(updated.snapshots.first?.records.count == old.records.count)
        await #expect(throws: HistoryError.self) { try await reader.save(old) }
        #expect(try await reader.load().snapshots.first?.capturedAt == new.capturedAt)
        let file = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let damaged = Data("broken".utf8)
        try damaged.write(to: file, options: .atomic)
        await #expect(throws: (any Error).self) { try await writer.save(new) }
        #expect(try Data(contentsOf: file) == damaged)
        #expect(try await reader.load().warnings.count == 1)
    }

    @Test func incrementalReloadTracksChangedAndRemovedWinnersAcrossSources() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = AIUsageHistoryArchive(directory: dir)
        let earlier = example(1, now: Date.now.addingTimeInterval(-3600))
        let latest = example(2)
        var second = example(3)
        second.sourceID = "cc-switch:another"
        let oldFile = dir.appendingPathComponent("a.json")
        let newFile = dir.appendingPathComponent("b.json")
        let otherFile = dir.appendingPathComponent("c.json")
        for (url, snapshot) in [(oldFile, earlier), (newFile, latest), (otherFile, second)] {
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        }
        let first = try await archive.load()
        #expect(first.snapshots.count == 2)
        #expect(first.snapshots.first { $0.sourceID == latest.sourceID }?.records.count == 48)
        try FileManager.default.removeItem(at: newFile)
        let fallback = try await archive.load()
        #expect(fallback.snapshots.first { $0.sourceID == latest.sourceID }?.records.count == 24)
        #expect(fallback.snapshots.first { $0.sourceID == second.sourceID }?.records.count == 72)
        second.label = "新的名称"
        try JSONEncoder().encode(second).write(to: otherFile, options: .atomic)
        #expect(try await archive.load().snapshots.contains { $0.label == second.label })
        try Data("{}".utf8).write(to: otherFile, options: .atomic)
        let changed = try await archive.load()
        #expect(changed.warnings.count == 1)
        #expect(changed.snapshots.map(\.sourceID) == [earlier.sourceID])
    }

    @Test @MainActor func rapidSelectionChangesPublishOnlyTheNewestReport() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AIUsageHistoryStore(directory: dir)
        let snapshot = example(60)
        try await store.save(snapshot)
        store.filter.tool = "codex"
        store.filter.day = HistoryCalendar.dayKey(.now)
        store.filter.source = snapshot.sourceID
        #expect(store.filter.day == nil)
        #expect(store.filter.tool == nil)
        store.filter.period = .last30
        store.filter.tab = .models
        store.filter.tool = "cursor"
        let deadline = ContinuousClock.now + .seconds(3)
        while store.report.filter != store.filter, ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(store.report.filter == store.filter)
        #expect(store.report.rows.count == 6)
        #expect(store.report.summary.requests == 30 * 6 * 3)
    }

    @Test func syncLockPreventsCompetingImports() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = dir.appendingPathComponent("UsageSync")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: config.appendingPathComponent("config.json"))
        let descriptor = open(config.appendingPathComponent("config.lock").path, O_CREAT | O_RDWR, 0o600)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        let archive = AIUsageHistoryArchive(directory: dir.appendingPathComponent("UsageHistory"))
        await #expect(throws: HistoryError.self) { try await archive.save(example(2)) }
        #expect(try await archive.load().snapshots.isEmpty)
    }

    @MainActor @Test func syntheticHistoryRender() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TTS_HISTORY_RENDER_DIR"] else { return }
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AIUsageHistoryStore(directory: dir)
        var snapshot = example(365)
        snapshot.scope = "native"
        snapshot.sourceID = "native:example"
        for i in snapshot.records.indices {
            snapshot.records[i].project = ["工作坊", "截图翻译", "较长的示例项目目录名称"][i % 3]
            snapshot.records[i].projectID = String(repeating: String(i % 3), count: 24)
        }
        store.filter.tab = .projects
        try await store.save(snapshot)
        for (width, height, mode, name) in [(1060, 790, ColorScheme.light, "history"),
                                             (880, 605, .dark, "history-dark"), (880, 605, .light, "empty")] {
            let source = name == "empty" ? AIUsageHistoryStore(directory: dir) : store
            let start = DispatchTime.now().uptimeNanoseconds
            let view = NSHostingView(rootView: AIUsageHistoryView(store: source).environment(\.colorScheme, mode))
            view.frame = NSRect(x: 0, y: 0, width: width, height: height)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            print("TTS_RENDER", name, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, "ms")
            let output = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: output)
        }
    }

    @Test func indexedHoverBenchmark() throws {
        guard ProcessInfo.processInfo.environment["TTS_BENCHMARK"] == "1" else { return }
        let snapshot = example(365)
        let calendar = HistoryCalendar()
        let start = DispatchTime.now().uptimeNanoseconds
        let report = try HistoryReport.build([snapshot], filter: HistoryFilter(), calendar: calendar)
        print("TTS_REPORT", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, "ms", snapshot.records.count)
        var scan: [Double] = [], indexed: [Double] = []
        for step in 0..<320 {
            let key = calendar.days[step].key
            // The former tooltip scanned all records on hover. This conservative comparison
            // excludes grouping the heatmap, layout and the former repeated summary calls.
            let before = DispatchTime.now().uptimeNanoseconds
            let records = snapshot.records.filter { $0.day == key }
            let tokens = records.reduce(Int64(0)) { $0 + $1.totalTokens }
            let requests = records.reduce(Int64(0)) { $0 + $1.requests }
            let middle = DispatchTime.now().uptimeNanoseconds
            let day = report.daily[key]
            let indexedTokens = day?.summary.tokens ?? 0
            let indexedRequests = day?.summary.requests ?? 0
            let after = DispatchTime.now().uptimeNanoseconds
            #expect(tokens == indexedTokens)
            #expect(requests == indexedRequests)
            if step >= 20 {
                scan.append(Double(middle - before) / 1000)
                indexed.append(Double(after - middle) / 1000)
            }
        }
        InteractionBenchmarks.report("daily totals, scan", scan)
        InteractionBenchmarks.report("daily totals, indexed", indexed)
    }
}
#endif
