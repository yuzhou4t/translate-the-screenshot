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
    var project: String? = nil
    var projectID: String? = nil
    var localSessions: Int64? = nil
    var reasoningTokens: Int64? = nil
    var projectParts: [ProjectPart]? = nil

    struct ProjectPart: Codable, Sendable {
        var projectID: String?
        var project: String?
        var counts: [Int64]
    }

    var counters: [Int64] { [requests, inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens] }

    func projectRows() -> [Self] {
        guard let parts = projectParts else { return [self] }
        return parts.map { part in
            let n = part.counts
            var row = Self(day: day, tool: tool, model: model, requests: n[0], inputTokens: n[1],
                outputTokens: n[2], cacheReadTokens: n[3], cacheWriteTokens: n[4],
                totalTokens: n.dropFirst().reduce(0,+), missingTokenRows: 0)
            if parts.count == 1 { row = self }
            row.projectID = part.projectID
            row.project = part.project
            row.projectParts = nil
            return row
        }
    }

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
        let projectID: String?
    }
    var bucket: Bucket { Bucket(day: day, tool: tool, model: model, projectID: projectID) }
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
    private var codexSamples: Int64 = 0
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
    private var nativeDays = DayRange()

    init(_ records: [AIUsageHistoryRecord] = []) {
        for record in records { add(record) }
    }

    mutating func add(_ r: AIUsageHistoryRecord) {
        if r.speedTimingSource == "antigravity-native" {
            nativeTextOutput += r.speedOutputTokens ?? 0
            nativeStreamingMs += r.speedGenerationMs ?? 0
            nativeTextSamples += r.speedSamples ?? 0

            if (r.speedSamples ?? 0) > 0 { nativeDays.include(r.day) }
        } else {
            if r.speedTimingSource == "codex-native" { codexSamples += r.speedSamples ?? 0 }
            output += r.speedOutputTokens ?? 0
            generationMs += r.speedGenerationMs ?? 0
            samples += r.speedSamples ?? 0
            if (r.speedSamples ?? 0) > 0 { measuredDays.include(r.day) }
        }
        estimatedOutput += r.estimatedSpeedOutputTokens ?? 0
        estimatedDurationMs += r.estimatedSpeedDurationMs ?? 0
        estimatedSamples += r.estimatedSpeedSamples ?? 0
    }

    var measuredRate: Double? { samples > 0 && generationMs > 0 ? Double(output) * 1000 / Double(generationMs) : nil }
    var estimatedRate: Double? { estimatedSamples > 0 && estimatedDurationMs > 0 ? Double(estimatedOutput) * 1000 / Double(estimatedDurationMs) : nil }
    var nativeTextRate: Double? { nativeTextSamples > 0 && nativeStreamingMs > 0 ? Double(nativeTextOutput) * 1000 / Double(nativeStreamingMs) : nil }
    var sampleCount: Int64 { samples + nativeTextSamples }
    var generationRate: Double? {
        let ms = generationMs + nativeStreamingMs
        guard sampleCount > 0, ms > 0 else { return nil }
        return Double(output + nativeTextOutput) * 1000 / Double(ms)
    }
    var isEstimated: Bool { codexSamples > 0 }
    var hasValue: Bool { generationRate != nil }
    var text: String {
        guard let rate = generationRate else { return "—" }
        return (isEstimated ? "≈" : "") + String(format: "%.1f", rate)
    }
    var explanation: String {
        guard hasValue else {
            return "缺少可独立计时的生成片段。仅有总耗时或用量时不推算速度。"
        }
        var lines = ["生成输出 ÷ 有效生成时长 · \(sampleCount.formatted()) 个样本"]
        if codexSamples > 0 {
            lines.append("Codex \(codexSamples.formatted()) 个样本 · \(measuredDays.text)。按独立回复片段计时，排除工具调用和首字等待，≈ 表示按日志估算。")
        }
        if let rate = nativeTextRate {
            lines.append(String(format: "Antigravity 纯文本流式速度 %.1f tok/s（%lld 个样本，%@）", rate, nativeTextSamples, nativeDays.text))
        }
        if samples > codexSamples {
            lines.append("代理生成样本 \(samples - codexSamples) 个，已扣除首字等待。")
        }
        return lines.joined(separator: "\n")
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
        let sourcePrefix = scope == "native" ? "native:" : scope == "device" ? "cc-switch:" : "cursor-account:"
        guard value.version == 1, ["device", "account", "native"].contains(value.scope),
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
            if let parts = r.projectParts {
                var remaining = r.counters
                var ids = Set<String>()
                guard scope == "device", !parts.isEmpty, parts.count <= 10000, r.missingTokenRows == 0,
                      r.counters.dropFirst().allSatisfy({ (0...1_000_000_000_000_000).contains($0) }),
                      r.counters.dropFirst().reduce(0,+) == r.totalTokens else {
                    throw HistoryError.message("项目用量与来源不符。")
                }
                for part in parts {
                    let id = part.projectID ?? ""
                    guard ids.insert(id).inserted, part.counts.count == 5,
                          (part.projectID == nil && part.project == nil) ||
                          (id.utf8.count == 24 && id.allSatisfy({ $0.isHexDigit }) && (1...120).contains(part.project?.count ?? 0)) else {
                        throw HistoryError.message("历史项目明细无效。")
                    }
                    for i in remaining.indices {
                        guard part.counts[i] >= 0, part.counts[i] <= remaining[i] else {
                            throw HistoryError.message("历史项目明细超出原统计。")
                        }
                        remaining[i] -= part.counts[i]
                    }
                }
                guard remaining.allSatisfy({ $0 == 0 }) else { throw HistoryError.message("历史项目明细不完整。") }
            }
            if let sessions = r.localSessions {
                guard scope == "native", r.tool == "cursor", (1...1_000_000).contains(sessions),
                      r.requests == 0, r.totalTokens == 0 else {
                    throw HistoryError.message("本地会话计数无效。")
                }
            }
            if r.projectID != nil || r.project != nil {
                guard scope == "native", let name = r.project, !name.isEmpty, name.count <= 120,
                      let id = r.projectID, id.utf8.count == 24,
                      id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw HistoryError.message("项目标识无效，已保留原统计。")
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
                  r.speedTimingSource == nil || native || (r.tool == "codex" && r.speedTimingSource == "codex-native"),
                  (r.reasoningTokens ?? 0) >= 0, (r.reasoningTokens ?? 0) <= r.outputTokens,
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
