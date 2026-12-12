import Foundation
import SQLite3

struct AIUsageHistoryRecord: Codable, Sendable {
    var day: String
    var tool: String
    var model: String
    var requests: Int64
    var inputTokens: Int64
    var outputTokens: Int64
    var cacheReadTokens: Int64
    var cacheWriteTokens: Int64
    var totalTokens: Int64
    var missingTokenRows: Int64
    var costUSD: Double? = nil
    var missingCostRows: Int64? = nil
    var speedOutputTokens: Int64? = nil
    var speedGenerationMs: Int64? = nil
    var speedSamples: Int64? = nil
    var estimatedSpeedOutputTokens: Int64? = nil
    var estimatedSpeedDurationMs: Int64? = nil
    var estimatedSpeedSamples: Int64? = nil
    var speedTimingSource: String? = nil

    private static let toolNames = [
        "codex": "Codex", "agy": "Antigravity", "gemini": "Gemini CLI",
        "grokbuild": "Grok Build", "grokBot": "Grok Bot", "cursor": "Cursor",
        "claude": "Claude Code", "pi": "Pi", "opencode": "OpenCode"
    ]

    static func displayName(for tool: String) -> String { toolNames[tool] ?? tool }

    struct Bucket: Hashable {
        let day: String
        let tool: String
        let model: String
    }
    var bucket: Bucket { Bucket(day: day, tool: tool, model: model) }
}

/// Keep measured generation time and estimated session duration separate when combining models/devices.
struct AIUsageHistorySpeed: Sendable {
    private(set) var output: Int64 = 0
    private(set) var generationMs: Int64 = 0
    private(set) var samples: Int64 = 0
    private(set) var estimatedOutput: Int64 = 0
    private(set) var estimatedDurationMs: Int64 = 0
    private(set) var estimatedSamples: Int64 = 0
    private(set) var nativeTextSamples: Int64 = 0
    private var nativeTextOutput: Int64 = 0
    private var nativeStreamingMs: Int64 = 0
    private var nativeOverallSamples: Int64 = 0
    private struct DayRange: Sendable {
        var first = ""
        var last = ""

        mutating func include(_ day: String) {
            if first.isEmpty || day < first { first = day }
            if day > last { last = day }
        }

        var text: String { "\(first) 至 \(last)" }
    }
    private var measuredDays = DayRange()
    private var estimatedDays = DayRange()
    private var nativeDays = DayRange()

    init(_ records: [AIUsageHistoryRecord] = []) {
        for record in records { add(record) }
    }

    mutating func add(_ r: AIUsageHistoryRecord) {
        if r.speedTimingSource == "antigravity-native" {
            nativeTextOutput += r.speedOutputTokens ?? 0
            nativeStreamingMs += r.speedGenerationMs ?? 0
            nativeTextSamples += r.speedSamples ?? 0
            nativeOverallSamples += r.estimatedSpeedSamples ?? 0
            if (r.speedSamples ?? 0) > 0 { nativeDays.include(r.day) }
        } else {
            output += r.speedOutputTokens ?? 0
            generationMs += r.speedGenerationMs ?? 0
            samples += r.speedSamples ?? 0
            if (r.speedSamples ?? 0) > 0 { measuredDays.include(r.day) }
        }
        estimatedOutput += r.estimatedSpeedOutputTokens ?? 0
        estimatedDurationMs += r.estimatedSpeedDurationMs ?? 0
        estimatedSamples += r.estimatedSpeedSamples ?? 0
        if (r.estimatedSpeedSamples ?? 0) > 0 { estimatedDays.include(r.day) }
    }

