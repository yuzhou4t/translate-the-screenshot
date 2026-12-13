import AppKit
import Foundation

@MainActor
final class AIUsageHistoryStore: ObservableObject {
    @Published private(set) var contents = AIUsageHistoryArchive.Contents()
    @Published private(set) var report = HistoryReport()
    @Published private(set) var isImporting = false
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?
    @Published private var selection = HistoryFilter()
    var filter: HistoryFilter {
        get { selection }
        set {
            guard newValue != selection else { return }
            var next = newValue
            if next.source != selection.source || next.period != selection.period { next.tool = nil }
            if next.source != selection.source || next.period != selection.period || next.tool != selection.tool {
                next.day = nil
            }
            selection = next
            updateReport()
        }
    }

    private let archive: AIUsageHistoryArchive
    private var calculation: Task<HistoryReport, Error>?
    private var publication: Task<Void, Never>?
    private var hasLoaded = false

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/TTS/UsageHistory")) {
        archive = AIUsageHistoryArchive(directory: directory)
    }

    deinit { calculation?.cancel() }

    var snapshots: [AIUsageHistorySnapshot] { contents.snapshots }

    func reload(force: Bool = false) async {
        guard !isImporting, !isLoading else { return }
        if !hasLoaded || force { isLoading = true }
        defer { if isLoading { isLoading = false } }
        do {
            let next = try await archive.load(force: force)
            hasLoaded = true
            if force { message = nil }
            await apply(next)
            if !force, next.canSync, next.needsDailySync, !isImporting {
                await performImport { try await archive.sync(force: false) }
            }
        } catch is CancellationError {
            return
        } catch { message = error.localizedDescription }
    }

    func save(_ snapshot: AIUsageHistorySnapshot) async throws {
        try await apply(archive.save(snapshot))
    }

    func importLocal() async {
        guard let sqlURL = CCSwitchHistoryReader.sqlURL else {
            message = "缺少 CC Switch 导入组件，请重新安装 TTS。"
            return
        }
        await performImport {
            let next = try await archive.importLocal(sqlURL: sqlURL)
            return (next, "Mac 用量已导入。重复导入会更新同一来源。")
        }
    }

    func syncAll() async {
        await performImport { try await archive.sync() }
    }

    func chooseFile() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "选择 Windows 或 Cursor 用量导出的 JSON 统计文件。"
        guard await panel.begin() == .OK, let url = panel.url else { return }
        await performImport {
            (try await archive.importFile(url), "已导入统计文件。")
        }
    }

    private func performImport(_ operation: () async throws -> (AIUsageHistoryArchive.Contents, String)) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        message = nil
        do {
            let (next, confirmation) = try await operation()
            await apply(next)
            message = confirmation
        } catch { message = error.localizedDescription }
    }

    private func apply(_ next: AIUsageHistoryArchive.Contents) async {
        guard next.revision != contents.revision || HistoryCalendar.dayKey(.now) != report.calendar.today else { return }
        hasLoaded = true
        contents = next
        if let source = filter.source, !snapshots.contains(where: { $0.sourceID == source }) {
            filter.source = nil
        } else {
            updateReport()
        }
        await publication?.value
    }

    private func updateReport() {
        calculation?.cancel()
        publication?.cancel()
        let calendar = report.calendar
        let task = Task.detached(priority: .userInitiated) { [snapshots, filter] in
            let current = calendar.today == HistoryCalendar.dayKey(.now) ? calendar : HistoryCalendar()
            return try HistoryReport.build(snapshots, filter: filter, calendar: current)
        }
        calculation = task
        publication = Task { [weak self] in
            guard let next = try? await task.value, !Task.isCancelled, let self else { return }
            if let tool = next.filter.tool, !next.toolOptions.contains(where: { $0.id == tool }) {
                self.filter.tool = nil
            } else {
                self.report = next
                self.calculation = nil
            }
        }
    }
}
