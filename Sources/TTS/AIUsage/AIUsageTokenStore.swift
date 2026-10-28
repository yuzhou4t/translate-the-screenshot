import Foundation

enum AIUsageTokenPeriod: String, CaseIterable, Identifiable, Sendable {
    case day
    case week
    case month
    case allTime

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .day: "今日"
        case .week: "本周"
        case .month: "本月"
        case .allTime: "全部记录"
        }
    }

    func startDate(now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .day:
            return calendar.startOfDay(for: now)
        case .week:
            return calendar.dateInterval(of: .weekOfYear, for: now)?.start
                ?? calendar.startOfDay(for: now)
        case .allTime:
            return .distantPast
        case .month:
            return calendar.dateInterval(of: .month, for: now)?.start
                ?? calendar.startOfDay(for: now)
        }
    }
}

struct AIUsageTokenSummary: Equatable, Sendable {
    var providerID: AIUsageProviderID
    var period: AIUsageTokenPeriod
    var inputTokens: Int
    var cachedInputTokens: Int
    var outputTokens: Int
    var reasoningTokens: Int
    var source: String
    var updatedAt: Date

    var limitations: [String] = []

    var totalTokens: Int { inputTokens + outputTokens }

    var cacheHitFraction: Double? {
        guard inputTokens > 0 else { return nil }
        return min(max(Double(cachedInputTokens) / Double(inputTokens), 0), 1)
    }
}

struct AIUsageTokenViewState: Equatable, Sendable {
    var summary: AIUsageTokenSummary?
    var isLoading: Bool
    var message: String?
}

enum AIUsageTokenReadError: Error, Equatable, Sendable {
    case unsupported
    case noData
    case readLimited

    var message: String {
        switch self {
        case .unsupported:
            "此服务暂时没有可靠的本地 Token 记录。"
        case .readLimited:
            "记录不可读或超过读取预算，本次未纳入合计。"
        case .noData:
            "所选时间内还没有可统计的 Token 记录。"
        }
    }
}

protocol AIUsageLocalTokenReading: Sendable {
    func read(
        providerID: AIUsageProviderID,
        period: AIUsageTokenPeriod,
        now: Date
    ) async throws -> AIUsageTokenSummary
}

@MainActor
final class AIUsageTokenStore: ObservableObject {
    @Published private var summaries: [String: AIUsageTokenSummary] = [:]
    @Published private var loadingKeys: Set<String> = []
    @Published private var messages: [String: String] = [:]

    private let reader: any AIUsageLocalTokenReading

    init(reader: any AIUsageLocalTokenReading = AIUsageLocalTokenReader()) {
        self.reader = reader
    }

    func state(
        providerID: AIUsageProviderID,
        period: AIUsageTokenPeriod
    ) -> AIUsageTokenViewState {
        let key = Self.key(providerID: providerID, period: period)
        return AIUsageTokenViewState(
            summary: summaries[key],
            isLoading: loadingKeys.contains(key),
            message: messages[key]
        )
    }

    func load(providerID: AIUsageProviderID, period: AIUsageTokenPeriod) {
        let key = Self.key(providerID: providerID, period: period)
        guard !loadingKeys.contains(key) else { return }
        loadingKeys.insert(key)
        messages[key] = nil

        Task { [reader] in
            do {
                let summary = try await reader.read(
                    providerID: providerID,
                    period: period,
                    now: .now
                )
                summaries[key] = summary
            } catch let error as AIUsageTokenReadError {
                summaries[key] = nil
                messages[key] = error.message
            } catch {
                summaries[key] = nil
                messages[key] = "暂时无法读取本地 Token 记录。"
            }
            loadingKeys.remove(key)
        }
    }

    @Published private(set) var refreshingPeriods: Set<AIUsageTokenPeriod> = []
    @Published private(set) var completedPeriods: Set<AIUsageTokenPeriod> = []

    @discardableResult
    func loadOverview(period: AIUsageTokenPeriod) -> Task<Void, Never>? {
        guard !refreshingPeriods.contains(period) else { return nil }
        refreshingPeriods.insert(period)
        let now = Date.now
        return Task { [reader] in
            for id in [AIUsageProviderID.codex, .grok] {
                let key = Self.key(providerID: id, period: period)
                loadingKeys.insert(key)
                messages[key] = nil
                do {
                    summaries[key] = try await reader.read(providerID: id, period: period, now: now)
                } catch let error as AIUsageTokenReadError {
                    summaries[key] = nil
                    messages[key] = error.message
                } catch {
                    summaries[key] = nil
                    messages[key] = "暂时无法读取本地记录，本次未纳入合计。"
                }
                loadingKeys.remove(key)
            }
            completedPeriods.insert(period)
            refreshingPeriods.remove(period)
        }
    }