    var measuredRate: Double? { samples > 0 && generationMs > 0 ? Double(output) * 1000 / Double(generationMs) : nil }
    var estimatedRate: Double? { estimatedSamples > 0 && estimatedDurationMs > 0 ? Double(estimatedOutput) * 1000 / Double(estimatedDurationMs) : nil }
    var nativeTextRate: Double? { nativeTextSamples > 0 && nativeStreamingMs > 0 ? Double(nativeTextOutput) * 1000 / Double(nativeStreamingMs) : nil }
    // The comparison column always uses output / total elapsed time, including wait.
    // Generation-only and native text clocks remain supplementary and never replace it.
    var isEstimated: Bool { estimatedRate != nil }
    var hasValue: Bool { estimatedRate != nil }
    var text: String {
        guard let rate = estimatedRate else { return "—" }
        return "≈" + String(format: "%.1f", rate)
    }
    var explanation: String {
        var result: String
        if estimatedRate != nil {
            result = "统一比较口径：输出 Tokens 合计 ÷ 对应总耗时合计（含等待）。不含输入与缓存，不平均每条请求的速度。\n\(estimatedSamples.formatted()) 个样本 · \(estimatedDays.text)\n仅计输出不少于 200 Tokens、总耗时不少于 1 秒的明细。"
            if nativeOverallSamples > 0 {
                result += "\nAntigravity 使用含思考的输出 Tokens，以及原生首字等待 + 流式时长。"
            }
            if estimatedSamples > nativeOverallSamples {
                result += "\n其他样本使用代理总耗时或会话日志估算时长，计时精度与原生记录不同。"
            }
            result += "\n≈ 标记含等待的整体速率。"
        } else {
            result = "缺少含等待的总耗时样本，无法按统一口径比较；主列显示 —。"
        }
        if let rate = nativeTextRate {
            result += String(format: "\n补充：Antigravity 纯文本流式速度 %.1f tok/s（%lld 个样本，%@），不含思考 Tokens 和首字等待，不用于主列比较。", rate, nativeTextSamples, nativeDays.text)
        }
        if let rate = measuredRate {
            result += String(format: "\n补充：路由生成速度 %.1f tok/s（%lld 个样本，%@），已扣除首字等待，不用于主列比较。", rate, samples, measuredDays.text)
        }
        return result
    }
}

struct AIUsageHistorySnapshot: Codable, Sendable {
    var version: Int
    var sourceID: String
    var label: String
    var scope: String
    var capturedAt: String
    var records: [AIUsageHistoryRecord]
    var timingWarning: String? = nil

