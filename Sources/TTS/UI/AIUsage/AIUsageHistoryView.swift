import AppKit
import SwiftUI

@MainActor
final class AIUsageHistoryWindowController {
    private var window: NSWindow?
    let store = AIUsageHistoryStore()

    func show() {
        store.reload()
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 790),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "AI 累计用量"
            window.minSize = NSSize(width: 880, height: 630)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: AIUsageHistoryView(store: store))
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private enum HistoryStyle {
    static let teal = Color(red: 0.035, green: 0.52, blue: 0.61)
    static let border = Color.primary.opacity(0.11)
    static let faint = Color.primary.opacity(0.035)
    static let surface = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(calibratedWhite: 0.105, alpha: 1) : .white })
    static let muted = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(calibratedWhite: 0.14, alpha: 1) : NSColor(calibratedWhite: 0.972, alpha: 1) })
}

private struct HistorySummary {
    var tokens: Int64 = 0
    var requests: Int64 = 0
    var input: Int64 = 0
    var output: Int64 = 0
    var cache: Int64 = 0
    var writes: Int64 = 0
    var missing: Int64 = 0
    var missingPrices: Int64 = 0
    var cost: Double?
    let speed: AIUsageHistorySpeed

    init(_ records: [AIUsageHistoryRecord]) {
        speed = AIUsageHistorySpeed(records)
        for r in records {
            tokens += r.totalTokens; requests += r.requests; input += r.inputTokens
            output += r.outputTokens; cache += r.cacheReadTokens; writes += r.cacheWriteTokens
            missing += r.missingTokenRows
            missingPrices += r.missingCostRows ?? (r.costUSD == nil ? r.requests : 0)
            if let value = r.costUSD { cost = (cost ?? 0) + value }
        }
    }

    var cacheRate: Double { input + writes + cache > 0 ? Double(cache) / Double(input + writes + cache) : 0 }
}

private struct HistoryDetailRow: Identifiable {
    var id: String
    var name: String
    var subtitle: String = ""
    var tool: String?
    var summary: HistorySummary
}

struct AIUsageHistoryView: View {
    @ObservedObject var store: AIUsageHistoryStore
    @State private var selectedSource = "all"
    @State private var period = "all"
    @State private var selectedTool = "all"
    @State private var selectedMetric = "tokens"
    @State private var detailTab = "tools"
    @State private var selectedDay: String?
    @State private var showNotes = false
    @Environment(\.colorScheme) private var colorScheme

