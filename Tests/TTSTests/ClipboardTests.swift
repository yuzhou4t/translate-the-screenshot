#if canImport(Testing)
@testable import TTS
import AppKit
import Testing

@Suite("Selection clipboard fallback")
@MainActor
struct ClipboardTests {
    @Test func unchangedClipboardIsNeverRewrittenOnTimeout() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let original = board.changeCount
        await #expect(throws: ClipboardManagerError.self) {
            try await ClipboardManager().readSelection(on: board, timeout: .zero) {}
        }
        #expect(board.changeCount == original)
        #expect(board.string(forType: .string) == "original")
    }

    @Test func successfulFallbackRestoresAllAvailableFormats() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString("original", forType: .string)
        item.setData(Data([1, 3, 5, 7]), forType: .init("com.example.original"))
        try #require(board.writeObjects([item]))
        let text = try await ClipboardManager().readSelection(on: board) {
            board.clearContents()
            board.setString(" selected ", forType: .string)
        }
        #expect(text == "selected")
        #expect(board.string(forType: .string) == "original")
        #expect(board.data(forType: .init("com.example.original")) == Data([1, 3, 5, 7]))
    }

    @Test func richTextCopyUsingTheNativeObjectWriterRestoresTheOriginal() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("original", forType: .string)
        let result = try await ClipboardManager().readSelection(on: board) {
            board.clearContents()
            board.writeObjects(["native copy" as NSString])
        }
        #expect(result == "native copy")
        #expect(board.string(forType: .string) == "original")
    }

    @Test func competingClipboardWriteIsNeverReplacedOrTranslated() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        await #expect(throws: ClipboardManagerError.self) {
            try await ClipboardManager().readSelection(on: board) {
                board.clearContents()
                board.setString("selection", forType: .string)
                board.clearContents()
                board.setString("newer", forType: .string)
            }
        }
        #expect(board.string(forType: .string) == "newer")
    }
}
#endif
