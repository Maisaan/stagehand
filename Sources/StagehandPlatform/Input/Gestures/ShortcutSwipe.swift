import AppKit
import Carbon
import StagehandCore

func shortcutGestureModifiers(for flags: CGEventFlags, bindings: [ShortcutBinding]) -> UInt32? {
    let modifiers = ShortcutBinding.carbonModifiers(for: flags)
    let arrowKeys = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]
    return arrowKeys.contains {
        ShortcutBinding.action(forKey: UInt32($0), modifiers: modifiers, in: bindings) != nil
    } ? modifiers : nil
}

func gestureShortcutAction(
    axis: GestureAxis, displacement: Double, modifiers: UInt32, bindings: [ShortcutBinding],
    reverseDirection: Bool = true
) -> NavigationAction? {
    let displacement = reverseDirection ? -displacement : displacement
    let key: UInt32
    switch axis {
    case .horizontal: key = UInt32(displacement < 0 ? kVK_LeftArrow : kVK_RightArrow)
    case .vertical: key = UInt32(displacement > 0 ? kVK_UpArrow : kVK_DownArrow)
    }
    return ShortcutBinding.action(forKey: key, modifiers: modifiers, in: bindings)
}