    private var sourceRecords: [AIUsageHistoryRecord] {
        let now = Date.now
        let calendar = Self.calendar
        let month = Self.dayKey(now).prefix(7)
        let cutoff = calendar.date(byAdding: .day, value: period == "year" ? -364 : -29, to: now) ?? now
        return store.snapshots.filter { selectedSource == "all" || $0.sourceID == selectedSource }
            .flatMap(\.records).filter { r in
                if period == "month" { return r.day.hasPrefix(month) }
                if period == "30" || period == "year" { return r.day >= Self.dayKey(cutoff) }
                return true
            }
    }
    private var records: [AIUsageHistoryRecord] { sourceRecords.filter { selectedTool == "all" || $0.tool == selectedTool } }
    private var summary: HistorySummary { HistorySummary(records) }
    private var detailRecords: [AIUsageHistoryRecord] { records.filter { selectedDay == nil || $0.day == selectedDay } }
    private var toolOptions: [(id: String, name: String)] {
        Dictionary(grouping: sourceRecords, by: \.tool).map { key, rows in
            (id: key, name: AIUsageHistoryRecord.displayName(for: key), total: rows.reduce(Int64(0)) { $0 + $1.totalTokens })
        }.sorted { $0.total > $1.total }.map { (id: $0.id, name: $0.name) }
    }
    private var detailRows: [HistoryDetailRow] {
        if detailTab == "sources" {
            return store.snapshots.filter { selectedSource == "all" || $0.sourceID == selectedSource }.map { snapshot in
                let days = Set(detailRecords.map(\.day))
                let source = snapshot.records.filter { days.contains($0.day) && (selectedTool == "all" || $0.tool == selectedTool) }
                return HistoryDetailRow(id: snapshot.sourceID, name: snapshot.label,
                    subtitle: snapshot.scope == "account" ? "官方账号记录" : "CC Switch · 本机记录", summary: HistorySummary(source))
            }.sorted { $0.summary.tokens > $1.summary.tokens }
        }
        let grouped = Dictionary(grouping: detailRecords) { r in
            detailTab == "models" ? r.model : detailTab == "months" ? String(r.day.prefix(7)) : r.tool
        }
        let rows = grouped.map { key, items in
            HistoryDetailRow(id: key, name: detailTab == "tools" ? (AIUsageHistoryRecord.displayName(for: key)) : key,
                tool: detailTab == "tools" ? key : nil, summary: HistorySummary(items))
        }
        return rows.sorted { detailTab == "months" ? $0.name > $1.name : $0.summary.tokens > $1.summary.tokens }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(HistoryStyle.border).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    filters
                    dashboard
                    details
                    sourceFooter
                }.padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 22)
            }
        }
        .background(HistoryStyle.surface)
        .tint(HistoryStyle.teal)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.reload() }
        .onChange(of: selectedSource) { _, _ in selectedTool = "all"; selectedDay = nil }
        .onChange(of: period) { _, _ in selectedDay = nil }
        .onChange(of: selectedTool) { _, _ in selectedDay = nil }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "chart.bar.xaxis").font(.system(size: 17))
            Text("用量统计").font(.system(size: 17, weight: .semibold))
            Image(systemName: "questionmark.circle").font(.system(size: 11)).foregroundStyle(.tertiary)
                .help("汇总 CC Switch 与 Cursor 的已导入记录。Tokens 含缓存，成本是已知用量成本的参考值。")
            Spacer()
            if store.isImporting { ProgressView().controlSize(.small) }
            if let updated = store.snapshots.compactMap({ historyDate($0.capturedAt) }).max() {
                Text(updated.formatted(date: .omitted, time: .shortened) + " 更新")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 0) {
                Button {
                    if store.canSync { Task { await store.syncAll() } } else { store.reload() }
                } label: {
                    Label(store.isImporting ? "正在同步" : "立即同步", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12)).padding(.horizontal, 12).frame(height: 30)
                }.buttonStyle(.plain).disabled(store.isImporting)
                Rectangle().fill(HistoryStyle.border).frame(width: 1, height: 30)
                Menu {
                    Button("导入 Mac CC Switch") { Task { await store.importLocal() } }
                    Button("导入统计文件…") { store.chooseFile() }
                    Button("刷新已导入数据") { store.reload() }
                } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12)).frame(width: 33, height: 30)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(store.isImporting)
            }.background(HistoryStyle.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(HistoryStyle.border, lineWidth: 1))
        }.padding(.horizontal, 24).frame(height: 54)
    }

    private var filters: some View {
        HStack(spacing: 12) {
            Menu {
                filterTime("全部历史", value: "all")
                filterTime("本月", value: "month")
                filterTime("近 30 天", value: "30")
                filterTime("近一年", value: "year")
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "calendar")
                    Text(["all": "全部", "month": "本月", "30": "近30天", "year": "近一年"][period] ?? "全部")
                    Image(systemName: "chevron.down").font(.system(size: 9))
                }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 31)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(HistoryStyle.border, lineWidth: 1))
            Rectangle().fill(HistoryStyle.border).frame(width: 1, height: 22)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    toolChip("全部", id: "all")
                    ForEach(toolOptions, id: \.id) { tool in toolChip(tool.name, id: tool.id) }
                }.padding(3)
            }.background(HistoryStyle.muted, in: RoundedRectangle(cornerRadius: 7))
            Menu {
                Button("全部来源") { selectedSource = "all" }
                ForEach(store.snapshots, id: \.sourceID) { s in Button(s.label) { selectedSource = s.sourceID } }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "desktopcomputer")
                    Text(store.snapshots.first(where: { $0.sourceID == selectedSource })?.label ?? "全部来源")
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9))
                }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 31)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(maxWidth: 165)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(HistoryStyle.border, lineWidth: 1))
        }
    }

    private func filterTime(_ label: String, value: String) -> some View {
        Button { period = value } label: { if period == value { Label(label, systemImage: "checkmark") } else { Text(label) } }
    }

    private func toolChip(_ name: String, id: String) -> some View {
        Button { selectedTool = id } label: {
            HStack(spacing: 5) {
                if id != "all" { HistoryToolIcon(tool: id).frame(width: 15, height: 15) }
                if id == "all" || selectedTool == id { Text(name).font(.system(size: 11, weight: selectedTool == id ? .semibold : .regular)) }
            }.padding(.horizontal, 8).frame(height: 26)
                .background(selectedTool == id ? HistoryStyle.surface : .clear, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(selectedTool == id ? HistoryStyle.border : .clear, lineWidth: 0.7))
        }.buttonStyle(.plain).help(name).accessibilityLabel("筛选 " + name)
    }

    private var dashboard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                metric("总成本", value: Self.costText(summary), note: summary.missingPrices > 0 ? "部分记录未计价" : "模型价格参考值", id: "cost")
                metric("总请求数", value: summary.requests.formatted(), note: "已导入的使用记录", id: "requests")
                metric("消耗 Tokens", value: Self.format(summary.tokens), note: "新增输入 + 输出 + 缓存", id: "tokens")
                metric("缓存命中率", value: String(format: "%.1f%%", summary.cacheRate * 100), note: "缓存命中 / 全部输入", id: "cache")
            }
            Rectangle().fill(HistoryStyle.border).frame(height: 1)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("用量热力图").font(.system(size: 12, weight: .semibold))
                        Text("最近 53 周的每日用量 · 点选日期查看明细")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selectedDay != nil {
                        Button("清除日期筛选") { selectedDay = nil }.font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(HistoryStyle.teal)
                    }
                }
                HistoryHeatmap(records: records, metric: selectedMetric, selectedDay: $selectedDay)
            }.padding(16)
        }
        .background(HistoryStyle.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(HistoryStyle.border, lineWidth: 1))
        .zIndex(1)
    }

    private func metric(_ title: String, value: String, note: String, id: String) -> some View {
        Button { selectedMetric = id } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                    if id == "cost" { Text("参考").font(.system(size: 8, weight: .medium)).padding(.horizontal, 4).padding(.vertical, 1).background(HistoryStyle.faint, in: RoundedRectangle(cornerRadius: 3)) }
                }
                Text(value).font(.system(size: 25, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                Text(note).font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 14)
                .overlay(alignment: .bottom) { if selectedMetric == id { Rectangle().fill(Color.primary).frame(height: 2) } }
        }.buttonStyle(.plain)
        .help(id == "cost" ? "CC Switch 按模型价格估算。Cursor 的 Included 未提供美元金额，不按 0 元处理。此金额不是订阅实际付款。" : id == "tokens" ? summary.tokens.formatted() + " tokens（含缓存）" : title)
    }

    private var details: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                detailTabButton("工具", id: "tools")
                detailTabButton("模型", id: "models")
                detailTabButton("数据来源", id: "sources")
                detailTabButton("月度汇总", id: "months")
                Spacer()
                if let selectedDay { Text(selectedDay).font(.system(size: 11)).foregroundStyle(HistoryStyle.teal) }
            }.padding(.horizontal, 16).frame(height: 43)
            HStack(spacing: 12) {
                Text(["tools": "工具", "models": "模型", "sources": "来源", "months": "月份"][detailTab] ?? "工具").frame(maxWidth: .infinity, alignment: .leading)
                tableCell("请求数", width: 78)
                tableCell("新增输入", width: 76)
                tableCell("输出", width: 70)
                tableCell("缓存命中", width: 86)
                tableCell(detailTab == "months" ? "Tokens" : "Tokens ↓", width: 90)
                tableCell("速度（tok/s）", width: 96)
                    .help("统一口径：输出 Tokens 合计 ÷ 对应总耗时合计（含等待），以 ≈ 显示。缺少总耗时则显示 —；悬停可查看计时来源、样本范围及纯生成速度。")
                tableCell("成本", width: 90)
            }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 32).background(HistoryStyle.muted)
            if detailRows.isEmpty {
                Text("没有符合筛选条件的记录").font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(32)
            } else {
                ForEach(detailRows) { row in
                    HStack(spacing: 12) {
                        HStack(spacing: 8) {
                            if let tool = row.tool { HistoryToolIcon(tool: tool).frame(width: 17, height: 17) }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name).lineLimit(1).help(row.name)
                                if !row.subtitle.isEmpty { Text(row.subtitle).font(.system(size: 9)).foregroundStyle(.secondary) }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        tableCell(row.summary.requests.formatted(), width: 78)
                        tableCell(Self.format(row.summary.input), width: 76)
                        tableCell(Self.format(row.summary.output), width: 70)
                        tableCell(Self.format(row.summary.cache), width: 86)
                        tableCell(Self.format(row.summary.tokens), width: 90)
                        tableCell(row.summary.speed.text, width: 96)
                            .help(row.summary.speed.explanation)
                        tableCell(Self.costText(row.summary), width: 90)
                            .foregroundStyle(row.summary.cost == nil ? Color.secondary : .primary)
                            .help(row.summary.missingPrices > 0 ? "有 \(row.summary.missingPrices.formatted()) 条记录未提供金额" : "模型用量成本参考值")
                    }.font(.system(size: 11)).monospacedDigit().padding(.horizontal, 16).frame(height: row.subtitle.isEmpty ? 38 : 45)
                    if row.id != detailRows.last?.id { Rectangle().fill(HistoryStyle.border.opacity(0.65)).frame(height: 0.5) }
                }
            }
        }
        .background(HistoryStyle.surface, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(HistoryStyle.border, lineWidth: 1))
    }

    private func detailTabButton(_ title: String, id: String) -> some View {
        Button { detailTab = id } label: {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 12, weight: detailTab == id ? .medium : .regular))
                if detailTab == id { Text("\(detailRows.count)").font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.vertical, 1).background(HistoryStyle.faint, in: RoundedRectangle(cornerRadius: 3)) }
            }.frame(height: 43)
                .overlay(alignment: .bottom) { if detailTab == id { Rectangle().fill(Color.primary).frame(height: 2) } }
        }.buttonStyle(.plain).foregroundStyle(detailTab == id ? Color.primary : .secondary).accessibilityLabel(title)
    }

    private func tableCell(_ text: String, width: CGFloat) -> some View {
        Text(text).lineLimit(1).frame(width: width, alignment: .trailing)
    }

    private var sourceFooter: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                Text(store.scheduleDescription)
                Spacer()
                Text("\(store.snapshots.count) 个来源 · 本机 + 账号记录")
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            if summary.missing > 0 || summary.missingPrices > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                    Text(coverageNote).fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: 10)).foregroundStyle(.secondary)
            }
            ForEach(store.syncWarnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.orange)
            }
            if let message = store.message { Text(message).font(.system(size: 10)).foregroundStyle(.secondary) }
            DisclosureGroup("统计口径", isExpanded: $showNotes) {
                Text("Tokens 含缓存命中与缓存写入，不等于独立文字量。CC Switch 的成本来自模型价格估算，未配置价格的模型可能未计价；Cursor 的 Included 表示套餐内调用，未提供美元金额，成本列以 — 显示。这里的成本不是订阅实付。Cursor / Grok Bot 是账号记录，可包含云端及其他设备；Mac / Windows 是 CC Switch 的本机记录，复制过的会话可能重叠。")
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                Text("速度主列统一为输出 Tokens 合计 ÷ 对应总耗时合计（含等待），不含输入与缓存，标记 ≈。Antigravity 的输出含思考，耗时用原生首字等待加流式时长；Codex 等会话使用日志估算的总耗时，计时精度仍有差异。纯文本流式和扣除首字等待的生成速度仅在悬停说明中补充。缺少总耗时不以其他口径替代；按工具入口分组，无法识别具体任务或子 Agent。")
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private var coverageNote: String {
        var items: [String] = []
        if summary.missing > 0 { items.append("\(summary.missing.formatted()) 条记录未上报 Tokens，未计入总量") }
        if summary.missingPrices > 0 { items.append("\(summary.missingPrices.formatted()) 条记录未提供金额，成本为已知部分") }
        return items.joined(separator: "；")
    }

    static var calendar: Calendar { var c = Calendar(identifier: .iso8601); c.timeZone = TimeZone(identifier: "Asia/Shanghai")!; return c }
    static func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
    static func format(_ value: Int64) -> String {
        if value >= 1_000_000_000 { return String(format: "%.2fB", Double(value) / 1_000_000_000) }
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1fK", Double(value) / 1_000) }
        return value.formatted()
    }
    static func money(_ value: Double) -> String { "$" + value.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(2))) }
    private static func costText(_ summary: HistorySummary) -> String {
        guard let cost = summary.cost, cost > 0 || summary.missingPrices == 0 else { return "—" }
        return money(cost)
    }
}

