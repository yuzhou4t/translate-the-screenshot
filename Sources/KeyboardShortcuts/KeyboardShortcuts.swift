import AppKit
import Carbon
import SwiftUI

public enum KeyboardShortcuts {
    public struct Name: Hashable, Sendable {
        public let rawValue: String
        public let initial: Shortcut?

        public init(_ rawValue: String, initial: Shortcut? = nil) {
            self.rawValue = rawValue
            self.initial = initial
        }
    }

    public struct Key: Codable, Hashable, Sendable {
        public let keyCode: UInt16
        public let display: String

        public init(keyCode: UInt16, display: String) {
            self.keyCode = keyCode
            self.display = display
        }

        public static let a = Key(keyCode: 0, display: "A")
        public static let s = Key(keyCode: 1, display: "S")
        public static let d = Key(keyCode: 2, display: "D")
        public static let c = Key(keyCode: 8, display: "C")
        public static let w = Key(keyCode: 13, display: "W")
        public static let z = Key(keyCode: 6, display: "Z")

        // Carbon registers physical key codes. Keep their labels independent of
        // the active input method and of characters produced by Option/Shift.
        private static let keyLabels: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
            26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
            34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
            42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "空格",
            50: "`", 51: "Delete", 96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8",
            101: "F9", 103: "F11", 109: "F10", 111: "F12", 118: "F4", 120: "F2",
            122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]

        static func fromEventKeyCode(_ keyCode: UInt16) -> Key? {
            keyLabels[keyCode].map { Key(keyCode: keyCode, display: $0) }
        }
    }

    public struct Shortcut: Codable, Hashable, Sendable {
        public let key: Key
        public let modifierRawValue: UInt

        public init(_ key: Key, modifiers: NSEvent.ModifierFlags) {
            self.key = key
            modifierRawValue = modifiers.normalizedShortcutRawValue
        }

        var modifierFlags: NSEvent.ModifierFlags {
            NSEvent.ModifierFlags(rawValue: modifierRawValue)
        }

        var keyLabels: [String] {
            var labels = [String]()
            if modifierFlags.contains(.control) { labels.append("⌃ Control") }
            if modifierFlags.contains(.option) { labels.append("⌥ Option") }
            if modifierFlags.contains(.shift) { labels.append("⇧ Shift") }
            if modifierFlags.contains(.command) { labels.append("⌘ Command") }
            return labels + [key.display]
        }

        var carbonModifiers: UInt32 {
            var result: UInt32 = 0
            if modifierFlags.contains(.command) {
                result |= UInt32(cmdKey)
            }
            if modifierFlags.contains(.option) {
                result |= UInt32(optionKey)
            }
            if modifierFlags.contains(.control) {
                result |= UInt32(controlKey)
            }
            if modifierFlags.contains(.shift) {
                result |= UInt32(shiftKey)
            }
            return result
        }
    }

    public struct RegistrationError: LocalizedError, Equatable, Sendable {
        public let message: String

        public var errorDescription: String? {
            message
        }
    }

    @MainActor
    public static func onKeyUp(for name: Name, action: @escaping @MainActor () -> Void) {
        HotKeyCenter.shared.register(name: name, action: action)
    }

    @MainActor
    static func shortcut(for name: Name) -> Shortcut? {
        HotKeyCenter.shared.shortcut(for: name)
    }

    @MainActor
    @discardableResult
    static func setShortcut(_ shortcut: Shortcut?, for name: Name) -> RegistrationError? {
        HotKeyCenter.shared.setShortcut(shortcut, for: name)
    }

    @MainActor
    static func registrationError(for name: Name) -> RegistrationError? {
        HotKeyCenter.shared.registrationError(for: name)
    }
}

extension KeyboardShortcuts {
    @MainActor
    public struct Recorder: View {
        private let title: String
        private let name: Name
        @ObservedObject private var center = HotKeyCenter.shared
        @Environment(\.appearsActive) private var appearsActive

        public init(_ title: String, name: Name) {
            self.title = title
            self.name = name
        }

        var shortcut: Shortcut? { center.shortcut(for: name) }
        private var isRecording: Bool { center.recordingName == name }

