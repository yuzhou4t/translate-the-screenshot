// Local, same-user protocol shared with TTS. One request per connection.
// A request consists of operation, UUID text, big-endian length and optional PNG or UTF-8 text.
import Foundation
import Darwin

enum CaptureWire {
    static let path = FileManager.default.temporaryDirectory.appendingPathComponent("ai-recording-tts-v1.sock").path
    static let limit = 96 * 1024 * 1024
    static let start:UInt8 = 1, collect:UInt8 = 2, finish:UInt8 = 3, append:UInt8 = 4
    // Retire operation 5 (immediate save). Old receivers must never save a review request.
    static let frozen:UInt8 = 6, startOCR:UInt8 = 7, reviewMemo:UInt8 = 8
    enum ReviewReply:UInt8 { case failed = 0, opened = 1, busy = 2, alreadySaved = 3 }
    static let textLimit = 256 * 1024
    static let includeWindow:UInt8 = 3, includeAndAppend:UInt8 = 4
    static func socketAtPath(listening: Bool) -> Int32 {
        var address = sockaddr_un()
        let size = MemoryLayout<sockaddr_un>.size
        guard path.utf8.count < MemoryLayout.size(ofValue:address.sun_path) else { return -1 }
        address.sun_len = UInt8(size)
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutableBytes(of:&address.sun_path) { buffer in
            path.withCString { strcpy(buffer.baseAddress!.assumingMemoryBound(to:CChar.self),$0) }
        }
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        guard fd >= 0 else { return -1 }
        _ = fcntl(fd,F_SETFD,FD_CLOEXEC)
        if listening {
            var info = stat()
            if lstat(path,&info) == 0 {
                guard info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFSOCK else { close(fd); return -1 }
                let other = socketAtPath(listening:false)
                if other >= 0 { close(other); close(fd); return -1 }
                guard errno == ECONNREFUSED else { close(fd); return -1 }
                unlink(path)
            }
        }
        let status = withUnsafePointer(to:&address) { ptr in
            ptr.withMemoryRebound(to:sockaddr.self,capacity:1) {
                listening ? Darwin.bind(fd,$0,socklen_t(size)) : Darwin.connect(fd,$0,socklen_t(size))
            }
        }
        guard status == 0 else { let code = errno; close(fd); errno = code; return -1 }
        if listening {
            guard chmod(path,0o600) == 0, listen(fd,8) == 0 else { close(fd); return -1 }
            _ = fcntl(fd,F_SETFL,O_NONBLOCK)
        }
        return fd
    }
    static func check(_ fd:Int32, peer:String, expectedPID:pid_t, seconds:Int) -> Bool {
        var uid:uid_t = 0, gid:gid_t = 0, pid:pid_t = 0
        var length = socklen_t(MemoryLayout.size(ofValue:pid))
        var buffer = [CChar](repeating:0,count:4096)
        guard getpeereid(fd,&uid,&gid) == 0, uid == getuid(),
              getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&pid,&length) == 0, pid == expectedPID,
              proc_pidpath(pid,&buffer,UInt32(buffer.count)) > 0,
              String(decoding:buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern:$0) },as:UTF8.self) == peer else { return false }
        var timeout = timeval(tv_sec:seconds,tv_usec:0)
        var flag:Int32 = 1
        _ = fcntl(fd,F_SETFL,0)
        return setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&flag,socklen_t(MemoryLayout.size(ofValue:flag))) == 0 &&
            setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout.size(ofValue:timeout))) == 0 &&
            setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,socklen_t(MemoryLayout.size(ofValue:timeout))) == 0
    }
    static func read(_ fd:Int32,_ count:Int) -> Data? {
        guard (0...limit).contains(count) else { return nil }
        var data = Data(count:count)
        let ok = data.withUnsafeMutableBytes { (ptr:UnsafeMutableRawBufferPointer) in
            var n = 0
            while n < count {
                let got = recv(fd,ptr.baseAddress!.advanced(by:n),count-n,0)
                if got < 0 && errno == EINTR { continue }
                guard got > 0 else { return false }
                n += got
            }
            return true
        }
        return ok ? data : nil
    }
    static func write(_ fd:Int32,_ data:Data) -> Bool {
        data.withUnsafeBytes { (ptr:UnsafeRawBufferPointer) in
            var n = 0
            while n < data.count {
                let sent = send(fd,ptr.baseAddress!.advanced(by:n),data.count-n,0)
                if sent < 0 && errno == EINTR { continue }
                guard sent > 0 else { return false }
                n += sent
            }
            return true
        }
    }
}

import AppKit

struct NotePeer: Equatable, Sendable {
    let installation: RecordingInstallation
    let pid: pid_t
}

struct NoteSession: Sendable {
    let id: UUID
    let peer: NotePeer?
    let reply: UInt8?
    var append: Bool { reply == 2 || reply == CaptureWire.includeAndAppend }
    var includesWindow: Bool { reply == CaptureWire.includeWindow || reply == CaptureWire.includeAndAppend }
}

@MainActor
struct NoteCaptureClient {
    enum Running { case stopped, conflict, active(pid_t) }
    enum Response: Equatable, Sendable { case unavailable, failed, reply(UInt8) }