private struct HistoryToolIcon: View {
    let tool: String
    private var image: NSImage? {
        let name = ["codex": "ProviderIcon-codex", "agy": "ProviderIcon-antigravity", "grokbuild": "ProviderIcon-grok", "grokBot": "ProviderIcon-grok"][tool]
        return name.flatMap { Bundle.main.url(forResource: $0, withExtension: "svg") }.flatMap { NSImage(contentsOf: $0) }
    }
    var body: some View {
        if let image {
            Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
                .foregroundStyle(tool == "agy" ? Color.purple : .primary)
        }
        else {
            Image(systemName: ["claude": "sun.max.fill", "cursor": "cursorarrow.square.fill", "pi": "p.circle", "gemini": "sparkles"][tool] ?? "circle.hexagongrid")
                .resizable().scaledToFit().foregroundStyle(tool == "claude" ? Color(red: 0.77, green: 0.43, blue: 0.29) : .secondary)
        }
    }
}

private struct HistoryHeatmap: View {
    let records: [AIUsageHistoryRecord]
    let metric: String
    @Binding var selectedDay: String?
    @Environment(\.colorScheme) private var colorScheme
    @State private var gridWidth: CGFloat = 900
    @State private var hoveredIndex: Int?
    @State private var tooltipHeight: CGFloat = 240

