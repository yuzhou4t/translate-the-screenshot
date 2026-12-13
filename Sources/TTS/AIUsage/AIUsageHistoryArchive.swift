import CryptoKit
import Foundation

/// Disk, SQLite and JSON work never runs on the UI actor. The archive lives only while its window is open.
actor AIUsageHistoryArchive {
    struct Contents: Sendable {
        var snapshots: [AIUsageHistorySnapshot] = []
        var updated: Date?
        var schedule = "尚未配置自动导入"
        var warnings: [String] = []
        var canSync = false
        var needsDailySync = false
        let revision = UUID()
    }

    private struct Stamp: Equatable {
        let size: Int?
        let modified: Date?
        let fileID: UInt64?
    }

    private let directory: URL
    private let configURL: URL
    private let fileManager = FileManager.default
    private var lastListing: [URL: Stamp]?
    private var contents = Contents()
    // Share the current winners' copy-on-write arrays. Never retain superseded duplicates.
    private var currentFiles: [URL: AIUsageHistorySnapshot] = [:]
    private var readableSources: [String: String] = [:]

    init(directory: URL) {
        self.directory = directory
        configURL = directory.deletingLastPathComponent().appendingPathComponent("UsageSync/config.json")
    }

    private func files() throws -> [URL] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func read(_ url: URL, limit: Int = AIUsageHistorySnapshot.maxBytes) throws -> Data {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) <= limit else {
            throw HistoryError.message("请选择不超过 \(limit / 1_048_576) MB 的统计文件。")
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private func configuration(_ url: URL) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: read(url, limit: 1_048_576)) as? [String: Any] ?? [:]
    }

    func load(force: Bool = false) throws -> Contents {
        let urls = try files()
        let statusURL = directory.appendingPathComponent("sync-status.state")
        var listing: [URL: Stamp] = [:]
        for url in urls + [statusURL, configURL] where fileManager.fileExists(atPath: url.path) {
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            listing[url] = Stamp(size: attributes[.size] as? Int,
                                 modified: attributes[.modificationDate] as? Date,
                                 fileID: attributes[.systemFileNumber] as? UInt64)
        }
        if !force, listing == lastListing { return contents }
        var result = Contents()
        result.canSync = listing[configURL] != nil
        if let config = try? configuration(statusURL), config["enabled"] as? Bool == true {
            result.schedule = (config["schedule"] as? String ?? "每月 15 日") + " · 错过后补跑"
            let sources = config["sources"] as? [String: [String: Any]] ?? [:]
            result.needsDailySync = sources["Native"]?["attemptDate"] as? String != HistoryCalendar.dayKey(.now)
            result.warnings = sources.values.compactMap {
                $0["status"] as? String == "error" ? $0["message"] as? String : nil
            }
        }
        if result.canSync && listing[statusURL] == nil { result.needsDailySync = true }
        if urls.count > 32 { result.warnings.append("统计文件超过 32 个，仅显示按文件名排序的前 32 个。") }
        var newest: [String: (snapshot: AIUsageHistorySnapshot, date: Date, file: URL)] = [:]
        var sources: [String: String] = [:]
        for url in urls.prefix(32) {
            try Task.checkCancellation()
            do {
                let snapshot: AIUsageHistorySnapshot
                if !force, let stamp = listing[url], stamp == lastListing?[url], let cached = currentFiles[url] {
                    snapshot = cached
                } else {
                    snapshot = try AIUsageHistorySnapshot.decode(read(url))
                }
                guard let stamp = historyDate(snapshot.capturedAt) else { continue }
                sources[url.lastPathComponent] = snapshot.sourceID
                if let old = newest[snapshot.sourceID], old.date >= stamp { continue }
                newest[snapshot.sourceID] = (snapshot, stamp, url)
            } catch {
                result.warnings.append("有统计文件无法读取，其他来源仍可查看。")
            }
        }
        result.snapshots = newest.values.map(\.snapshot).sorted {
            $0.label == $1.label ? $0.sourceID < $1.sourceID : $0.label < $1.label
        }
        result.updated = newest.values.map(\.date).max()
        result.warnings += result.snapshots.compactMap(\.timingWarning)
        result.warnings = Set(result.warnings).sorted()
        contents = result
        currentFiles = Dictionary(uniqueKeysWithValues: newest.values.map { ($0.file, $0.snapshot) })
        readableSources = sources
        lastListing = listing
        return result
    }

    func importFile(_ url: URL) throws -> Contents {
        try save(AIUsageHistorySnapshot.decode(read(url)))
    }

    func save(_ incoming: AIUsageHistorySnapshot) throws -> Contents {
        try incoming.validate()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Share the Python sync process's advisory lock for the entire read/merge/replace.
        let lock = try acquireLock()
        defer { close(lock) }
        let name = SHA256.hash(data: Data(incoming.sourceID.utf8)).map { String(format: "%02x", $0) }.joined()
        let destination = directory.appendingPathComponent(name + ".json")
        let urls = try files()
        let replacing = fileManager.fileExists(atPath: destination.path)
        guard urls.count < 32 || (urls.count == 32 && replacing) else {
            throw HistoryError.message("统计目录已达到 32 个文件的上限，未覆盖已有数据。")
        }
        let existing = try load().snapshots.first { $0.sourceID == incoming.sourceID }
        // Directory enumeration can return relative URLs. Compare file names inside this
        // directory, since equal paths do not imply equal Foundation URL base references.
        if replacing && readableSources[destination.lastPathComponent] != incoming.sourceID {
            throw HistoryError.message("已有文件损坏或来源不匹配，未覆盖已有数据。")
        }
        var snapshot = incoming
        if let existing {
            guard let old = historyDate(existing.capturedAt), let new = historyDate(incoming.capturedAt), old <= new else {
                throw HistoryError.message("该文件早于已导入的记录，已保留较新的数据。")
            }
            snapshot.mergeHistory(from: existing)
            try snapshot.validate()
        }
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= AIUsageHistorySnapshot.maxBytes else { throw HistoryError.message("合并后的统计文件超过 32 MB。") }
        try data.write(to: destination, options: .atomic)
        // Atomic replacement changes the file identity. Other devices' files still match.
        return try load()
    }

    private func acquireLock() throws -> Int32 {
        let path = configURL.deletingPathExtension().appendingPathExtension("lock").path
        let descriptor = fileManager.fileExists(atPath: configURL.path)
            ? open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            : open(directory.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            if descriptor >= 0 { close(descriptor) }
            throw HistoryError.message("已有同步任务在运行或无法锁定统计文件，请稍后再试。")
        }
        return descriptor
    }

    func importLocal(sqlURL: URL) async throws -> Contents {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let identity = directory.appendingPathComponent("device-id.txt")
        let config = try? configuration(configURL)
        let deviceID: String
        if let existing = try? String(contentsOf: identity, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            deviceID = existing
        } else {
            deviceID = config?["deviceID"] as? String ?? UUID().uuidString.lowercased()
            try deviceID.write(to: identity, atomically: true, encoding: .utf8)
        }
        let database = fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".cc-switch/cc-switch.db")
        if let python = config?["python"] as? String {
            let output = fileManager.temporaryDirectory.appendingPathComponent("tts-local-usage-\(UUID().uuidString).json")
            defer { try? fileManager.removeItem(at: output) }
            let script = configURL.deletingLastPathComponent().appendingPathComponent("usage_history.py")
            let status = try await run(python, [script.path, "--db", database.path, "--sql", sqlURL.path,
                "--device-id", deviceID, "--label", "Mac", "--output", output.path])
            guard status == 0 else { throw HistoryError.message("本机导入未完成，已有统计已保留。") }
            return try importFile(output)
        }
        var value = try CCSwitchHistoryReader.read(database: database, sqlURL: sqlURL,
                                                   sourceID: "cc-switch:" + deviceID, label: "Mac")
        if value.records.contains(where: { $0.tool == "agy" }) {
            value.timingWarning = "Antigravity 原生速度需要本机导入组件，本次未新增原生速度样本。"
        }
        return try save(value)
    }

    func sync(force: Bool = true) async throws -> (Contents, String) {
        guard let python = try configuration(configURL)["python"] as? String else {
            throw HistoryError.message("请先配置自动导入。")
        }
        let script = configURL.deletingLastPathComponent().appendingPathComponent("usage_history_sync.py")
        let status = try await run(python, [script.path, "--config", configURL.path] + (force ? ["--force"] : []))
        let message = switch status {
        case 0: "同步完成。"
        case 2: "已有同步任务在运行，请稍后刷新。"
        default: "部分来源未能更新，请查看下方提示。已有统计仍可查看。"
        }
        return (try load(), message)
    }

    private func run(_ executable: String, _ arguments: [String]) async throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }
}

