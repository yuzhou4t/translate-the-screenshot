import Foundation

struct HistorySummary: Sendable {
    var localSessions: Int64 = 0
    var tokens: Int64 = 0
    var requests: Int64 = 0
    var input: Int64 = 0
    var output: Int64 = 0
    var reasoning: Int64?
    var cache: Int64 = 0
    var writes: Int64 = 0
    var missing: Int64 = 0
    var missingPrices: Int64 = 0
    var cost: Double?
    var speed = AIUsageHistorySpeed()

    mutating func add(_ record: AIUsageHistoryRecord) {
        localSessions += record.localSessions ?? 0
        tokens += record.totalTokens
        requests += record.requests
        input += record.inputTokens
        output += record.outputTokens
        if let count = record.reasoningTokens { reasoning = (reasoning ?? 0) + count }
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
    var section = ""
    var subtitle: String = ""
    var tool: String?
    var summary = HistorySummary()
}

struct HistoryFilter: Equatable, Sendable {
    enum Period: String, CaseIterable, Sendable {
        case all = "全部历史", month = "本月", last30 = "近 30 天", year = "近一年"
    }
    enum Tab: String, CaseIterable, Sendable {
        case tools = "工具", projects = "项目", models = "模型", sources = "数据来源", months = "月度汇总"
    }
    var source: String?
    var period = Period.all
    var tool: String?
    var day: String?
    var tab = Tab.tools
    enum Group: String, CaseIterable {
        case none = "不分组", vendor = "按厂商", agent = "按 Agent"
    }
    enum Sort: String, CaseIterable {
        case most = "用量从高到低", least = "用量从低到高", requests = "请求数从高到低", speed = "生成速度从快到慢", name = "模型名称 A–Z"
    }
    var grouping = Group.none
    var sorting = Sort.most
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
        let coverage = HistoryCoverage(filter.source == nil ? snapshots : [])
        for snapshot in snapshots where filter.source == nil || filter.source == snapshot.sourceID {
            for (index, record) in snapshot.records.enumerated() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                guard coverage.includes(snapshot, record), record.day <= calendar.today else { continue }
                if let start, record.day < start { continue }
                options[record.tool, default: 0] += record.totalTokens
                if let tool = filter.tool, tool != record.tool { continue }
                if record.localSessions != nil && filter.tab != .projects { continue }
                report.summary.add(record)
                if record.day >= calendar.firstDay {
                    report.daily[record.day, default: Day()].summary.add(record)
                    toolsByDay[record.day, default: [:]][record.tool, default: 0] += record.totalTokens
                }
                if let day = filter.day, day != record.day { continue }
                if filter.tab == .projects, record.projectParts != nil {
                    for part in record.projectRows() {
                        let id = part.projectID ?? ""
                        groups[id, default: detailRow(id, tab: .projects, source: snapshot, record: part)].summary.add(part)
                    }
                    continue
                }
                let key: String
                switch filter.tab {
                case .tools: key = record.tool
                case .projects: key = record.projectID ?? ""
                case .models:
                    let section: String
                    switch filter.grouping {
                    case .none: section = ""
                    case .vendor: section = vendor(record.model)
                    case .agent: section = AIUsageHistoryRecord.displayName(for: record.tool)
                    }
                    let id = section.isEmpty ? record.model : "\(section.utf8.count):" + section + record.model
                    groups[id, default: HistoryDetailRow(id: id, name: record.model, section: section)].summary.add(record)
                    continue
                case .months: key = String(record.day.prefix(7))
                case .sources: key = snapshot.sourceID
                }
                groups[key, default: detailRow(key, tab: filter.tab, source: snapshot, record: record)].summary.add(record)
            }
        }