    private var days: [Date] {
        let calendar = AIUsageHistoryView.calendar
        let week = calendar.dateInterval(of: .weekOfYear, for: .now)!.start
        let start = calendar.date(byAdding: .day, value: -364, to: week)!
        return (0..<371).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
    private var daily: [String: HistorySummary] { Dictionary(grouping: records, by: \.day).mapValues(HistorySummary.init) }
    private func value(_ summary: HistorySummary) -> Double {
        metric == "cost" ? (summary.cost ?? 0) : metric == "requests" ? Double(summary.requests) : metric == "cache" ? summary.cacheRate : Double(summary.tokens)
    }
    private var palette: [Color] {
        colorScheme == .dark
            ? [Color(white: 0.18), Color(red: 0.12, green: 0.27, blue: 0.30), Color(red: 0.07, green: 0.41, blue: 0.47), Color(red: 0.06, green: 0.57, blue: 0.64), Color(red: 0.12, green: 0.72, blue: 0.77)]
            : [Color(red: 0.93, green: 0.93, blue: 0.95), Color(red: 0.78, green: 0.90, blue: 0.92), Color(red: 0.44, green: 0.74, blue: 0.79), Color(red: 0.03, green: 0.56, blue: 0.65), Color(red: 0.05, green: 0.41, blue: 0.49)]
    }
    private func color(_ day: Date, summary: HistorySummary?, maximum: Double) -> Color {
        guard day <= .now, let summary, value(summary) > 0, maximum > 0 else { return palette[0] }
        let ratio = value(summary) / maximum
        return palette[ratio < 0.08 ? 1 : ratio < 0.28 ? 2 : ratio < 0.6 ? 3 : 4]
    }

    var body: some View {
        let dates = days
        let daily = daily
        let maximum = daily.values.map(value).max() ?? 0
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Text(AIUsageHistoryView.dayKey(dates[0]) + " – " + AIUsageHistoryView.dayKey(.now))
                    .font(.system(size: 11, weight: .medium))
                Text(metric == "cost" ? "每日参考成本" : metric == "requests" ? "每日请求数" : metric == "cache" ? "每日缓存命中率" : "每日 Tokens")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let gap: CGFloat = 3
                let size = max(7, min(18, (geometry.size.width - 30 - gap * 52) / 53))
                let pitch = size + gap
                VStack(alignment: .leading, spacing: 5) {
                    ZStack(alignment: .leading) {
                        ForEach(0..<53, id: \.self) { week in
                            let date = dates[week * 7]
                            let month = AIUsageHistoryView.calendar.component(.month, from: date)
                            if week == 0 || (week > 2 && month != AIUsageHistoryView.calendar.component(.month, from: dates[(week - 1) * 7])) {
                                Text("\(month)月").font(.system(size: 9)).foregroundStyle(.secondary)
                                    .fixedSize().offset(x: 30 + CGFloat(week) * pitch)
                            }
                        }
                    }.frame(height: 14)
                    HStack(alignment: .top, spacing: 6) {
                        VStack(spacing: gap) {
                            ForEach(0..<7, id: \.self) { row in
                                Text([0: "周一", 2: "周三", 4: "周五", 6: "周日"][row] ?? "")
                                    .font(.system(size: 8)).foregroundStyle(.secondary).frame(width: 24, height: size)
                            }
                        }
                        HStack(spacing: gap) {
                            ForEach(0..<53, id: \.self) { week in
                                VStack(spacing: gap) {
                                    ForEach(0..<7, id: \.self) { row in
                                        let date = dates[week * 7 + row]
                                        let key = AIUsageHistoryView.dayKey(date)
                                        dayCell(date: date, index: week * 7 + row, summary: daily[key], size: size, maximum: maximum)
                                    }
                                }
                            }
                        }
                    }
                }
                .background(HistoryHeatmapPointer { point in
                    let next = hoveredCell(point, dates: dates, size: size, pitch: pitch)
                    if hoveredIndex != next { hoveredIndex = next }
                })
                .overlay(alignment: .topLeading) {
                    hoverTooltip(dates: dates, geometry: geometry, size: size, pitch: pitch)
                }
            }
            .frame(height: 37 + 7 * max(7, min(18, (gridWidth - 186) / 53)))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .zIndex(1)
            HStack(spacing: 4) {
                Spacer()
                Text("少").padding(.trailing, 3)
                ForEach(0..<5, id: \.self) { i in RoundedRectangle(cornerRadius: 1.5).fill(palette[i]).frame(width: 10, height: 10) }
                Text("多").padding(.leading, 3)
            }.font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .onDisappear { hoveredIndex = nil }
    }

