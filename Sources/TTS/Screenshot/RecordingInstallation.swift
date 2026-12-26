import Combine
import CoreServices
import Foundation
import Security

struct RecordingInstallation: Equatable, Sendable {
    static let appID = "com.yuzhou4tc.ai-recording.native"
    static let binary = "AIRecording"
    static let roots = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    ]

    let url: URL
    let fileID: UInt64
    let codeHash: Data
    var executable: URL { Self.executable(in: url) }

    private static func executable(in app: URL) -> URL {
        app.appendingPathComponent("Contents/MacOS/\(binary)")
    }

    // A signed backup predating the editable OCR draft cannot receive all actions.
    // These are the released version/build pairs before the explicit capability key.
    static func supportsCapture(_ info: [String: Any]) -> Bool {
        if let version = info["AIRecordingCaptureWireVersion"] { return version as? String == "1" }
        guard let release = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String else { return false }
        let legacy = ["8": "2.3.1", "9": "2.4.0", "10": "2.4.1", "11": "2.4.2", "12": "2.4.3", "13": "2.4.4"]
        return legacy[build] == release
    }

    // Read the plist afresh. Bundle(url:) can keep the old identity after replacement.
    static func find(
        in directories: [URL] = roots,
        signature: (URL, Bool) -> Data? = validatedHash
    ) -> Self? {
        guard let system = directories.first else { return nil }
        let preferred = system.appendingPathComponent("ai recording.app", isDirectory: true)
        let fm = FileManager.default
        // URL.resolvingSymlinksInPath can rewrite /private/var to /var.
        // Compare real filesystem paths and reject links at any level of the package.
        func isCanonical(_ url: URL) -> Bool {
            guard let path = realpath(url.path, nil) else { return false }
            defer { free(path) }
            return String(cString: path) == url.path
        }
        func candidate(_ app: URL) -> Self? {
            let plist = app.appendingPathComponent("Contents/Info.plist")
            let binaryURL = executable(in: app)
            var file = stat()
            var metadata = stat()
            guard app.pathExtension.lowercased() == "app",
                  lstat(binaryURL.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
                  lstat(plist.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
                  metadata.st_size > 0, metadata.st_size <= 1024 * 1024,
                  isCanonical(binaryURL), isCanonical(plist),
                  fm.isExecutableFile(atPath: binaryURL.path),
                  let data = try? Data(contentsOf: plist),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  info["CFBundlePackageType"] as? String == "APPL",
                  info["CFBundleIdentifier"] as? String == appID,
                  info["CFBundleExecutable"] as? String == binary,
                  supportsCapture(info),
                  let hash = signature(app, app.path != preferred.path) else { return nil }
            return Self(url: app, fileID: file.st_ino, codeHash: hash)
        }
        if let match = candidate(preferred) { return match }
        for directory in directories {
            guard isCanonical(directory),
                  let children = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                           options: .skipsHiddenFiles) else { continue }
            for app in children.sorted(by: { $0.path < $1.path }) where app.path != preferred.path {
                if let match = candidate(app) { return match }
            }
        }
        return nil
    }

    private static func validatedHash(_ url: URL, requireSameSigner: Bool) -> Data? {
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | SecCSFlags.noNetworkAccess.rawValue)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess,
              let info = signingInfo(code),
              info[kSecCodeInfoIdentifier] as? String == appID,
              (info[kSecCodeInfoMainExecutable] as? URL)?.path == executable(in: url).path,
              let hash = info[kSecCodeInfoUnique] as? Data else { return nil }
        if requireSameSigner {
            var own: SecCode?
            var ownStatic: SecStaticCode?
            guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
                  SecCodeCopyStaticCode(own, [], &ownStatic) == errSecSuccess, let ownStatic,
                  let ownInfo = signingInfo(ownStatic),
                  let local = (ownInfo[kSecCodeInfoCertificates] as? [SecCertificate])?.first,
                  let remote = (info[kSecCodeInfoCertificates] as? [SecCertificate])?.first,
                  SecCertificateCopyData(local) as Data == SecCertificateCopyData(remote) as Data else { return nil }
        }
        return hash
    }

    func matchesProcess(_ pid: pid_t) -> Bool {
        var guest: SecCode?
        var code: SecStaticCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest,
              SecCodeCheckValidity(guest, .noNetworkAccess, nil) == errSecSuccess,
              SecCodeCopyStaticCode(guest, [], &code) == errSecSuccess, let code,
              let info = Self.signingInfo(code) else { return false }
        return info[kSecCodeInfoUnique] as? Data == codeHash
    }

    private static func signingInfo(_ code: SecStaticCode) -> NSDictionary? {
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess else { return nil }
        return info as NSDictionary?
    }
}

@MainActor
final class RecordingAvailability: ObservableObject {
    static let shared = RecordingAvailability { RecordingInstallation.find() }
    @Published private(set) var installation: RecordingInstallation?
    private let lookup: @Sendable () -> RecordingInstallation?
    private var latestScan: Task<RecordingInstallation?, Never>?
    private var pending: Task<Void, Never>?
    private var stream: FSEventStreamRef?
    private var fallbackRoots: [URL] = []
    private var watchers: [DispatchSourceFileSystemObject] = []

    init(installation: RecordingInstallation? = nil, lookup: @escaping @Sendable () -> RecordingInstallation?) {
        self.installation = installation
        self.lookup = lookup
    }

    @discardableResult
    func refresh() async -> RecordingInstallation? {
        // Overlapping capture, cleanup and filesystem callbacks must never use a superseded lookup.
        latestScan = Task.detached(priority: .userInitiated, operation: lookup)
        while let scan = latestScan {
            let result = await scan.value
            guard scan == latestScan else { continue }
            latestScan = nil
            if installation != result { installation = result }
        }
        return installation
    }

    // One process-lifetime stream, including changes inside an app during an in-place update.
    static func start() {
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents)
        let paths = RecordingInstallation.roots.map(\.path) as CFArray
        if let stream = FSEventStreamCreate(nil, { _, _, _, _, _, _ in
            Task { @MainActor in RecordingAvailability.shared.scheduleRefresh() }
        }, nil, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, flags) {
            FSEventStreamSetDispatchQueue(stream, .main)
            if FSEventStreamStart(stream) {
                shared.stream = stream
            } else {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
        }
        if shared.stream == nil { shared.watchDirectories(RecordingInstallation.roots) }
        Task { await shared.refresh() }
    }

    // File events may be unavailable in a restricted session. Observe directory entries
    // without enumerating the user's home or starting a timer to poll for changes.
    func watchDirectories(_ roots: [URL]) {
        stopWatchingDirectories()
        fallbackRoots = roots
        for root in roots {
            let missing = !FileManager.default.fileExists(atPath: root.path)
            let directory = missing ? root.deletingLastPathComponent() : root
            let fd = open(directory.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete, .attrib, .revoke], queue: .main)
            source.setEventHandler { [weak self] in
                if missing && !FileManager.default.fileExists(atPath: root.path) { return }
                self?.scheduleRefresh()
            }
            source.setCancelHandler { close(fd) }
            watchers.append(source)
            source.resume()
        }
    }

    func stopWatchingDirectories() {
        watchers.forEach { $0.cancel() }
        watchers.removeAll()
        fallbackRoots.removeAll()
        pending?.cancel()
    }

    private func scheduleRefresh() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            pending = nil
            if !fallbackRoots.isEmpty { watchDirectories(fallbackRoots) }
            await refresh()
        }
    }
}