    static let shared = NoteCaptureClient(
        availability: .shared,
        running: { installation in
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: RecordingInstallation.appID)
            guard !apps.isEmpty else { return .stopped }
            guard apps.count == 1, let app = apps.first, !app.isTerminated,
                  app.executableURL?.path == installation.executable.path else { return .conflict }
            return .active(app.processIdentifier)
        },
        launch: { installation in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.arguments = ["--receive-tts"]
            guard let app = try? await NSWorkspace.shared.openApplication(at: installation.url, configuration: config),
                  app.bundleIdentifier == RecordingInstallation.appID,
                  app.executableURL?.path == installation.executable.path else { return nil }
            return app.processIdentifier
        },
        exchange: { peer, id, operation, payload in
            await Task.detached(priority: .userInitiated) {
                let fd = CaptureWire.socketAtPath(listening: false)
                guard fd >= 0 else { return Response.unavailable }
                defer { close(fd) }
                guard CaptureWire.check(fd, peer: peer.installation.executable.path, expectedPID: peer.pid,
                                        seconds: payload.isEmpty ? 1 : 6),
                      peer.installation.matchesProcess(peer.pid) else { return .failed }
                let header = header(id: id, operation: operation, length: payload.count)
                guard CaptureWire.write(fd, header), CaptureWire.write(fd, payload),
                      let byte = CaptureWire.read(fd, 1)?.first else { return .failed }
                return .reply(byte)
            }.value
        }
    )

    let availability: RecordingAvailability
    let running: (RecordingInstallation) -> Running
    let launch: (RecordingInstallation) async -> pid_t?
    let exchange: (NotePeer, UUID, UInt8, Data) async -> Response

    nonisolated static func header(id: UUID, operation: UInt8, length: Int) -> Data {
        var header = Data([operation])
        header.append(contentsOf: id.uuidString.utf8)
        withUnsafeBytes(of: UInt32(length).bigEndian) { header.append(contentsOf: $0) }
        return header
    }

    func begin(id: UUID, clipboard: Bool) async -> NoteSession {
        let standalone = NoteSession(id: id, peer: nil, reply: nil)
        guard let installation = await availability.refresh(),
              case .active(let pid) = running(installation) else { return standalone }
        let peer = NotePeer(installation: installation, pid: pid)
        let result = await exchange(peer, id, clipboard ? CaptureWire.start : CaptureWire.startOCR, Data())
        if case .reply(let byte) = result {
            return NoteSession(id: id, peer: peer, reply: byte)
        }
        // The editor might have received start even if we lost its reply.
        return NoteSession(id: id, peer: peer, reply: nil)
    }

    func signal(_ session: NoteSession, operation: UInt8) async {
        guard let peer = session.peer, operation == CaptureWire.finish || operation == CaptureWire.frozen,
              await availability.refresh() == peer.installation,
              case .active(peer.pid) = running(peer.installation) else { return }
        _ = await exchange(peer, session.id, operation, Data())
    }

    func save(_ image: Data, session: NoteSession, to expected: RecordingInstallation? = nil) async -> Bool {
        guard !image.isEmpty, image.count <= CaptureWire.limit else { return false }
        // An unanswered start may conceal an append target. Never guess or switch editors.
        if session.peer != nil && !(1...4).contains(session.reply ?? 0) { return false }
        let op = session.append ? CaptureWire.append : CaptureWire.collect
        return await deliver(image, id: session.id, op: op, original: session.peer,
                             expected: expected ?? availability.installation) == 1
    }

    func reviewMemo(_ text: String, id: UUID,
                    to expected: RecordingInstallation? = nil) async -> CaptureWire.ReviewReply {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= CaptureWire.textLimit else { return .failed }
        let reply = await deliver(Data(text.utf8), id: id, op: CaptureWire.reviewMemo, original: nil,
                                  expected: expected ?? availability.installation)
        return CaptureWire.ReviewReply(rawValue: reply) ?? .failed
    }

    private func deliver(_ data: Data, id: UUID, op: UInt8, original: NotePeer?,
                         expected: RecordingInstallation?) async -> UInt8 {
        // The displayed target may have been replaced while encoding or checking its signature.
        guard !Task.isCancelled, let installation = await availability.refresh(), !Task.isCancelled,
              expected == nil || expected == installation else { return 0 }
        let peer: NotePeer
        switch running(installation) {
        case .conflict:
            return 0
        case .active(let pid):
            peer = NotePeer(installation: installation, pid: pid)
            if let original, peer != original { return 0 }
        case .stopped:
            guard original == nil, op == CaptureWire.collect || op == CaptureWire.reviewMemo,
                  let pid = await launch(installation),
                  await availability.refresh() == installation else { return 0 }
            peer = NotePeer(installation: installation, pid: pid)
        }
        // Retry only a not-yet-listening socket. An ambiguous write needs explicit user retry.
        for attempt in 0..<40 {
            guard !Task.isCancelled, availability.installation == installation else { return 0 }
            switch await exchange(peer, id, op, data) {
            case .reply(let byte): return byte
            case .failed: return 0
            case .unavailable:
                guard original == nil, attempt < 39 else { return 0 }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        return 0
    }
}