    static let maxBytes = 32 * 1024 * 1024

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxBytes else { throw HistoryError.message("统计文件超过 32 MB。") }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate()
        return value
    }

    func validate() throws {
        let value = self
        let sourcePrefix = scope == "device" ? "cc-switch:" : "cursor-account:"
        guard value.version == 1, ["device", "account"].contains(value.scope),
              value.sourceID.hasPrefix(sourcePrefix), sourceID.count > sourcePrefix.count,
              value.sourceID.count <= 200, !value.label.isEmpty, value.label.count <= 120,
              value.records.count <= 150_000, historyDate(value.capturedAt) != nil,
              (value.timingWarning?.count ?? 0) <= 300 else {
            throw HistoryError.message("无法识别统计文件格式；已有数据已保留。")
        }
        var keys = Set<AIUsageHistoryRecord.Bucket>()
        keys.reserveCapacity(value.records.count)
        var days = Set<String>()
        let dayFormat = ISO8601DateFormatter()
        dayFormat.formatOptions = [.withFullDate]
        var counters = [Int64](repeating: 0, count: 13)
        for r in value.records {
            if days.insert(r.day).inserted {
                guard r.day.utf8.count == 10, let date = dayFormat.date(from: r.day),
                      dayFormat.string(from: date) == r.day else {
                    throw HistoryError.message("统计日期无效，未覆盖已有数据。")
                }
            }
            guard r.model.count <= 300, r.tool.count <= 100,
                  [r.requests, r.inputTokens, r.outputTokens, r.cacheReadTokens, r.cacheWriteTokens,
                   r.totalTokens, r.missingTokenRows].allSatisfy({ $0 >= 0 && $0 <= 1_000_000_000_000_000 }),
                  r.missingTokenRows <= r.requests,
                  r.costUSD.map({ $0.isFinite && $0 >= 0 && $0 <= 1_000_000_000_000 }) ?? true,
                  (r.missingCostRows ?? 0) >= 0, (r.missingCostRows ?? 0) <= r.requests,
                  keys.insert(r.bucket).inserted else {
                throw HistoryError.message("统计记录存在异常，未覆盖已有数据。")
            }
            let timing = [r.speedOutputTokens ?? 0, r.speedGenerationMs ?? 0, r.speedSamples ?? 0,
                          r.estimatedSpeedOutputTokens ?? 0, r.estimatedSpeedDurationMs ?? 0, r.estimatedSpeedSamples ?? 0]
            let native = r.speedTimingSource == "antigravity-native" && r.tool == "agy"
            guard timing.allSatisfy({ $0 >= 0 && $0 <= 1_000_000_000_000_000 }),
                  r.speedTimingSource == nil || native,
                  // One call can contribute to both elapsed and generation-only clocks.
                  max(timing[2], timing[5]) <= r.requests,
                  max(timing[0], timing[3]) <= r.outputTokens,
                  (timing[2] == 0 ? timing[0] == 0 && timing[1] == 0 : timing[0] > 0 && timing[1] > 0),
                  (timing[5] == 0 ? timing[3] == 0 && timing[4] == 0 : timing[3] > 0 && timing[4] > 0) else {
                throw HistoryError.message("速度计时数据不完整，未覆盖已有统计。")
            }
            let values = [r.requests, r.inputTokens, r.outputTokens, r.cacheReadTokens,
                          r.cacheWriteTokens, r.totalTokens, r.missingTokenRows] + timing
            for i in counters.indices {
                guard counters[i] + values[i] <= 1_000_000_000_000_000 else {
                    throw HistoryError.message("统计总量超出支持范围，未覆盖已有数据。")
                }
                counters[i] += values[i]
            }
        }
    }
}

enum HistoryError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let value) = self { value } else { nil } }
}

func historyDate(_ string: String) -> Date? {
    ISO8601DateFormatter().date(from: string)
}

enum CCSwitchHistoryReader {
    static func read(database: URL, sqlURL: URL, sourceID: String, label: String) throws -> AIUsageHistorySnapshot {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw HistoryError.message("未找到可读取的 CC Switch 数据库，请先在 CC Switch 中同步用量。")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 4000)
        let sql = try String(contentsOf: sqlURL, encoding: .utf8)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw HistoryError.message("CC Switch 数据格式不兼容；请使用支持用量统计的新版。")
        }
        defer { sqlite3_finalize(statement) }
        // This SELECT (including both CTE branches) holds one SQLite read snapshot.
        var records: [AIUsageHistoryRecord] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard records.count < 150_000 else { throw HistoryError.message("统计记录过多，已停止导入。") }
            func text(_ i: Int32) -> String { sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
            func n(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
            records.append(AIUsageHistoryRecord(day: text(0), tool: text(1), model: text(2), requests: n(3),
                inputTokens: n(4), outputTokens: n(5), cacheReadTokens: n(6), cacheWriteTokens: n(7),
                totalTokens: n(8), missingTokenRows: n(9),
                costUSD: sqlite3_column_type(statement, 10) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 10),
                missingCostRows: n(11),
                speedOutputTokens: n(12), speedGenerationMs: n(13), speedSamples: n(14),
                estimatedSpeedOutputTokens: n(15), estimatedSpeedDurationMs: n(16), estimatedSpeedSamples: n(17)))
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw HistoryError.message("CC Switch 正在更新或读取失败，旧数据已保留，请稍后重试。") }
        return AIUsageHistorySnapshot(version: 1, sourceID: sourceID, label: label, scope: "device",
            capturedAt: ISO8601DateFormatter().string(from: .now), records: records)
    }

    static var sqlURL: URL? {
        Bundle.main.url(forResource: "cc-switch-usage", withExtension: "sql")
    }
}