        public var body: some View {
            let current = shortcut
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 10) {
                    Text(title)
                    Spacer(minLength: 4)
                    if let current {
                        HStack(spacing: 4) {
                            ForEach(current.keyLabels, id: \.self) { label in
                                Text(label)
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .padding(.horizontal, 6)
                                    .frame(minWidth: 23, minHeight: 21)
                                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(current.keyLabels.joined(separator: " + "))
                    } else {
                        Text("未设置")
                            .foregroundStyle(.secondary)
                    }

                    Button(isRecording ? "取消" : (current == nil ? "设置" : "修改")) {
                        if isRecording {
                            center.stopRecording()
                        } else {
                            center.beginRecording(for: name)
                        }
                    }
                    Button("清除") {
                        center.stopRecording()
                        center.setShortcut(nil, for: name)
                    }
                    .disabled(current == nil || isRecording)
                }

                if isRecording {
                    Text(center.recordingHint)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                } else if let error = center.registrationError(for: name) {
                    Text(error.localizedDescription)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .onChange(of: appearsActive) {
                if !appearsActive && isRecording { center.stopRecording() }
            }
            .onDisappear {
                if isRecording { center.stopRecording() }
            }
        }
    }
}

@MainActor
private final class HotKeyCenter: ObservableObject {
    static let shared = HotKeyCenter()

    @Published private(set) var recordingName: KeyboardShortcuts.Name?
    @Published private(set) var recordingHint = ""
    private var monitor: Any?
    private var actions: [KeyboardShortcuts.Name: @MainActor () -> Void] = [:]
    private var hotKeyRefs: [KeyboardShortcuts.Name: EventHotKeyRef] = [:]
    private var idsToNames: [UInt32: KeyboardShortcuts.Name] = [:]
    private var registrationErrors: [KeyboardShortcuts.Name: KeyboardShortcuts.RegistrationError] = [:]
    private var installedHandler: EventHandlerRef?
    private let signature = OSType(0x5454_5348)
    private let userDefaults = UserDefaults.standard

    private init() {}

    func beginRecording(for name: KeyboardShortcuts.Name) {
        stopRecording()
        recordingName = name
        recordingHint = "请按新的组合键，按 Esc 取消"
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let name = self.recordingName else { return event }
            if event.keyCode == kVK_Escape {
                self.stopRecording()
                return nil
            }
            guard let key = KeyboardShortcuts.Key.fromEventKeyCode(event.keyCode),
                  event.modifierFlags.normalizedShortcutRawValue != 0 else {
                self.recordingHint = "请同时按住修饰键和字母、数字等按键，按 Esc 取消"
                return nil
            }
            self.stopRecording()
            self.setShortcut(.init(key, modifiers: event.modifierFlags), for: name)
            return nil
        }
    }

    func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        recordingName = nil
    }

    func register(name: KeyboardShortcuts.Name, action: @escaping @MainActor () -> Void) {
        objectWillChange.send()
        actions[name] = action
        installHandlerIfNeeded()
        let error = registerCarbonHotKey(for: name)
        registrationErrors[name] = error
        if let error {
            print("keyboard shortcut registration failed: \(name.rawValue): \(error.localizedDescription)")
        }
    }

