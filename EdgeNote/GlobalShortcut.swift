import AppKit
@preconcurrency import Carbon.HIToolbox

struct SidebarShortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var keyLabel: String

    static let standard = Self(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), keyLabel: "Space")
    static let quickNote = Self(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey), keyLabel: "N")
    static let appNewNote = Self(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(cmdKey), keyLabel: "N")

    func matches(_ other: Self) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }

    var label: String {
        let symbols = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return symbols.filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + " " + keyLabel
    }

    init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    init?(event: NSEvent) {
        let flagMap: [(NSEvent.ModifierFlags, Int)] = [(.command, cmdKey), (.option, optionKey),
                                                       (.control, controlKey), (.shift, shiftKey)]
        guard !event.isARepeat, event.modifierFlags.intersection([.command, .option, .control]).isEmpty == false,
              event.keyCode != kVK_Escape, event.keyCode != kVK_Tab else { return nil }
        let label = event.keyCode == kVK_Space ? "Space" : event.characters(byApplyingModifiers: [])?.uppercased()
        guard let label, label.count == 1 || label == "Space",
              label == "Space" || label.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains) else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: flagMap.reduce(0) {
            event.modifierFlags.contains($1.0) ? $0 | UInt32($1.1) : $0
        }, keyLabel: label)
    }
}

@MainActor
final class GlobalShortcut {
    private let action: @MainActor () -> Void
    private var handler: EventHandlerRef?
    private var registered: EventHotKeyRef?
    private static var nextID: UInt32 = 1
    private var activeID: UInt32 = 0
    private var held = false
    private static let signature: OSType = 0x45444745

    init(action: @escaping @MainActor () -> Void) { self.action = action }

    func register(_ shortcut: SidebarShortcut) throws {
        if handler == nil {
            var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                          EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                                               nil, &id)
                guard status == noErr else { return status }
                let kind = GetEventKind(event)
                let owner = Unmanaged<GlobalShortcut>.fromOpaque(userData).takeUnretainedValue()
                return MainActor.assumeIsolated { owner.handle(id, kind: kind) }
            }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard result == noErr else { throw EdgeNoteError("无法初始化全局快捷键。") }
        }
        var newRegistration: EventHotKeyRef?
        let newID = Self.nextID
        Self.nextID &+= 1
        let result = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                         EventHotKeyID(signature: Self.signature, id: newID),
                                         GetApplicationEventTarget(), 0, &newRegistration)
        guard result == noErr, let newRegistration else {
            throw EdgeNoteError("无法注册 \(shortcut.label)，请换一个快捷键。")
        }
        if let registered { UnregisterEventHotKey(registered) }
        registered = newRegistration
        activeID = newID
        held = false
    }

    func invalidate() {
        if let registered { UnregisterEventHotKey(registered) }
        if let handler { RemoveEventHandler(handler) }
        registered = nil
        handler = nil
        held = false
        activeID = 0
    }

    private func handle(_ id: EventHotKeyID, kind: UInt32) -> OSStatus {
        guard id.signature == Self.signature, id.id == activeID else { return OSStatus(eventNotHandledErr) }
        if kind == kEventHotKeyReleased {
            held = false
        } else if !held {
            held = true
            action()
        }
        return noErr
    }
}
