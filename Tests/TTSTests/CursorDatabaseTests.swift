#if canImport(Testing)
@testable import TTS
import Foundation
import SQLite3
import Testing

@Suite("Cursor local database")
struct CursorDatabaseTests {
    private func withDatabase(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TTS #?% \(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("state.vscdb")
        try withWriter(url, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE ItemTable(key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO ItemTable VALUES('fixture', 'first');
            PRAGMA wal_checkpoint(TRUNCATE);
            """) {}
        // Apple SQLite may retain empty sidecars after a clean checkpoint.
        for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + suffix) {
            try FileManager.default.removeItem(atPath: url.path + suffix)
        }
        try body(url)
    }

    private func withWriter(_ url: URL, _ sql: String, body: () throws -> Void) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        try body()
    }

    @Test func closedWALDatabaseWithoutSidecars() throws {
        try withDatabase { url in
            for suffix in ["-wal", "-shm"] {
                try #require(!FileManager.default.fileExists(atPath: url.path + suffix))
            }
            #expect(try DesktopAIUsageCredentials.cursorValue(key: "fixture", database: url) == "first")
            #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["state.vscdb"])
        }
    }

    @Test func missingRecordIsNotConfigured() throws {
        try withDatabase { url in
            do {
                _ = try DesktopAIUsageCredentials.cursorValue(key: "missing", database: url)
                Issue.record("Expected a missing record")
            } catch let error as AIUsageFailure {
                #expect(error.category == .notConfigured)
            }
        }
    }

    @Test func activeWALUsesLatestCommittedValue() throws {
        try withDatabase { url in
            try withWriter(url, "PRAGMA wal_autocheckpoint=0; UPDATE ItemTable SET value='second';") { () throws -> Void in
                #expect(try DesktopAIUsageCredentials.cursorValue(key: "fixture", database: url) == "second")
            }
        }
    }

    @Test func lockedDatabaseDoesNotFallBackToOldValueOrReportLogout() throws {
        try withDatabase { url in
            try withWriter(url, "PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE;") { () throws -> Void in
                do {
                    _ = try DesktopAIUsageCredentials.cursorValue(key: "fixture", database: url)
                    Issue.record("Expected a retryable failure")
                } catch let error as AIUsageFailure {
                    #expect(error.category == .unavailable)
                }
            }
        }
    }
}
#endif