    private static func key(
        providerID: AIUsageProviderID,
        period: AIUsageTokenPeriod
    ) -> String {
        "\(providerID.rawValue).\(period.rawValue)"
    }
}

struct AIUsageLocalTokenReader: AIUsageLocalTokenReading {
    private let environment: [String: String]
    private let homeDirectory: String

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory()
    ) {
        self.environment = environment
        self.homeDirectory = homeDirectory
    }

    func read(
        providerID: AIUsageProviderID,
        period: AIUsageTokenPeriod,
        now: Date
    ) async throws -> AIUsageTokenSummary {
        try await Task.detached(priority: .utility) {
            switch providerID {
            case .codex:
                return try readCodex(period: period, now: now)
            case .grok:
                return try readGrok(period: period, now: now)
            case .deepSeek, .miniMax, .gemini, .grokBot, .cursor:
                throw AIUsageTokenReadError.unsupported
            }
        }.value
    }

    private func readCodex(
        period: AIUsageTokenPeriod,
        now: Date
    ) throws -> AIUsageTokenSummary {
        let root = environment["CODEX_HOME"]
            ?? URL(fileURLWithPath: homeDirectory).appendingPathComponent(".codex").path
        let since = period.startDate(now: now)
        let roots = ["sessions", "archived_sessions"].map {
            URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent($0)
        }
        var urls: [URL] = []
        var limitations: [String] = []
        var examined = 0
        for directory in roots {
            guard FileManager.default.fileExists(atPath: directory.path) else { continue }
            guard let enumerator = FileManager.default.enumerator(at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in false }) else {
                limitations.append("部分 Codex 目录不可读")
                continue
            }
            for case let url as URL in enumerator {
                examined += 1
                if examined > 20_000 {
                    limitations.append("已达到文件检查上限，部分记录未统计")
                    break
                }
                guard url.pathExtension == "jsonl", let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      (values.contentModificationDate ?? .distantFuture) >= since else { continue }
                urls.append(url)
            }
            if examined > 20_000 { break }
        }
        urls.sort { $0.path < $1.path }
        var seen = Set<String>()
        var remainingBytes = 64 * 1024 * 1024
        var totals = AIUsageTokenCounts.zero
        for url in urls {
            // Rollout filenames end with a stable session UUID, including archived copies.
            let suffix = String(url.deletingPathExtension().lastPathComponent.suffix(36))
            let identity = UUID(uuidString: suffix) == nil ? url.lastPathComponent : suffix
            guard !seen.contains(identity) else { continue }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= remainingBytes,
                  let data = try? Data(contentsOf: url), data.count <= remainingBytes else {
                limitations.append("部分 Codex 记录不可读或超过本次 64 MB 读取预算")
                continue
            }
            remainingBytes -= data.count
            seen.insert(identity)
            totals += Self.parseCodexPeriod(data, since: since, until: now)
        }
        guard totals.totalTokens > 0 else {
            throw limitations.isEmpty ? AIUsageTokenReadError.noData : AIUsageTokenReadError.readLimited
        }
        return AIUsageTokenSummary(
            providerID: .codex,
            period: period,
            inputTokens: totals.input,
            cachedInputTokens: totals.cachedInput,
            outputTokens: totals.output,
            reasoningTokens: totals.reasoning,
            source: "Codex 本机会话与归档 · 按事件时间",
            updatedAt: now,
            limitations: Array(Set(limitations)).sorted()
        )
    }

    private func readGrok(
        period: AIUsageTokenPeriod,
        now: Date
    ) throws -> AIUsageTokenSummary {
        let root = environment["GROK_HOME"]
            ?? URL(fileURLWithPath: homeDirectory).appendingPathComponent(".grok").path
        let url = URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent("logs/unified.jsonl")
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 64 * 1024 * 1024,
              let data = try? Data(contentsOf: url) else {
            if FileManager.default.fileExists(atPath: url.path) { throw AIUsageTokenReadError.readLimited }
            throw AIUsageTokenReadError.noData
        }
        let totals = Self.parseGrokUnifiedLog(
            data,
            since: period.startDate(now: now), until: now
        )
        guard totals.totalTokens > 0 else { throw AIUsageTokenReadError.noData }
        return AIUsageTokenSummary(
            providerID: .grok,
            period: period,
            inputTokens: totals.input,
            cachedInputTokens: totals.cachedInput,
            outputTokens: totals.output,
            reasoningTokens: totals.reasoning,
            source: "Grok 本地统一日志",
            updatedAt: now
        )
    }

    static func parseCodexSessionTail(_ data: Data) -> AIUsageTokenCounts? {
        for line in data.split(separator: 0x0A).reversed() {
            guard line.range(of: Data("\"token_count\"".utf8)) != nil,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "event_msg",
                  let payload = object["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let total = info["total_token_usage"] as? [String: Any] else { continue }
            return AIUsageTokenCounts(
                input: integer(total["input_tokens"]),
                cachedInput: integer(total["cached_input_tokens"]),
                output: integer(total["output_tokens"]),
                reasoning: integer(total["reasoning_output_tokens"])
            )
        }
        return nil
    }

    static func parseGrokUnifiedLog(_ data: Data, since: Date, until: Date = .distantFuture) -> AIUsageTokenCounts {
        var totals = AIUsageTokenCounts.zero
        for line in data.split(separator: 0x0A) {
            guard line.range(of: Data("shell.turn.inference_done".utf8)) != nil,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["msg"] as? String == "shell.turn.inference_done",
                  let timestamp = object["ts"] as? String,
                  let date = parseDate(timestamp),
                  date >= since, date <= until,
                  let context = object["ctx"] as? [String: Any] else { continue }
            totals += AIUsageTokenCounts(
                input: integer(context["prompt_tokens"]),
                cachedInput: integer(context["cached_prompt_tokens"]),
                output: integer(context["completion_tokens"]),
                reasoning: integer(context["reasoning_tokens"])
            )
        }
        return totals
    }

    static func parseCodexPeriod(_ data: Data, since: Date, until: Date) -> AIUsageTokenCounts {
        var previous: AIUsageTokenCounts?
        var totals = AIUsageTokenCounts.zero
        for line in data.split(separator: 0x0A) {
            guard line.range(of: Data("\"token_count\"".utf8)) != nil,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "event_msg",
                  let payload = object["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let total = info["total_token_usage"] as? [String: Any] else { continue }
            let current = counts(total)
            defer { previous = current }
            guard let timestamp = object["timestamp"] as? String,
                  let date = parseDate(timestamp), date >= since, date <= until else { continue }
            if let previous {
                // Repeated cumulative events add nothing. A reset starts a new counter.
                if current.input >= previous.input && current.output >= previous.output {
                    totals += AIUsageTokenCounts(input: current.input - previous.input,
                        cachedInput: max(0, current.cachedInput - previous.cachedInput),
                        output: current.output - previous.output,
                        reasoning: max(0, current.reasoning - previous.reasoning))
                } else {
                    totals += (info["last_token_usage"] as? [String: Any]).map(counts) ?? current
                }
            } else {
                totals += (info["last_token_usage"] as? [String: Any]).map(counts) ?? current
            }
        }
        return totals
    }

    private static func counts(_ object: [String: Any]) -> AIUsageTokenCounts {
        AIUsageTokenCounts(input: max(0, integer(object["input_tokens"])),
            cachedInput: max(0, integer(object["cached_input_tokens"])),
            output: max(0, integer(object["output_tokens"])),
            reasoning: max(0, integer(object["reasoning_output_tokens"])))
    }

    private static func integer(_ value: Any?) -> Int {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) ?? 0 }
        return 0
    }

    private static func parseDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

struct AIUsageTokenCounts: Equatable, Sendable {
    var input: Int
    var cachedInput: Int
    var output: Int
    var reasoning: Int

    static let zero = AIUsageTokenCounts(input: 0, cachedInput: 0, output: 0, reasoning: 0)
    var totalTokens: Int { input + output }

    static func += (lhs: inout AIUsageTokenCounts, rhs: AIUsageTokenCounts) {
        lhs.input += rhs.input
        lhs.cachedInput += rhs.cachedInput
        lhs.output += rhs.output
        lhs.reasoning += rhs.reasoning
    }
}
