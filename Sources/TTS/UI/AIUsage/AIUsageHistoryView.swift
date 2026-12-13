import AppKit
import SwiftUI

@MainActor
final class AIUsageHistoryWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var store: AIUsageHistoryStore?

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 790),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "AI 累计用量"
            window.minSize = NSSize(width: 880, height: 630)
            window.isReleasedWhenClosed = false
            let store = AIUsageHistoryStore()
            self.store = store
            window.delegate = self
            window.contentView = NSHostingView(rootView: AIUsageHistoryView(store: store))
            window.center()
            self.window = window
            // A menu-bar app's window can appear before macOS grants it keyboard focus.
            Task { [weak store] in await store?.reload() }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        Task { [weak store] in await store?.reload() }
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        store = nil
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

struct AIUsageHistoryView: View {
    @ObservedObject var store: AIUsageHistoryStore
    @State private var selectedMetric = "tokens"
    @State private var showNotes = false

    private var summary: HistorySummary { store.report.summary }
    private var detailRows: [HistoryDetailRow] { store.report.rows }
    private var detailTab: HistoryFilter.Tab { store.filter.tab }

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
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "chart.bar.xaxis").font(.system(size: 17))
            Text("用量统计").font(.system(size: 17, weight: .semibold))
            Image(systemName: "questionmark.circle").font(.system(size: 11)).foregroundStyle(.tertiary)
                .help("汇总本地会话、CC Switch 与 Cursor 账号记录。Tokens 含缓存，成本是已知用量成本的参考值。")
            Spacer()
            if store.isImporting || store.isLoading { ProgressView().controlSize(.small) }
            if let updated = store.contents.updated {
                Text(updated.formatted(date: .omitted, time: .shortened) + " 更新")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 0) {
                Button {
                    Task {
                        if store.contents.canSync { await store.syncAll() }
                        else { await store.reload(force: true) }
                    }
                } label: {
                    Label(store.isImporting ? "正在更新" : (store.contents.canSync ? "立即同步" : "刷新"), systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12)).padding(.horizontal, 12).frame(height: 30)
                }.buttonStyle(.plain).disabled(store.isImporting || store.isLoading)
                Rectangle().fill(HistoryStyle.border).frame(width: 1, height: 30)
                Menu {
                    Button("导入 Mac CC Switch") { Task { await store.importLocal() } }
                    Button("导入统计文件…") { Task { await store.chooseFile() } }
                    Button("刷新已导入数据") { Task { await store.reload(force: true) } }
                } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12)).frame(width: 33, height: 30)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(store.isImporting || store.isLoading)
            }.background(HistoryStyle.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(HistoryStyle.border, lineWidth: 1))
        }.padding(.horizontal, 24).frame(height: 54)
    }

    private var filters: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(HistoryFilter.Period.allCases, id: \.self) { period in
                    Button { store.filter.period = period } label: {
                        if store.filter.period == period { Label(period.rawValue, systemImage: "checkmark") }
                        else { Text(period.rawValue) }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "calendar")
                    Text(store.filter.period.rawValue)
                    Image(systemName: "chevron.down").font(.system(size: 9))
                }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 31)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 106, height: 31)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(HistoryStyle.border, lineWidth: 1))
            Rectangle().fill(HistoryStyle.border).frame(width: 1, height: 22)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    toolChip("全部", id: nil)
                    ForEach(store.report.toolOptions) { tool in toolChip(tool.name, id: tool.id) }
                }.padding(3)
            }.background(HistoryStyle.muted, in: RoundedRectangle(cornerRadius: 7))
            Menu {
                Button("全部来源") { store.filter.source = nil }
                ForEach(store.snapshots, id: \.sourceID) { s in Button(s.label) { store.filter.source = s.sourceID } }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "desktopcomputer")
                    Text(store.snapshots.first(where: { $0.sourceID == store.filter.source })?.label ?? "全部来源")
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9))
                }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 31)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(maxWidth: 165, minHeight: 31, maxHeight: 31)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(HistoryStyle.border, lineWidth: 1))
        }
    }

    private func toolChip(_ name: String, id: String?) -> some View {
        Button { store.filter.tool = id } label: {
            HStack(spacing: 5) {
                if let id { HistoryToolIcon(tool: id).frame(width: 15, height: 15) }
                if id == nil || store.filter.tool == id { Text(name).font(.system(size: 11, weight: store.filter.tool == id ? .semibold : .regular)) }
            }.padding(.horizontal, 8).frame(height: 26)
                .background(store.filter.tool == id ? HistoryStyle.surface : .clear, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(store.filter.tool == id ? HistoryStyle.border : .clear, lineWidth: 0.7))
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
                    if store.filter.day != nil {
                        Button("清除日期筛选") { store.filter.day = nil }.font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(HistoryStyle.teal)
                    }
                }
                HistoryHeatmap(report: store.report, metric: selectedMetric, selectedDay: $store.filter.day)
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

    private var tokenHeader: String {
        if detailTab == .months { return "Tokens" }
        if detailTab != .models { return "Tokens ↓" }
        switch store.filter.sorting {
        case .most: return "Tokens ↓"
        case .least: return "Tokens ↑"
        default: return "Tokens"
        }
    }

    private var details: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                ForEach(HistoryFilter.Tab.allCases, id: \.self) { tab in detailTabButton(tab) }
                Spacer()
                if detailTab == .models {
                    Picker("分组", selection: $store.filter.grouping) {
                        ForEach(HistoryFilter.Group.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 106).accessibilityLabel("模型分组")
                    Picker("排序", selection: $store.filter.sorting) {
                        ForEach(HistoryFilter.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 140).accessibilityLabel("模型排序")
                }
                if let selectedDay = store.filter.day { Text(selectedDay).font(.system(size: 11)).foregroundStyle(HistoryStyle.teal) }
            }.padding(.horizontal, 16).frame(height: 43)
            HStack(spacing: 12) {
                Text(detailTab.rawValue).frame(maxWidth: .infinity, alignment: .leading)
                tableCell(detailTab == .models && store.filter.sorting == .requests ? "请求数 ↓" : "请求数", width: 78)
                tableCell("新增输入", width: 76)
                tableCell("输出", width: 70)
                tableCell("缓存命中", width: 86)
                tableCell(tokenHeader, width: 90)
                tableCell(detailTab == .models && store.filter.sorting == .speed ? "生成 tok/s ↓" : "生成 tok/s", width: 96)
                    .help("只统计可单独计时的生成片段，排除工具和首字等待。悬停查看样本数与来源。")
                tableCell("成本", width: 90)
            }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 32).background(HistoryStyle.muted)
            if detailTab == .projects {
                Text("按工作目录归组。无目录的账号或历史记录归入「未归属项目」。旧版 Cursor 只列会话数，不估算 Tokens。")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 7)
            }
            if detailRows.isEmpty {
                Text(store.isLoading ? "正在读取本机统计…" : (store.snapshots.isEmpty ? "还没有统计记录。请从右上角菜单导入 Mac 用量或统计文件。" : "没有符合筛选条件的记录")).font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(32)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(detailRows.enumerated()), id: \.element.id) { index, row in
                        if !row.section.isEmpty && (index == 0 || detailRows[index-1].section != row.section) {
                            Text(row.section).font(.system(size: 11, weight: .semibold)).foregroundStyle(HistoryStyle.teal)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
                                .frame(height: 28).background(HistoryStyle.faint)
                        }
                        detailRow(row)
                    }
                }
            }
        }
        .background(HistoryStyle.surface, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(HistoryStyle.border, lineWidth: 1))
    }

    @ViewBuilder
    private func detailRow(_ row: HistoryDetailRow) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                if let tool = row.tool { HistoryToolIcon(tool: tool).frame(width: 17, height: 17) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).lineLimit(1).help(row.name)
                    if !row.subtitle.isEmpty { Text(row.subtitle).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).help(row.subtitle) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            let activityOnly = row.summary.localSessions > 0 && row.summary.requests == 0
            tableCell(activityOnly ? "—" : row.summary.requests.formatted(), width: 78)
            tableCell(activityOnly ? "—" : Self.format(row.summary.input), width: 76)
            tableCell(activityOnly ? "—" : Self.format(row.summary.output), width: 70)
                .help("输出 " + row.summary.output.formatted() + " · 已知推理 Tokens " + (row.summary.reasoning?.formatted() ?? "未上报"))
            tableCell(activityOnly ? "—" : Self.format(row.summary.cache), width: 86)
                .help("缓存读取 " + row.summary.cache.formatted() + " · 缓存写入 " + row.summary.writes.formatted())
            tableCell(activityOnly ? "—" : Self.format(row.summary.tokens), width: 90)
            tableCell(row.summary.speed.text, width: 96)
                .help(row.summary.speed.explanation)
            tableCell(Self.costText(row.summary), width: 90)
                .foregroundStyle(row.summary.cost == nil ? Color.secondary : .primary)
                .help(row.summary.missingPrices > 0 ? "有 \(row.summary.missingPrices.formatted()) 条记录未提供金额" : "模型用量成本参考值")
        }.font(.system(size: 11)).monospacedDigit().padding(.horizontal, 16).frame(height: row.subtitle.isEmpty ? 38 : 45)
        .overlay(alignment: .bottom) {
            if row.id != detailRows.last?.id {
                Rectangle().fill(HistoryStyle.border.opacity(0.65)).frame(height: 0.5)
            }
        }
    }

    private func detailTabButton(_ id: HistoryFilter.Tab) -> some View {
        Button { store.filter.tab = id } label: {
            HStack(spacing: 5) {
                Text(id.rawValue).font(.system(size: 12, weight: detailTab == id ? .medium : .regular))
                if detailTab == id { Text("\(detailRows.count)").font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.vertical, 1).background(HistoryStyle.faint, in: RoundedRectangle(cornerRadius: 3)) }
            }.frame(height: 43)
                .overlay(alignment: .bottom) { if detailTab == id { Rectangle().fill(Color.primary).frame(height: 2) } }
        }.buttonStyle(.plain).foregroundStyle(detailTab == id ? Color.primary : .secondary).accessibilityLabel(id.rawValue)
    }

    private func tableCell(_ text: String, width: CGFloat) -> some View {
        Text(text).lineLimit(1).frame(width: width, alignment: .trailing)
    }

    private var sourceFooter: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                Text(store.contents.schedule)
                Spacer()
                Text("\(store.snapshots.count) 个来源 · 本机 + 账号记录")
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            if summary.missing > 0 || summary.missingPrices > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                    Text(coverageNote).fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: 10)).foregroundStyle(.secondary)
            }
            ForEach(store.contents.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.orange)
            }
            if let message = store.message { Text(message).font(.system(size: 10)).foregroundStyle(.secondary) }
            DisclosureGroup("统计口径", isExpanded: $showNotes) {
                Text("Tokens 含缓存命中与缓存写入，不等于独立文字量。CC Switch 的成本来自模型价格估算，未配置价格的模型可能未计价；Cursor 的 Included 表示套餐内调用，未提供美元金额，成本列以 — 显示。这里的成本不是订阅实付。全部来源按设备、工具和日期在原生会话与 CC Switch 中取用量较高的一份。同日同系列 Grok 账号与本机取较大值，相差 1% 以内优先本机。单选来源显示原始数据。跨设备复制或部分重叠时仍可能有偏差。")
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                Text("生成速度只计算可拆分的输出时段。Codex 采用独立回复片段，旧档仅采用单次无工具、无推理且有首字时钟的回复。Antigravity 采用原生文本流式时长，代理采用扣除首字等待后的生成时长。缺少计时显示 —。悬停输出和缓存列可查看已知推理量和缓存写入。")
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
        return name.flatMap { NSImage(named: $0) }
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

struct HistoryGridLayout {
    let size: CGFloat
    let gap: CGFloat = 3
    var pitch: CGFloat { size + gap }
    var width: CGFloat { pitch * 53 - gap }
    var height: CGFloat { pitch * 7 - gap }

    init(width: CGFloat) {
        size = max(7, min(18, (width - 30 - gap * 52) / 53))
    }

    func rect(_ index: Int) -> CGRect {
        CGRect(x: CGFloat(index / 7) * pitch, y: CGFloat(index % 7) * pitch, width: size, height: size)
    }

    func cell(at point: CGPoint, days: [HistoryCalendar.Day]) -> Int? {
        guard point.x >= 0, point.y >= 0, point.x < width, point.y < height else { return nil }
        let index = Int(point.x / pitch) * 7 + Int(point.y / pitch)
        guard days.indices.contains(index), !days[index].isFuture, rect(index).contains(point) else { return nil }
        return index
    }
}

private struct HistoryHeatmap: View {
    let report: HistoryReport
    let metric: String
    @Binding var selectedDay: String?
    @Environment(\.colorScheme) private var colorScheme
    @State private var gridWidth: CGFloat = 800

    private func value(_ summary: HistorySummary) -> Double {
        switch metric {
        case "cost": summary.cost ?? 0
        case "requests": Double(summary.requests)
        case "cache": summary.cacheRate
        default: Double(summary.tokens)
        }
    }

    private var palette: [Color] {
        colorScheme == .dark
            ? [Color(white: 0.18), Color(red: 0.12, green: 0.27, blue: 0.30), Color(red: 0.07, green: 0.41, blue: 0.47), Color(red: 0.06, green: 0.57, blue: 0.64), Color(red: 0.12, green: 0.72, blue: 0.77)]
            : [Color(red: 0.93, green: 0.93, blue: 0.95), Color(red: 0.78, green: 0.90, blue: 0.92), Color(red: 0.44, green: 0.74, blue: 0.79), Color(red: 0.03, green: 0.56, blue: 0.65), Color(red: 0.05, green: 0.41, blue: 0.49)]
    }

    var body: some View {
        let calendar = report.calendar
        let colors = palette
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Text(calendar.firstDay + " – " + calendar.today)
                    .font(.system(size: 11, weight: .medium))
                Text(metric == "cost" ? "每日参考成本" : metric == "requests" ? "每日请求数" : metric == "cache" ? "每日缓存命中率" : "每日 Tokens")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let layout = HistoryGridLayout(width: geometry.size.width)
                VStack(alignment: .leading, spacing: 5) {
                    ZStack(alignment: .leading) {
                        ForEach(0..<53, id: \.self) { week in
                            let month = calendar.days[week * 7].month
                            if week == 0 || (week > 2 && month != calendar.days[(week - 1) * 7].month) {
                                Text("\(month)月").font(.system(size: 9)).foregroundStyle(.secondary)
                                    .fixedSize().offset(x: 30 + CGFloat(week) * layout.pitch)
                            }
                        }
                    }.frame(height: 14)
                    HStack(alignment: .top, spacing: 6) {
                        VStack(spacing: layout.gap) {
                            ForEach(0..<7, id: \.self) { row in
                                Text(["周一", "", "周三", "", "周五", "", "周日"][row])
                                    .font(.system(size: 8)).foregroundStyle(.secondary).frame(width: 24, height: layout.size)
                            }
                        }
                        grid(layout: layout, colors: colors)
                    }
                }
            }
            .frame(height: 19 + HistoryGridLayout(width: gridWidth).height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .zIndex(1)
            HStack(spacing: 4) {
                Spacer()
                Text("少").padding(.trailing, 3)
                ForEach(0..<5, id: \.self) { i in RoundedRectangle(cornerRadius: 1.5).fill(colors[i]).frame(width: 10, height: 10) }
                Text("多").padding(.leading, 3)
            }.font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func grid(layout: HistoryGridLayout, colors: [Color]) -> some View {
        let maximum = report.daily.values.lazy.map { value($0.summary) }.max() ?? 0
        let dates = report.calendar.days
        let selected = selectedDay
        return Canvas { context, _ in
            for (index, date) in dates.enumerated() {
                let amount = report.daily[date.key].map { value($0.summary) } ?? 0
                let ratio = maximum == 0 ? 0 : amount / maximum
                let intensity = ratio <= 0 ? 0 : ratio < 0.08 ? 1 : ratio < 0.28 ? 2 : ratio < 0.6 ? 3 : 4
                let path = Path(roundedRect: layout.rect(index), cornerRadius: 2)
                context.fill(path, with: .color(colors[intensity].opacity(date.isFuture ? 0.3 : 1)))
                if date.key == selected { context.stroke(path, with: .color(.primary), lineWidth: 1.5) }
            }
        }
        .frame(width: layout.width, height: layout.height)
        .overlay {
            HistoryGridInteraction(report: report, layout: layout, selectedDay: $selectedDay)
        }
        .accessibilityChildren {
            ForEach(dates, id: \.key) { day in
                if !day.isFuture {
                    let summary = report.daily[day.key]?.summary
                    Button("\(day.key)，\(summary?.tokens ?? 0) tokens，\(summary?.requests ?? 0) 次请求") {
                        selectedDay = selectedDay == day.key ? nil : day.key
                    }
                }
            }
        }
    }
}

/// Only the outline and tooltip depend on hover. The bitmap and the table stay unchanged.
private struct HistoryGridInteraction: View {
    let report: HistoryReport
    let layout: HistoryGridLayout
    @Binding var selectedDay: String?
    @State private var hoveredIndex: Int?
    @State private var tooltipHeight: CGFloat = 240

    var body: some View {
        GeometryReader { geometry in
            HistoryGridPointer { point in
                let next = point.flatMap { layout.cell(at: $0, days: report.calendar.days) }
                if hoveredIndex != next { hoveredIndex = next }
            } select: { point in
                guard let index = layout.cell(at: point, days: report.calendar.days) else { return }
                let key = report.calendar.days[index].key
                selectedDay = selectedDay == key ? nil : key
            }
            if let index = hoveredIndex {
                let rect = layout.rect(index)
                let key = report.calendar.days[index].key
                let left = min(max(0, rect.midX - 123), max(0, geometry.size.width - 246))
                let below = geometry.frame(in: .global).minY + rect.midY < tooltipHeight + 70
                let top = below ? rect.maxY + 9 : rect.minY - tooltipHeight - 9
                RoundedRectangle(cornerRadius: 2)
                    .stroke(Color.primary.opacity(0.5), lineWidth: 1.5)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
                HistoryDayTooltip(key: key, weekday: ["星期一", "星期二", "星期三", "星期四", "星期五", "星期六", "星期日"][index % 7],
                                  data: report.daily[key] ?? HistoryReport.Day())
                    .frame(width: 246)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tooltipHeight = $0 }
                    .offset(x: left, y: top)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct HistoryDayTooltip: View {
    let key: String
    let weekday: String
    let data: HistoryReport.Day
    private var summary: HistorySummary { data.summary }
    private var cost: String {
        guard let value = summary.cost, value > 0 || summary.missingPrices == 0 else { return "未计价" }
        return AIUsageHistoryView.money(value)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(key).font(.system(size: 12, weight: .semibold))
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
                    row("生成速度（tok/s）", summary.speed.text)
                }
                row(summary.missingPrices > 0 ? "参考成本 · 已知部分" : "参考成本", cost)
                row("新增输入 / 输出", AIUsageHistoryView.format(summary.input) + " / " + AIUsageHistoryView.format(summary.output))
                row("缓存命中", AIUsageHistoryView.format(summary.cache) + String(format: "  (%.1f%%)", summary.cacheRate * 100))
            }
            if !data.topTools.isEmpty {
                Rectangle().fill(HistoryStyle.border).frame(height: 0.5)
                VStack(spacing: 5) {
                    ForEach(data.topTools) { tool in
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

/// A single AppKit tracking area handles the canvas, including the first click in
/// an inactive menu-bar window. Never intercept mouse events from other windows.
struct HistoryGridPointer: NSViewRepresentable {
    let hover: (CGPoint?) -> Void
    let select: (CGPoint) -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView() }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.hover = hover
        view.select = select
    }

    final class TrackingView: NSView {
        var hover: ((CGPoint?) -> Void)?
        var select: ((CGPoint) -> Void)?
        private var start: CGPoint?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero,
                options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved, .enabledDuringMouseDrag],
                owner: self))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) { hover?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { hover?(nil) }
        override func mouseDragged(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if let start, hypot(point.x - start.x, point.y - start.y) > 3 { self.start = nil }
            hover?(point)
        }
        override func mouseDown(with event: NSEvent) {
            start = convert(event.locationInWindow, from: nil)
            hover?(start)
        }
        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            guard let start else { return }
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - start.x, point.y - start.y) <= 3 { select?(start) }
        }
    }
}