    func shortcut(for name: KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? {
        let key = storageKey(for: name)
        if userDefaults.bool(forKey: disabledStorageKey(for: name)) {
            return nil
        }
        if let data = userDefaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(KeyboardShortcuts.Shortcut.self, from: data) {
            return decoded
        }
        return name.initial
    }

    @discardableResult
    func setShortcut(
        _ shortcut: KeyboardShortcuts.Shortcut?,
        for name: KeyboardShortcuts.Name
    ) -> KeyboardShortcuts.RegistrationError? {
        objectWillChange.send()
        let previousShortcut = self.shortcut(for: name)

        guard let shortcut else {
            unregisterCarbonHotKey(for: name)
            persistShortcut(nil, for: name)
            registrationErrors[name] = nil
            return nil
        }

        if let error = internalConflictError(for: shortcut, excluding: name) {
            registrationErrors[name] = error
            return error
        }

        unregisterCarbonHotKey(for: name)
        let error = registerCarbonHotKey(shortcut, for: name)
        if let error {
            if let previousShortcut {
                let restorationError = registerCarbonHotKey(previousShortcut, for: name)
                if let restorationError {
                    print(
                        "keyboard shortcut restoration failed: \(name.rawValue): \(restorationError.localizedDescription)"
                    )
                }
            }
            registrationErrors[name] = error
            return error
        }

        persistShortcut(shortcut, for: name)
        registrationErrors[name] = error
        return error
    }

    func registrationError(
        for name: KeyboardShortcuts.Name
    ) -> KeyboardShortcuts.RegistrationError? {
        registrationErrors[name]
    }

    func handle(id: UInt32) {
        guard let name = idsToNames[id] else {
            return
        }
        // Carbon can intercept an existing TTS shortcut before the local monitor.
        if let target = recordingName, let shortcut = shortcut(for: name) {
            stopRecording()
            setShortcut(shortcut, for: target)
            return
        }
        actions[name]?()
    }

    private func registerCarbonHotKey(
        for name: KeyboardShortcuts.Name
    ) -> KeyboardShortcuts.RegistrationError? {
        unregisterCarbonHotKey(for: name)

        guard let shortcut = shortcut(for: name), actions[name] != nil else {
            return nil
        }

        return registerCarbonHotKey(shortcut, for: name)
    }

    private func registerCarbonHotKey(
        _ shortcut: KeyboardShortcuts.Shortcut,
        for name: KeyboardShortcuts.Name
    ) -> KeyboardShortcuts.RegistrationError? {
        guard actions[name] != nil else {
            return nil
        }

        if let error = internalConflictError(for: shortcut, excluding: name) {
            return error
        }

        let id = stableID(for: name)
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        var hotKeyRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(shortcut.key.keyCode),
            shortcut.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        guard status == noErr, let hotKeyRef else {
            return KeyboardShortcuts.RegistrationError(
                message: "未更改：快捷键注册失败（\(status)），可能已被系统或其他应用占用。"
            )
        }

        idsToNames[id] = name
        hotKeyRefs[name] = hotKeyRef
        return nil
    }

    private func unregisterCarbonHotKey(for name: KeyboardShortcuts.Name) {
        if let existingRef = hotKeyRefs.removeValue(forKey: name) {
            UnregisterEventHotKey(existingRef)
        }
        idsToNames[stableID(for: name)] = nil
    }

    private func internalConflictError(
        for shortcut: KeyboardShortcuts.Shortcut,
        excluding name: KeyboardShortcuts.Name
    ) -> KeyboardShortcuts.RegistrationError? {
        guard hotKeyRefs.keys.contains(where: { registeredName in
            registeredName.rawValue != name.rawValue &&
                self.shortcut(for: registeredName) == shortcut
        }) else {
            return nil
        }

        return KeyboardShortcuts.RegistrationError(
            message: "未更改：该快捷键已被 TTS 的其他功能占用。"
        )
    }

    private func persistShortcut(
        _ shortcut: KeyboardShortcuts.Shortcut?,
        for name: KeyboardShortcuts.Name
    ) {
        let key = storageKey(for: name)
        if let shortcut,
           let data = try? JSONEncoder().encode(shortcut) {
            userDefaults.set(data, forKey: key)
            userDefaults.removeObject(forKey: disabledStorageKey(for: name))
        } else {
            userDefaults.removeObject(forKey: key)
            userDefaults.set(true, forKey: disabledStorageKey(for: name))
        }
    }

    private func installHandlerIfNeeded() {
        guard installedHandler == nil else {
            return
        }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )

            guard status == noErr else {
                return status
            }

            Task { @MainActor in
                HotKeyCenter.shared.handle(id: hotKeyID.id)
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &installedHandler
        )
    }

    private func stableID(for name: KeyboardShortcuts.Name) -> UInt32 {
        UInt32(abs(name.rawValue.hashValue) % Int(Int32.max))
    }

    private func storageKey(for name: KeyboardShortcuts.Name) -> String {
        "KeyboardShortcuts.\(name.rawValue)"
    }

    private func disabledStorageKey(for name: KeyboardShortcuts.Name) -> String {
        "\(storageKey(for: name)).disabled"
    }
}

private extension NSEvent.ModifierFlags {
    var normalizedShortcutRawValue: UInt {
        intersection([.command, .option, .control, .shift]).rawValue
    }
}
