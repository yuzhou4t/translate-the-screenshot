#if canImport(Testing)
@testable import TTS
import Darwin
import Foundation
import Testing

@Suite("Optional recording integration")
struct RecordingIntegrationTests {
    private static let installation = RecordingInstallation(
        url: URL(fileURLWithPath: "/synthetic/renamed.app"), fileID: 42, codeHash: Data([1])
    )

    @Test @MainActor func freshLookupTracksInstallationAndRejectsImpostors() async throws {
        let fm = FileManager.default
        // macOS may supply /var/... while realpath reports /private/var/...
        // Resolve only the test parent. The package and all links below it remain untrusted.
        guard let temp = realpath(fm.temporaryDirectory.path, nil) else { throw CocoaError(.fileReadUnknown) }
        defer { free(temp) }
        let root = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let system = root.appendingPathComponent("Applications", isDirectory: true)
        let user = root.appendingPathComponent("User/Applications", isDirectory: true)
        let standard = system.appendingPathComponent("ai recording.app", isDirectory: true)
        let renamed = user.appendingPathComponent("Notes.app", isDirectory: true)
        let outside = root.appendingPathComponent("Build.app", isDirectory: true)
        let roots = [system, user]
        func install(_ url: URL, id: String = RecordingInstallation.appID, binary: String = "AIRecording",
                     protocolVersion: String? = "1", release: String = "2.3.0", build: String = "7") throws {
            let macOS = url.appendingPathComponent("Contents/MacOS")
            try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
            var info = ["CFBundleIdentifier": id, "CFBundleExecutable": binary, "CFBundlePackageType": "APPL",
                        "CFBundleShortVersionString": release, "CFBundleVersion": build]
            info["AIRecordingCaptureWireVersion"] = protocolVersion
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: url.appendingPathComponent("Contents/Info.plist"))
            let file = macOS.appendingPathComponent("AIRecording")
            #expect(fm.createFile(atPath: file.path, contents: Data([1]), attributes: [.posixPermissions: 0o755]))
        }
        let state = RecordingAvailability {
            RecordingInstallation.find(in: roots) { url, needsSigner in
                needsSigner == (url.path != standard.path) ? Data([1]) : nil
            }
        }
        // Old backups cannot receive editable drafts and must not expose collection.
        try install(renamed, protocolVersion: nil)
        #expect(await state.refresh() == nil)
        try install(renamed, protocolVersion: nil, release: "2.4.4", build: "13")
        #expect(await state.refresh()?.url.path == renamed.path)
        try install(renamed, protocolVersion: "2", release: "2.4.4", build: "13")
        #expect(await state.refresh() == nil)
        try fm.removeItem(at: renamed)
        try install(outside)
        #expect(await state.refresh() == nil)
        try fm.createDirectory(at: system, withIntermediateDirectories: true)
        try fm.createDirectory(at: user, withIntermediateDirectories: true)
        state.watchDirectories(roots)
        defer { state.stopWatchingDirectories() }
        func waitForChange(_ path: String?) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while state.installation?.url.path != path && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(state.installation?.url.path == path)
        }
        try install(standard)
        try await waitForChange(standard.path)
        #expect(RecordingInstallation.find(in: roots) == nil) // synthetic bytes are not signed code
        try fm.moveItem(at: standard, to: renamed)
        try await waitForChange(renamed.path)
        #expect(RecordingInstallation.find(in: roots, signature: { _, needs in needs ? nil : Data() }) == nil)
        try install(standard)
        try await waitForChange(standard.path)
        try fm.removeItem(at: renamed)
        try fm.removeItem(at: standard)
        try await waitForChange(nil)
        state.stopWatchingDirectories()
        try fm.createSymbolicLink(at: standard, withDestinationURL: outside)
        #expect(await state.refresh() == nil)
        try fm.removeItem(at: standard)
        try install(standard, id: "other")
        #expect(await state.refresh() == nil)
        try install(standard, binary: "Other")
        #expect(await state.refresh() == nil)
        try install(standard)
        #expect(await state.refresh() != nil)
        let binary = standard.appendingPathComponent("Contents/MacOS/AIRecording")
        try fm.removeItem(at: binary)
        #expect(await state.refresh() == nil)
        try fm.createSymbolicLink(at: binary, withDestinationURL: outside.appendingPathComponent("Contents/MacOS/AIRecording"))
        #expect(await state.refresh() == nil)
        try fm.removeItem(at: binary)
        try Data([1]).write(to: binary)
        #expect(await state.refresh() == nil)
    }

    @Test func protocolV1() {
        let id = UUID()
        let operations = [CaptureWire.start, CaptureWire.collect, CaptureWire.finish, CaptureWire.append,
                          CaptureWire.frozen, CaptureWire.startOCR, CaptureWire.reviewMemo]
        #expect(operations == [1, 2, 3, 4, 6, 7, 8])
        #expect(CaptureWire.path.hasSuffix("/ai-recording-tts-v1.sock"))
        #expect(CaptureWire.limit == 96 * 1024 * 1024)
        #expect(CaptureWire.textLimit == 256 * 1024)
        #expect(NoteCaptureClient.header(id: id, operation: 8, length: 0x010203) ==
                Data([8]) + Data(id.uuidString.utf8) + Data([0, 1, 2, 3]))
    }

    @MainActor
    private final class Receiver {
        var running = NoteCaptureClient.Running.stopped
        var launched: [URL] = []
        var messages: [(NotePeer, UUID, UInt8, Data)] = []
        var response = NoteCaptureClient.Response.reply(1)
        func client(installed: Bool = true) -> NoteCaptureClient {
            let state = RecordingAvailability { installed ? RecordingIntegrationTests.installation : nil }
            return NoteCaptureClient(availability: state, running: { _ in self.running }, launch: { app in
                self.launched.append(app.url)
                self.running = .active(72)
                return 72
            }, exchange: { peer, id, op, bytes in
                self.messages.append((peer, id, op, bytes))
                return self.response
            })
        }
    }

    @Test @MainActor func draftDoesNotFollowAReplacedInstallation() async {
        let receiver = Receiver()
        let base = receiver.client()
        let prior = RecordingInstallation(url: Self.installation.url, fileID: 5, codeHash: Data([5]))
        let changed = RecordingAvailability(installation: prior) { Self.installation }
        let client = NoteCaptureClient(availability: changed, running: base.running,
                                       launch: base.launch, exchange: base.exchange)
        let reply = await client.reviewMemo("synthetic draft", id: UUID())
        #expect(reply == .failed)
        let screenshot = NoteSession(id: UUID(), peer: nil, reply: nil)
        #expect(await client.save(Data([1]), session: screenshot, to: prior) == false)
        #expect(receiver.launched.isEmpty && receiver.messages.isEmpty)
        #expect(await client.reviewMemo("synthetic draft", id: UUID(), to: Self.installation) == .opened)
        #expect(receiver.launched == [Self.installation.url] && receiver.messages.count == 1)
    }

    @Test @MainActor func standaloneAndPassiveCaptureNeverLaunch() async {
        let receiver = Receiver()
        let id = UUID()
        for installed in [false, true] {
            let client = receiver.client(installed: installed)
            for clipboard in [false, true] {
                let session = await client.begin(id: id, clipboard: clipboard)
                #expect(!session.includesWindow && !session.append)
                await client.signal(session, operation: CaptureWire.finish)
                if !installed {
                    #expect(await client.save(Data([1]), session: session) == false)
                    #expect(await client.reviewMemo("test", id: id) == .failed)
                }
            }
            #expect(await client.reviewMemo(String(repeating: "字", count: 90_000), id: id) == .failed)
            #expect(await client.reviewMemo("  ", id: id) == .failed)
        }
        #expect(receiver.launched.isEmpty && receiver.messages.isEmpty)
    }

    @Test @MainActor func coldLaunchOnlyOnExplicitActionsAndRetryKeepsUUID() async {
        let receiver = Receiver()
        let client = receiver.client()
        let id = UUID()
        let session = await client.begin(id: id, clipboard: true)
        #expect(await client.save(Data([9]), session: session))
        #expect(receiver.messages.last?.2 == 2)
        receiver.running = .stopped
        receiver.response = .failed
        #expect(await client.reviewMemo("原文", id: id) == .failed)
        receiver.response = .reply(2)
        #expect(await client.reviewMemo("原文", id: id) == .busy)
        receiver.response = .reply(3)
        #expect(await client.reviewMemo("原文", id: id) == .alreadySaved)
        #expect(receiver.launched == [Self.installation.url, Self.installation.url])
        #expect(receiver.messages.map { $0.2 } == [2, 8, 8, 8])
        #expect(receiver.messages.allSatisfy { $0.1 == id && $0.0.pid == 72 })
        #expect(receiver.messages.last?.3 == Data("原文".utf8))
    }

    @Test @MainActor func conflictingProcessLostHandshakeAndCancellationDoNotSendContent() async {
        let receiver = Receiver()
        let client = receiver.client()
        receiver.running = .conflict
        #expect(await client.reviewMemo("draft", id: UUID()) == .failed)
        receiver.running = .active(71)
        receiver.response = .failed
        let session = await client.begin(id: UUID(), clipboard: true)
        #expect(await client.save(Data([1]), session: session) == false)
        await client.signal(session, operation: CaptureWire.finish)
        receiver.running = .stopped
        let cancelled = Task { @MainActor in await client.reviewMemo("draft", id: UUID()) }
        cancelled.cancel()
        #expect(await cancelled.value == .failed)
        #expect(receiver.messages.map { $0.2 } == [1, 3])
        #expect(receiver.messages.allSatisfy { $0.3.isEmpty })
        #expect(receiver.launched.isEmpty)
    }

    @Test @MainActor func lostAppendNeverCreatesAndCleanupTargetsOnlyOriginal() async {
        let receiver = Receiver()
        receiver.running = .active(71)
        receiver.response = .reply(4)
        let client = receiver.client()
        let id = UUID()
        let session = await client.begin(id: id, clipboard: true)
        #expect(session.append && session.includesWindow)
        await client.signal(session, operation: CaptureWire.frozen)
        receiver.response = .failed
        #expect(await client.save(Data([1]), session: session) == false)
        receiver.running = .stopped
        #expect(await client.save(Data([1]), session: session) == false)
        receiver.running = .active(72)
        #expect(await client.save(Data([1]), session: session) == false)
        await client.signal(session, operation: CaptureWire.finish)
        receiver.running = .active(71)
        receiver.response = .reply(1)
        #expect(await client.save(Data([1]), session: session))
        await client.signal(session, operation: CaptureWire.finish)
        let ocr = await client.begin(id: UUID(), clipboard: false)
        await client.signal(ocr, operation: CaptureWire.finish)
        #expect(receiver.messages.map { $0.2 } == [1, 6, 4, 4, 3, 7, 3])
        #expect(receiver.messages.prefix(5).allSatisfy { $0.1 == id && $0.0.pid == 71 })
        #expect(receiver.launched.isEmpty)
    }
}
#endif
