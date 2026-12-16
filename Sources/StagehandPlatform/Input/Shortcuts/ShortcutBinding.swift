import Carbon
import StagehandCore

public struct ShortcutBinding: Identifiable, Equatable, Sendable {
    public enum Group: String, Hashable, Sendable {
        case windowNavigation
        case spaceNavigation
        case windowOrder
        case tileLayout
        case spaceSwitching
        case spaceSharing
        case spaceMoving
        case displayMoving
        case windowSize
        case stagehand
    }

    public let id: String
    public let title: String
    public let group: Group
    public var key: UInt32
    public var modifiers: UInt32
    public var keyLabel: String
    public var isEnabled: Bool
    public let action: NavigationAction

    public var label: String {
        [modifierLabel, keyLabel]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The modifiers as shown beside the key. Shift is implied by "+".
    public var modifierLabel: String {
        Self.modifierLabel(keyLabel == "+" ? modifiers & ~UInt32(shiftKey) : modifiers)
    }

    public var isDefault: Bool {
        Self.defaultsByID[id] == self
    }
}