private extension AIUsageHistorySnapshot {
    mutating func mergeHistory(from old: Self) {
        guard let first = records.lazy.map(\.day).min(), let last = records.lazy.map(\.day).max() else {
            records = old.records
            return
        }
        if scope == "device" {
            let prior = Dictionary(uniqueKeysWithValues: old.records.filter { $0.projectParts != nil || $0.speedTimingSource == "codex-native" }.map { ($0.bucket, $0) })
            for i in records.indices {
                guard let match = prior[records[i].bucket],
                      match.counters == records[i].counters, match.totalTokens == records[i].totalTokens else { continue }
                if records[i].projectParts == nil { records[i].projectParts = match.projectParts }
                if match.speedTimingSource == "codex-native", (records[i].speedSamples ?? 0) == 0 {
                    records[i].speedOutputTokens = match.speedOutputTokens
                    records[i].speedGenerationMs = match.speedGenerationMs
                    records[i].speedSamples = match.speedSamples
                    records[i].speedTimingSource = match.speedTimingSource
                }
            }
        }
        if timingWarning != nil {
            let prior = Dictionary(uniqueKeysWithValues: old.records.lazy.filter {
                $0.speedTimingSource == "antigravity-native"
            }.map { ($0.bucket, $0) })
            for index in records.indices {
                let row = records[index]
                guard let previous = prior[row.bucket],
                      max(previous.speedSamples ?? 0, previous.estimatedSpeedSamples ?? 0) <= row.requests,
                      max(previous.speedOutputTokens ?? 0, previous.estimatedSpeedOutputTokens ?? 0) <= row.outputTokens else { continue }
                records[index].speedOutputTokens = previous.speedOutputTokens
                records[index].speedGenerationMs = previous.speedGenerationMs
                records[index].speedSamples = previous.speedSamples
                records[index].estimatedSpeedOutputTokens = previous.estimatedSpeedOutputTokens
                records[index].estimatedSpeedDurationMs = previous.estimatedSpeedDurationMs
                records[index].estimatedSpeedSamples = previous.estimatedSpeedSamples
                records[index].speedTimingSource = previous.speedTimingSource
            }
        }
        records.append(contentsOf: old.records.lazy.filter { $0.day < first || $0.day > last })
    }
}
