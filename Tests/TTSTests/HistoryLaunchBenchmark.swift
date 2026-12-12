#if canImport(Testing)
@testable import TTS
import Darwin
import Foundation
import Testing

/// Run alone in a fresh Release test process. This fixture also compiles against f92e057.
@MainActor @Test func historyStoreAtLaunch() throws {
    guard ProcessInfo.processInfo.environment["TTS_BENCHMARK"] == "1" else { return }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("history.json")
    try Data(#"{"version":1,"sourceID":"cc-switch:benchmark","scope":"device","label":"Mac","capturedAt":"2026-10-29T12:00:00Z","records":["#.utf8).write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    for month in 1...12 {
        for day in 1...28 {
            let key = String(format: "2026-%02d-%02d", month, day)
            var group = ""
            for model in 0..<100 {
                if month != 1 || day != 1 || model != 0 { group += "," }
                group += #"{"day":"\#(key)","tool":"test","model":"M\#(model)","requests":1,"inputTokens":100,"outputTokens":300,"cacheReadTokens":20,"cacheWriteTokens":0,"totalTokens":420,"missingTokenRows":0}"#
            }
            try handle.write(contentsOf: Data(group.utf8))
        }
    }
    try handle.write(contentsOf: Data("]}".utf8))
    try handle.close()

    let before = try residentBytes()
    let start = DispatchTime.now().uptimeNanoseconds
    let store = AIUsageHistoryStore(directory: directory)
    let elapsed = DispatchTime.now().uptimeNanoseconds - start
    let after = try residentBytes()
    print("TTS_LAUNCH snapshots", store.snapshots.count, "rows", store.snapshots.first?.records.count ?? 0,
          "ms", Double(elapsed) / 1e6, "RSS delta MiB", Double(Int64(after) - Int64(before)) / 1_048_576)
}

private func residentBytes() throws -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
    let capacity = Int(count)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    try #require(result == KERN_SUCCESS)
    return info.resident_size
}
#endif
