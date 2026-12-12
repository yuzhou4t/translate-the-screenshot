import Foundation

struct HistorySummary: Sendable {
    var tokens: Int64 = 0
    var requests: Int64 = 0
    var input: Int64 = 0
    var output: Int64 = 0
    var cache: Int64 = 0
    var writes: Int64 = 0
    var missing: Int64 = 0
    var missingPrices: Int64 = 0
    var cost: Double?
    var speed = AIUsageHistorySpeed()

    mutating func add(_ record: AIUsageHistoryRecord) {
        tokens += record.totalTokens
        requests += record.requests
        input += record.inputTokens
        output += record.outputTokens
        cache += record.cacheReadTokens
        writes += record.cacheWriteTokens
        missing += record.missingTokenRows
        missingPrices += record.missingCostRows ?? (record.costUSD == nil ? record.requests : 0)
        if let value = record.costUSD { cost = (cost ?? 0) + value }
        speed.add(record)
    }

    var cacheRate: Double {
        let allInputs = input + writes + cache
        return allInputs > 0 ? Double(cache) / Double(allInputs) : 0
    }
}

struct HistoryDetailRow: Identifiable, Sendable {
    let id: String
    let name: String
    var subtitle: String = ""
    var tool: String?
    var summary = HistorySummary()
}

struct HistoryFilter: Equatable, Sendable {
    enum Period: String, CaseIterable, Sendable {
        case all = "全部历史", month = "本月", last30 = "近 30 天", year = "近一年"
    }
    enum Tab: String, CaseIterable, Sendable {
        case tools = "工具", models = "模型", sources = "数据来源", months = "月度汇总"
    }
    var source: String?
    var period = Period.all
    var tool: String?
    var day: String?
    var tab = Tab.tools
}

struct HistoryCalendar: Sendable {
    struct Day: Sendable {
        let key: String
        let month: Int
        let isFuture: Bool
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    static func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    let today: String
    let days: [Day]
    let firstDay: String
    let thirtyDaysAgo: String
    let oneYearAgo: String

    init(now: Date = .now) {
        let calendar = Self.calendar
        let currentDay = Self.dayKey(now)
        let week = calendar.dateInterval(of: .weekOfYear, for: now)!.start
        let start = calendar.date(byAdding: .day, value: -364, to: week)!
        today = currentDay
        firstDay = Self.dayKey(start)
        thirtyDaysAgo = Self.dayKey(calendar.date(byAdding: .day, value: -29, to: now)!)
        oneYearAgo = Self.dayKey(calendar.date(byAdding: .day, value: -364, to: now)!)
        days = (0..<371).map { offset in
            let date = calendar.date(byAdding: .day, value: offset, to: start)!
            let key = Self.dayKey(date)
            return Day(key: key, month: calendar.component(.month, from: date), isFuture: key > currentDay)
        }
    }

    func start(of period: HistoryFilter.Period) -> String? {
        switch period {
        case .all: nil
        case .month: String(today.prefix(7)) + "-01"
        case .last30: thirtyDaysAgo
        case .year: oneYearAgo
        }
    }
}

/// A single pass per filter change. Moving the pointer and changing the metric only read this result.
struct HistoryReport: Sendable {
    struct Tool: Identifiable, Sendable {
        let id: String
        let tokens: Int64
        var name: String { AIUsageHistoryRecord.displayName(for: id) }
    }

    struct Day: Sendable {
        var summary = HistorySummary()
        var topTools: [Tool] = []
    }

    let calendar: HistoryCalendar
    let filter: HistoryFilter
    private(set) var summary = HistorySummary()
    private(set) var daily: [String: Day] = [:]
    private(set) var toolOptions: [Tool] = []
    private(set) var rows: [HistoryDetailRow] = []

    init(calendar: HistoryCalendar = HistoryCalendar(), filter: HistoryFilter = HistoryFilter()) {
        self.calendar = calendar
        self.filter = filter
    }

    static func build(_ snapshots: [AIUsageHistorySnapshot], filter: HistoryFilter,
                      calendar: HistoryCalendar) throws -> Self {
        var report = Self(calendar: calendar, filter: filter)
        let start = calendar.start(of: filter.period)
        var options: [String: Int64] = [:]
        var toolsByDay: [String: [String: Int64]] = [:]
        var groups: [String: HistoryDetailRow] = [:]
        for snapshot in snapshots where filter.source == nil || filter.source == snapshot.sourceID {
            for (index, record) in snapshot.records.enumerated() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                guard record.day <= calendar.today else { continue }
                if let start, record.day < start { continue }
                options[record.tool, default: 0] += record.totalTokens
                if let tool = filter.tool, tool != record.tool { continue }
                report.summary.add(record)
                if record.day >= calendar.firstDay {
                    report.daily[record.day, default: Day()].summary.add(record)
                    toolsByDay[record.day, default: [:]][record.tool, default: 0] += record.totalTokens
                }
                if let day = filter.day, day != record.day { continue }
                let key: String
                switch filter.tab {
                case .tools: key = record.tool
                case .models: key = record.model
                case .months: key = String(record.day.prefix(7))
                case .sources: key = snapshot.sourceID
                }
                groups[key, default: detailRow(key, tab: filter.tab, source: snapshot)].summary.add(record)
            }
        }

        try Task.checkCancellation()
        report.toolOptions = sortedTools(options)
        for (day, totals) in toolsByDay {
            report.daily[day]?.topTools = Array(sortedTools(totals).prefix(3))
        }
        report.rows = groups.values.sorted { lhs, rhs in
            if filter.tab == .months { return lhs.id > rhs.id }
            if lhs.summary.tokens == rhs.summary.tokens { return lhs.id < rhs.id }
            return lhs.summary.tokens > rhs.summary.tokens
        }
        return report
    }

    private static func sortedTools(_ totals: [String: Int64]) -> [Tool] {
        totals.map { Tool(id: $0.key, tokens: $0.value) }.sorted {
            $0.tokens == $1.tokens ? $0.id < $1.id : $0.tokens > $1.tokens
        }
    }

    private static func detailRow(_ id: String, tab: HistoryFilter.Tab,
                                  source: AIUsageHistorySnapshot) -> HistoryDetailRow {
        switch tab {
        case .tools: HistoryDetailRow(id: id, name: AIUsageHistoryRecord.displayName(for: id), tool: id)
        case .models, .months: HistoryDetailRow(id: id, name: id)
        case .sources: HistoryDetailRow(id: id, name: source.label,
            subtitle: source.scope == "account" ? "官方账号记录" : "CC Switch · 设备记录")
        }
    }
}
