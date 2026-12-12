import AppKit

enum ClipboardManagerError: LocalizedError {
    case copyTimedOut
    case noTextCopied

    var errorDescription: String? {
        switch self {
        case .copyTimedOut:
            "无法从剪贴板读取选中文字。"
        case .noTextCopied:
            "当前选择没有复制到文本。"
        }
    }
}

@MainActor
final class ClipboardManager {
    private struct PasteboardItemSnapshot {
        var values: [(type: NSPasteboard.PasteboardType, data: Data)]
    }

    private var isCopying = false

    func readTextByCopyingSelection() async throws -> String {
        try await readSelection(on: .general, copy: simulateCommandC)
    }

    func readSelection(on pasteboard: NSPasteboard, timeout: Duration = .milliseconds(800),
                       copy: () -> Void) async throws -> String {
        try Task.checkCancellation()
        guard !isCopying else { throw ClipboardManagerError.copyTimedOut }
        isCopying = true
        defer { isCopying = false }
        let previous = pasteboard.changeCount
        let snapshot = makeSnapshot(from: pasteboard)
        guard pasteboard.changeCount == previous else { throw ClipboardManagerError.copyTimedOut }
        try Task.checkCancellation()
        copy()

        let deadline = ContinuousClock.now + timeout
        while pasteboard.changeCount == previous && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(25)) } catch { break }
        }
        let observed = pasteboard.changeCount
        // If nothing was copied, avoid a redundant clear/write and the clipboard notification.
        // More than one owner change can include a newer user copy, which must take precedence.
        guard observed == previous + 1 else {
            try Task.checkCancellation()
            throw ClipboardManagerError.copyTimedOut
        }
        defer {
            if pasteboard.changeCount == observed { restore(snapshot, to: pasteboard) }
        }
        try Task.checkCancellation()
        guard let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { throw ClipboardManagerError.noTextCopied }
        guard pasteboard.changeCount == observed else { throw ClipboardManagerError.copyTimedOut }
        return text
    }

    private func makeSnapshot(from pasteboard: NSPasteboard) -> [PasteboardItemSnapshot] {
        pasteboard.pasteboardItems?.map { item in
            let values = item.types.compactMap { type -> (NSPasteboard.PasteboardType, Data)? in
                guard let data = item.data(forType: type) else {
                    return nil
                }
                return (type, data)
            }
            return PasteboardItemSnapshot(values: values)
        } ?? []
    }

    private func restore(_ snapshot: [PasteboardItemSnapshot], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()

        let restoredItems = snapshot.map { snapshotItem in
            let item = NSPasteboardItem()
            for value in snapshotItem.values {
                item.setData(value.data, forType: value.type)
            }
            return item
        }

        if !restoredItems.isEmpty { pasteboard.writeObjects(restoredItems) }
    }

    private func simulateCommandC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyCodeC: CGKeyCode = 8

        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCodeC, keyDown: true)
        keyDown?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCodeC, keyDown: false)
        keyUp?.flags = .maskCommand
        keyUp?.post(tap: .cghidEventTap)
    }
}