        try Task.checkCancellation()
        report.toolOptions = sortedTools(options)
        for (day, totals) in toolsByDay {
            report.daily[day]?.topTools = Array(sortedTools(totals).prefix(3))
        }
        report.rows = groups.values.sorted { lhs, rhs in
            if filter.tab == .months { return lhs.id > rhs.id }
            if filter.tab == .models {
                if lhs.section != rhs.section { return lhs.section < rhs.section }
                switch filter.sorting {
                case .name: return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                case .speed where lhs.summary.speed.generationRate != rhs.summary.speed.generationRate:
                    return (lhs.summary.speed.generationRate ?? -1) > (rhs.summary.speed.generationRate ?? -1)
                case .requests where lhs.summary.requests != rhs.summary.requests:
                    return lhs.summary.requests > rhs.summary.requests
                case .least where lhs.summary.tokens != rhs.summary.tokens: return lhs.summary.tokens < rhs.summary.tokens
                default: break
                }
            }
            if lhs.summary.tokens == rhs.summary.tokens { return lhs.id < rhs.id }
            return lhs.summary.tokens > rhs.summary.tokens
        }
        if filter.tab == .projects {
            let names = Dictionary(grouping: report.rows, by: \.name)
            for i in report.rows.indices {
                let row = report.rows[i]
                var labels: [String] = []
                if (names[row.name]?.count ?? 0) > 1 { labels.append("目录 " + row.id.prefix(6)) }
                if row.summary.localSessions > 0 { labels.append("旧版 Cursor \(row.summary.localSessions) 个会话") }
                report.rows[i].subtitle = labels.joined(separator: " · ")
            }
        }
        return report
    }

    private static func vendor(_ model: String) -> String {
        let name = model.lowercased()
        for (prefix, label) in [("gpt-", "OpenAI"), ("codex-", "OpenAI"), ("claude-", "Anthropic"),
                                ("gemini-", "Google"), ("grok-", "xAI"), ("cursor-grok-", "xAI"),
                                ("deepseek-", "DeepSeek"), ("minimax-", "MiniMax"), ("composer-", "Cursor")] {
            if name.hasPrefix(prefix) { return label }
        }
        return "未识别厂商"
    }

    private static func sortedTools(_ totals: [String: Int64]) -> [Tool] {
        totals.map { Tool(id: $0.key, tokens: $0.value) }.sorted {
            $0.tokens == $1.tokens ? $0.id < $1.id : $0.tokens > $1.tokens
        }
    }

    private static func detailRow(_ id: String, tab: HistoryFilter.Tab,
                                  source: AIUsageHistorySnapshot, record: AIUsageHistoryRecord) -> HistoryDetailRow {
        switch tab {
        case .tools: HistoryDetailRow(id: id, name: AIUsageHistoryRecord.displayName(for: id), tool: id)
        case .projects: HistoryDetailRow(id: id, name: record.project ?? "未归属项目")
        case .models, .months: HistoryDetailRow(id: id, name: id)
        case .sources: HistoryDetailRow(id: id, name: source.label,
            subtitle: source.scope == "account" ? "官方账号记录" : source.scope == "native" ? "原生会话记录" : "CC Switch · 设备记录")
        }
    }
}


/// Aggregate exports have no call IDs. Pick a single ledger per device, tool and
/// Shanghai day before applying any filters. A specific source remains auditable.
private struct HistoryCoverage {
    struct Local: Hashable {
        let device: Substring
        let day: String
        let tool: String
    }
    struct Family: Hashable {
        let day: String
        let model: String
    }
    private var native = Set<Local>()
    private var device = Set<Local>()
    private var preferCloud = Set<Family>()
    private var preferLocal = Set<Family>()

    static func local(_ s: AIUsageHistorySnapshot, _ r: AIUsageHistoryRecord) -> Local {
        Local(device: s.sourceID.drop(while: { $0 != ":" }), day: r.day, tool: r.tool)
    }

    static func family(_ r: AIUsageHistoryRecord) -> Family? {
        guard r.tool == "cursor" || r.tool == "grokbuild" else { return nil }
        var name = r.model.lowercased()
        if name.hasPrefix("cursor-") { name.removeFirst(7) }
        guard name.hasPrefix("grok-"), !name.hasPrefix("grok-bot-") else { return nil }
        for suffix in ["-fast", "-xhigh", "-high", "-medium", "-low", "-build"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        return Family(day: r.day, model: name)
    }

    init(_ snapshots: [AIUsageHistorySnapshot]) {
        var localTotals: [Local: Int64] = [:], ccTotals: [Local: Int64] = [:]
        for s in snapshots where s.scope != "account" {
            for r in s.records where ["agy", "codex", "grokbuild"].contains(r.tool) {
                let k = Self.local(s, r)
                if s.scope == "native" { localTotals[k, default: 0] += r.totalTokens }
                else { ccTotals[k, default: 0] += r.totalTokens }
            }
        }
        for (k, count) in localTotals {
            if count >= ccTotals[k, default: 0] { native.insert(k) }
            else { device.insert(k) }
        }
        var cloud: [Family: Int64] = [:], local: [Family: Int64] = [:]
        for s in snapshots {
            for r in s.records {
                guard let k = Self.family(r), includes(s, r) else { continue }
                if s.scope == "account" { cloud[k, default: 0] += r.totalTokens }
                else if r.tool == "grokbuild" { local[k, default: 0] += r.totalTokens }
            }
        }
        for (k, count) in local {
            guard let remote = cloud[k], count > 0 else { continue }
            // Within 1% retain local project attribution, otherwise take the larger ledger.
            if Double(count) >= Double(remote) * 0.99 { preferLocal.insert(k) }
            else { preferCloud.insert(k) }
        }
    }

    func includes(_ s: AIUsageHistorySnapshot, _ r: AIUsageHistoryRecord) -> Bool {
        if s.scope == "native", device.contains(Self.local(s, r)) { return false }
        if s.scope == "device", native.contains(Self.local(s, r)) { return false }
        guard let k = Self.family(r) else { return true }
        if s.scope == "account" { return !preferLocal.contains(k) }
        return r.tool != "grokbuild" || !preferCloud.contains(k)
    }
}
