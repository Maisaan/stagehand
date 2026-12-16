import Carbon

extension ShortcutBinding {
    static let supportedModifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey | alphaLock)
    /// A chord needs one of these. Shift and Caps Lock alone would capture ordinary typing.
    static let requiredModifiers = UInt32(controlKey | optionKey | cmdKey)
    /// Virtual key codes above this are not keyboard keys.
    static let maximumVirtualKeyCode: UInt32 = 0x7F
    /// Chords macOS owns. Consuming them would hide quitting, closing, switching, and Spotlight.
    static let systemChords: [(key: UInt32, modifiers: UInt32, label: String)] = [
        (UInt32(kVK_ANSI_Q), UInt32(cmdKey), "⌘ Q"),
        (UInt32(kVK_ANSI_W), UInt32(cmdKey), "⌘ W"),
        (UInt32(kVK_Tab), UInt32(cmdKey), "⌘ Tab"),
        (UInt32(kVK_Space), UInt32(cmdKey), "⌘ Space"),
        (UInt32(kVK_ANSI_H), UInt32(cmdKey), "⌘ H"),
        (UInt32(kVK_ANSI_M), UInt32(cmdKey), "⌘ M"),
        (UInt32(kVK_ANSI_Q), UInt32(controlKey | cmdKey), "⌃ ⌘ Q"),
        (UInt32(kVK_Escape), UInt32(optionKey | cmdKey), "⌥ ⌘ Esc"),
    ]

    /// The user-facing reason a chord cannot be a Stagehand shortcut, or nil when it can.
    public static func validationIssue(key: UInt32, modifiers: UInt32, keyLabel: String) -> String? {
        guard key <= maximumVirtualKeyCode else { return "That key isn't supported." }
        guard modifiers & ~supportedModifiers == 0 else { return "That modifier isn't supported." }
        guard modifiers & requiredModifiers != 0 else {
            return "Add Control, Option, or Command to the shortcut. Shift and Caps Lock only work together with one of those."
        }
        let withoutCapsLock = ModifierKey.withoutCapsLock(modifiers)
        if let system = systemChords.first(where: { $0.key == key && $0.modifiers == withoutCapsLock }) {
            return "\(system.label) is a macOS shortcut and can't be reassigned."
        }
        guard !keyLabel.isEmpty, keyLabel.count <= 12 else { return "That key isn't supported." }
        return nil
    }

    /// Caps Lock is optional when matching, so two chords that differ only by Caps Lock
    /// would both fire for the same press.
    public static func conflict(in bindings: [Self], key: UInt32, modifiers: UInt32, excluding id: String) -> Self? {
        let chord = Self.chord(key: key, modifiers: modifiers)
        return bindings.first { $0.id != id && $0.isEnabled && $0.chordIgnoringCapsLock == chord }
    }

    var chordIgnoringCapsLock: UInt64 {
        Self.chord(key: key, modifiers: modifiers)
    }

    private static func chord(key: UInt32, modifiers: UInt32) -> UInt64 {
        UInt64(key) << 32 | UInt64(ModifierKey.withoutCapsLock(modifiers))
    }
}
