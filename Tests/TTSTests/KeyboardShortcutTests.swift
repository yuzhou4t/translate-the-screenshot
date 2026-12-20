#if canImport(Testing)
@testable import KeyboardShortcuts
import AppKit
import Testing

@Suite("Shortcut settings")
struct KeyboardShortcutTests {
    @Test("Recorder shows the default, reflects edits, and respects a cleared default after reopening")
    @MainActor
    func recorderBinding() {
        let name = KeyboardShortcuts.Name(UUID().uuidString, initial: .init(.a, modifiers: .control))
        let key = "KeyboardShortcuts.\(name.rawValue)"
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: key + ".disabled")
        }

        let recorder = KeyboardShortcuts.Recorder("截图到剪贴板", name: name)
        #expect(recorder.shortcut?.keyLabels == ["⌃ Control", "A"])
        let custom = KeyboardShortcuts.Shortcut(.d, modifiers: [.option, .command])
        #expect(KeyboardShortcuts.setShortcut(custom, for: name) == nil)
        #expect(recorder.shortcut == custom)
        #expect(KeyboardShortcuts.Recorder("重新打开", name: name).shortcut == custom)
        #expect(KeyboardShortcuts.setShortcut(nil, for: name) == nil)
        #expect(recorder.shortcut == nil)
        #expect(KeyboardShortcuts.Recorder("重新打开", name: name).shortcut == nil)
    }

    @Test("All letters and digits are available, with Escape reserved for cancellation")
    func keyCodes() {
        let labels = Set((UInt16(0)...126).compactMap { KeyboardShortcuts.Key.fromEventKeyCode($0)?.display })
        #expect(Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".map(String.init)).isSubset(of: labels))
        #expect(KeyboardShortcuts.Key.fromEventKeyCode(7)?.display == "X")
        #expect(KeyboardShortcuts.Key.fromEventKeyCode(53) == nil)
    }
}
#endif