    private func dayCell(date: Date, index: Int, summary: HistorySummary?, size: CGFloat, maximum: Double) -> some View {
        let key = AIUsageHistoryView.dayKey(date)
        let stroke: Color = selectedDay == key ? .primary : hoveredIndex == index ? .primary.opacity(0.5) : .clear
        let description = "\(key)，\((summary?.tokens ?? 0).formatted()) tokens，\((summary?.requests ?? 0).formatted()) 次请求"
        return RoundedRectangle(cornerRadius: 2).fill(color(date, summary: summary, maximum: maximum))
            .frame(width: size, height: size)
            .opacity(date > .now ? 0.3 : 1)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(stroke, lineWidth: 1.5))
            .onTapGesture { if date <= .now { selectedDay = selectedDay == key ? nil : key } }
            .accessibilityLabel(description)
    }

    private func hoveredCell(_ point: CGPoint?, dates: [Date], size: CGFloat, pitch: CGFloat) -> Int? {
        guard let point, point.x >= 30, point.y >= 19 else { return nil }
        let column = Int((point.x - 30) / pitch)
        let row = Int((point.y - 19) / pitch)
        guard (0..<53).contains(column), (0..<7).contains(row),
              (point.x - 30).truncatingRemainder(dividingBy: pitch) < size,
              (point.y - 19).truncatingRemainder(dividingBy: pitch) < size else { return nil }
        let index = column * 7 + row
        return dates[index] <= .now ? index : nil
    }

    @ViewBuilder
    private func hoverTooltip(dates: [Date], geometry: GeometryProxy, size: CGFloat, pitch: CGFloat) -> some View {
        if let index = hoveredIndex {
            let date = dates[index]
            let key = AIUsageHistoryView.dayKey(date)
            let x: CGFloat = 30 + CGFloat(index / 7) * pitch + size / 2
            let y: CGFloat = 19 + CGFloat(index % 7) * pitch + size / 2
            let left: CGFloat = min(max(0, x - 123), max(0, geometry.size.width - 246))
            // Flip below when scrolling leaves too little room above the hovered date.
            let below = geometry.frame(in: .global).minY + y < tooltipHeight + 70
            let top: CGFloat = below ? y + size / 2 + 9 : y - size / 2 - tooltipHeight - 9
            HistoryDayTooltip(date: date, records: records.filter { $0.day == key })
                .frame(width: 246)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tooltipHeight = $0 }
                .offset(x: left, y: top)
                .allowsHitTesting(false)
                .zIndex(1)
        }
    }
}

