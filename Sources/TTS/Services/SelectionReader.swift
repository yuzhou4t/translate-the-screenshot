import AppKit
import ApplicationServices
import Foundation

enum SelectionReaderError: LocalizedError {
    case accessibilityPermissionMissing
    case emptySelection

    var errorDescription: String? {
        switch self {
        case .accessibilityPermissionMissing:
            "需要辅助功能权限才能读取选中文字。"
        case .emptySelection:
            "请先选中一段文字，再按快捷键。"
        }
    }
}

@MainActor
final class SelectionReader {
    private let clipboardManager: ClipboardManager
    private let permissionManager: PermissionManager

    init(clipboardManager: ClipboardManager, permissionManager: PermissionManager) {
        self.clipboardManager = clipboardManager
        self.permissionManager = permissionManager
    }

    func readSelectedText() async throws -> String {
        try Task.checkCancellation()
        guard permissionManager.isAccessibilityTrusted else {
            permissionManager.openAccessibilityPromptIfNeeded()
            throw SelectionReaderError.accessibilityPermissionMissing
        }
        let originalApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let text = await Task.detached(priority: .userInitiated) { Self.readWithAccessibility() }.value
        try Task.checkCancellation()
        // Never send the fallback copy shortcut to a different app after an AX timeout.
        guard originalApp == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            throw SelectionReaderError.emptySelection
        }
        if let text, !text.isEmpty { return text }
        let copiedText = try await clipboardManager.readTextByCopyingSelection()

        guard !copiedText.isEmpty else {
            throw SelectionReaderError.emptySelection
        }

        return copiedText
    }

    private nonisolated static func readWithAccessibility() -> String? {
        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedObject: AnyObject?
        let focusedResult = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedObject
        )

        guard focusedResult == .success,
              let focusedObject, CFGetTypeID(focusedObject) == AXUIElementGetTypeID() else {
            return nil
        }

        let focusedElement = focusedObject as! AXUIElement
        AXUIElementSetMessagingTimeout(focusedElement, 0.35)
        var selectedTextObject: AnyObject?
        let selectedTextResult = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            &selectedTextObject
        )

        guard selectedTextResult == .success,
              let selectedText = selectedTextObject as? String else {
            return nil
        }

        return selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
