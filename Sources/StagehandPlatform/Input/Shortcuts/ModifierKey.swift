import AppKit
import Carbon

struct ModifierKey {
    let eventFlag: CGEventFlags
    let carbonMask: UInt32
    let symbol: String

    static let inDisplayOrder = [
        ModifierKey(eventFlag: .maskControl, carbonMask: UInt32(controlKey), symbol: "⌃"),
        ModifierKey(eventFlag: .maskAlternate, carbonMask: UInt32(optionKey), symbol: "⌥"),
        ModifierKey(eventFlag: .maskShift, carbonMask: UInt32(shiftKey), symbol: "⇧"),
        ModifierKey(eventFlag: .maskCommand, carbonMask: UInt32(cmdKey), symbol: "⌘"),
        ModifierKey(eventFlag: .maskAlphaShift, carbonMask: UInt32(alphaLock), symbol: "⇪"),
    ]

    static func withoutCapsLock(_ carbonModifiers: UInt32) -> UInt32 {
        carbonModifiers & ~UInt32(alphaLock)
    }
}