/// One tracking area for the grid keeps hover feedback independent of the cell tap gestures.
private struct HistoryHeatmapPointer: NSViewRepresentable {
    var onMove: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onMove = onMove
        return view
    }

    func updateNSView(_ nsView: TrackingView, context: Context) { nsView.onMove = onMove }

    final class TrackingView: NSView {
        var onMove: ((CGPoint?) -> Void)?
        private var area: NSTrackingArea?
        private var eventMonitor: Any?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.acceptsMouseMovedEvents = true
            if window != nil {
                // Keep feedback current during a pressed mouse button as well as normal movement.
                eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown]) { [weak self] event in
                    guard let self, event.window === self.window else { return event }
                    let point = self.convert(event.locationInWindow, from: nil)
                    self.onMove?(self.bounds.contains(point) ? point : nil)
                    return event
                }
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
            onMove?(nil)
            super.viewWillMove(toWindow: newWindow)
        }

        override func updateTrackingAreas() {
            if let area { removeTrackingArea(area) }
            let next = NSTrackingArea(rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
                owner: self, userInfo: nil)
            addTrackingArea(next)
            area = next
            super.updateTrackingAreas()
        }

        override func mouseEntered(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
        override func mouseMoved(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { onMove?(nil) }
    }
}

private struct HistoryDayTooltip: View {
    let date: Date
    let records: [AIUsageHistoryRecord]
    private var summary: HistorySummary { HistorySummary(records) }
    private var weekday: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = AIUsageHistoryView.calendar.timeZone
        f.dateFormat = "EEEE"
        return f.string(from: date)
    }
    private var cost: String {
        guard let value = summary.cost, value > 0 || summary.missingPrices == 0 else { return "未计价" }
        return AIUsageHistoryView.money(value)
    }
    private var topTools: [(name: String, tokens: Int64)] {
        Dictionary(grouping: records, by: { AIUsageHistoryRecord.displayName(for: $0.tool) }).map { name, rows in
            (name: name, tokens: rows.reduce(Int64(0)) { $0 + $1.totalTokens })
        }.sorted { $0.tokens > $1.tokens }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(AIUsageHistoryView.dayKey(date)).font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(weekday).foregroundStyle(.secondary).font(.system(size: 10))
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(AIUsageHistoryView.format(summary.tokens)).font(.system(size: 23, weight: .semibold)).monospacedDigit()
                Text("Tokens · 含缓存").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            VStack(spacing: 6) {
                row("请求数", summary.requests.formatted())
                if summary.speed.hasValue {
                    row("输出速度（tok/s）", summary.speed.text)
                }
                row(summary.missingPrices > 0 ? "参考成本 · 已知部分" : "参考成本", cost)
                row("新增输入 / 输出", AIUsageHistoryView.format(summary.input) + " / " + AIUsageHistoryView.format(summary.output))
                row("缓存命中", AIUsageHistoryView.format(summary.cache) + String(format: "  (%.1f%%)", summary.cacheRate * 100))
            }
            if !topTools.isEmpty {
                Rectangle().fill(HistoryStyle.border).frame(height: 0.5)
                VStack(spacing: 5) {
                    ForEach(Array(topTools.prefix(3)), id: \.name) { tool in
                        row(tool.name, AIUsageHistoryView.format(tool.tokens))
                    }
                }
            } else {
                Text("当天暂无已导入记录").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if summary.missing > 0 {
                Text("另有 \(summary.missing.formatted()) 条记录未上报 Tokens")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
            Text("点击日期查看下方明细").font(.system(size: 9)).foregroundStyle(.tertiary)
        }
        .padding(13)
        .background(HistoryStyle.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(HistoryStyle.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .accessibilityElement(children: .combine)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().lineLimit(1)
        }.font(.system(size: 10))
    }
}
