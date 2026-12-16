import AppKit
import Carbon
import StagehandCore

extension ShortcutBinding {
    public static func action(for event: CGEvent, in bindings: [Self] = defaults) -> NavigationAction? {
        let key = UInt32(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let modifiers = carbonModifiers(for: event.flags)
        return action(forKey: key, modifiers: modifiers, in: bindings)
    }

    static func action(forKey key: UInt32, modifiers: UInt32, in bindings: [Self]) -> NavigationAction? {
        if let exact = bindings.first(where: {
            $0.isEnabled && $0.key == key && $0.modifiers == modifiers
        }) {
            return exact.action
        }
        let withoutCapsLock = ModifierKey.withoutCapsLock(modifiers)
        guard withoutCapsLock != modifiers else { return nil }
        return bindings.first {
            $0.isEnabled && $0.key == key && $0.modifiers == withoutCapsLock
        }?.action
    }

    public static func carbonModifiers(for flags: CGEventFlags) -> UInt32 {
        var modifiers: UInt32 = 0
        for key in ModifierKey.inDisplayOrder where flags.contains(key.eventFlag) { modifiers |= key.carbonMask }
        return modifiers
    }

    static func modifierLabel(_ modifiers: UInt32) -> String {
        ModifierKey.inDisplayOrder.filter { modifiers & $0.carbonMask != 0 }.map(\.symbol).joined(separator: " ")
    }
}
