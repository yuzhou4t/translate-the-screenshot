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
    static func check(_ fd:Int32, peer:String, seconds:Int) -> Bool {
        var uid:uid_t = 0, gid:gid_t = 0, pid:pid_t = 0
        var length = socklen_t(MemoryLayout.size(ofValue:pid))
        var buffer = [CChar](repeating:0,count:4096)
        guard getpeereid(fd,&uid,&gid) == 0, uid == getuid(),
              getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&pid,&length) == 0,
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

enum NoteCaptureClient {
    static let appID = "com.yuzhou4tc.ai-recording.native"
    static let location = URL(fileURLWithPath:"/Applications/ai recording.app")
    static func send(_ id:UUID, operation:UInt8, image:Data = Data()) async -> UInt8? {
        await Task.detached(priority:.userInitiated) {
            guard image.count <= CaptureWire.limit else { return nil }
            let fd = CaptureWire.socketAtPath(listening:false)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            guard CaptureWire.check(fd,peer:location.appendingPathComponent("Contents/MacOS/AIRecording").path,seconds:image.isEmpty ? 1 : 6) else { return nil }
            var header = Data([operation])
            header.append(contentsOf:id.uuidString.utf8)
            withUnsafeBytes(of:UInt32(image.count).bigEndian) { header.append(contentsOf:$0) }
            guard CaptureWire.write(fd,header), CaptureWire.write(fd,image) else { return nil }
            return CaptureWire.read(fd,1)?.first
        }.value
    }
    @MainActor static func save(_ image:Data,id:UUID,append:Bool) async -> Bool {
        guard !image.isEmpty, image.count <= CaptureWire.limit, !Task.isCancelled else { return false }
        return await deliver(image, id:id, op:append ? CaptureWire.append : CaptureWire.collect) == 1
    }
    @MainActor static func reviewMemo(_ text:String, id:UUID) async -> CaptureWire.ReviewReply {
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              text.utf8.count <= CaptureWire.textLimit, !Task.isCancelled else { return .failed }
        let reply = await deliver(Data(text.utf8), id:id, op:CaptureWire.reviewMemo)
        return CaptureWire.ReviewReply(rawValue:reply) ?? .failed
    }
    @MainActor private static func deliver(_ image:Data, id:UUID, op:UInt8) async -> UInt8 {
        if let reply = await send(id,operation:op,image:image) { return reply }
        // Never start a second editor, or turn a lost append target into a new note.
        guard op != CaptureWire.append, !Task.isCancelled, Bundle(url:location)?.bundleIdentifier == appID else { return 0 }
        if NSRunningApplication.runningApplications(withBundleIdentifier:appID).isEmpty {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.arguments = ["--receive-tts"]
            guard (try? await NSWorkspace.shared.openApplication(at:location,configuration:config)) != nil else { return 0 }
        }
        for _ in 0..<40 {
            try? await Task.sleep(for:.milliseconds(100))
            guard !Task.isCancelled else { break }
            if let reply = await send(id,operation:op,image:image) { return reply }
        }
        return 0
    }
}
