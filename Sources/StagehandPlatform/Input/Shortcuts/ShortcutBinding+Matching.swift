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
        guard modifiers & UInt32(alphaLock) != 0 else { return nil }
        let withoutCapsLock = modifiers & ~UInt32(alphaLock)
        return bindings.first {
            $0.isEnabled && $0.key == key && $0.modifiers == withoutCapsLock
        }?.action
    }

    public static func carbonModifiers(for flags: CGEventFlags) -> UInt32 {
        var modifiers: UInt32 = 0
        if flags.contains(.maskControl) { modifiers |= UInt32(controlKey) }
        if flags.contains(.maskAlternate) { modifiers |= UInt32(optionKey) }
        if flags.contains(.maskShift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.maskCommand) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.maskAlphaShift) { modifiers |= UInt32(alphaLock) }
        return modifiers
    }

    static func modifierLabel(_ modifiers: UInt32) -> String {
        var labels: [String] = []
        if modifiers & UInt32(controlKey) != 0 { labels.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { labels.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { labels.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { labels.append("⌘") }
        if modifiers & UInt32(alphaLock) != 0 { labels.append("⇪") }
        return labels.joined(separator: " ")
    }
}
