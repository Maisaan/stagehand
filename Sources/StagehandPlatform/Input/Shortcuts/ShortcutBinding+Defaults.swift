import Carbon
import StagehandCore

extension ShortcutBinding {
    public static let defaults: [Self] = {
        let base = UInt32(controlKey | optionKey)
        let command = UInt32(cmdKey)
        let shift = UInt32(shiftKey)
        var bindings: [Self] = [
            .init(id: "focusPrevious", title: "Previous window", group: .windowNavigation,
                  key: UInt32(kVK_LeftArrow), modifiers: base, keyLabel: "←", isEnabled: true,
                  action: .focusPrevious),
            .init(id: "focusNext", title: "Next window", group: .windowNavigation,
                  key: UInt32(kVK_RightArrow), modifiers: base, keyLabel: "→", isEnabled: true,
                  action: .focusNext),
            .init(id: "reorderPrevious", title: "Move current tile left", group: .windowOrder,
                  key: UInt32(kVK_LeftArrow), modifiers: base | command | shift, keyLabel: "←", isEnabled: true,
                  action: .reorderPrevious),
            .init(id: "reorderNext", title: "Move current tile right", group: .windowOrder,
                  key: UInt32(kVK_RightArrow), modifiers: base | command | shift, keyLabel: "→", isEnabled: true,
                  action: .reorderNext),
            .init(id: "shrinkWidth", title: "Shrink window width", group: .windowSize,
                  key: UInt32(kVK_ANSI_Minus), modifiers: base, keyLabel: "-",
                  isEnabled: true, action: .shrinkWidth),
            .init(id: "growWidth", title: "Grow window width", group: .windowSize,
                  key: UInt32(kVK_ANSI_Equal), modifiers: base, keyLabel: "=",
                  isEnabled: true, action: .growWidth),
            .init(id: "shrinkHeight", title: "Shrink window height", group: .windowSize,
                  key: UInt32(kVK_ANSI_Minus), modifiers: base | command, keyLabel: "-",
                  isEnabled: true, action: .shrinkHeight),
            .init(id: "growHeight", title: "Grow window height", group: .windowSize,
                  key: UInt32(kVK_ANSI_Equal), modifiers: base | command, keyLabel: "=",
                  isEnabled: true, action: .growHeight),
            .init(id: "nextWidthPreset", title: "Next width preset", group: .windowSize,
                  key: UInt32(kVK_ANSI_0), modifiers: base, keyLabel: "0",
                  isEnabled: true, action: .nextWidthPreset),
            .init(id: "previousWidthPreset", title: "Previous width preset", group: .windowSize,
                  key: UInt32(kVK_ANSI_0), modifiers: base | shift, keyLabel: "0",
                  isEnabled: false, action: .previousWidthPreset),
            .init(id: "togglePause", title: "Start or pause Stagehand", group: .stagehand,
                  key: UInt32(kVK_Escape), modifiers: base, keyLabel: "esc", isEnabled: true,
                  action: .togglePause),
            .init(id: "showSettings", title: "Open settings", group: .stagehand,
                  key: UInt32(kVK_ANSI_Comma), modifiers: base, keyLabel: ",", isEnabled: true,
                  action: .showSettings),
            .init(id: "toggleShortcutHints", title: "Show or hide shortcuts", group: .stagehand,
                  key: UInt32(kVK_ANSI_Slash), modifiers: base | command, keyLabel: "/", isEnabled: true,
                  action: .toggleShortcutHints),
        ]
        let numbers = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                       kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (index, key) in numbers.enumerated() {
            let number = index + 1
            bindings.append(.init(
                id: "goToSpace.\(number)", title: "Switch to space \(number)", group: .spaceSwitching,
                key: UInt32(key), modifiers: base, keyLabel: "\(number)", isEnabled: true,
                action: .goToSpace(index: index)
            ))
            bindings.append(.init(
                id: "shareToSpace.\(number)", title: "Share window with space \(number)", group: .spaceSharing,
                key: UInt32(key), modifiers: base | shift, keyLabel: "\(number)", isEnabled: true,
                action: .shareToSpace(index: index)
            ))
            bindings.append(.init(
                id: "moveToSpace.\(number)", title: "Move window to space \(number)", group: .spaceMoving,
                key: UInt32(key), modifiers: base | command, keyLabel: "\(number)", isEnabled: true,
                action: .moveToSpace(index: index, follow: true)
            ))
        }
        // Added with tiles. They stay after every older binding: on load a later
        // duplicate is the one turned off, so a chord a user already recorded
        // keeps working and a new default that collides with it is turned off.
        bindings += [
            .init(id: "moveWindowLeftInTile", title: "Move current window left", group: .windowOrder,
                  key: UInt32(kVK_LeftArrow), modifiers: base | command, keyLabel: "←", isEnabled: true,
                  action: .moveWindowLeftInTile),
            .init(id: "moveWindowRightInTile", title: "Move current window right", group: .windowOrder,
                  key: UInt32(kVK_RightArrow), modifiers: base | command, keyLabel: "→", isEnabled: true,
                  action: .moveWindowRightInTile),
            .init(id: "focusPaneAbove", title: "Pane above, or previous space", group: .windowNavigation,
                  key: UInt32(kVK_UpArrow), modifiers: base, keyLabel: "↑", isEnabled: true,
                  action: .focusPaneAbove),
            .init(id: "focusPaneBelow", title: "Pane below, or next space", group: .windowNavigation,
                  key: UInt32(kVK_DownArrow), modifiers: base, keyLabel: "↓", isEnabled: true,
                  action: .focusPaneBelow),
            .init(id: "moveWindowUpInTile", title: "Move current window up in tile, or up one space", group: .windowOrder,
                  key: UInt32(kVK_UpArrow), modifiers: base | command, keyLabel: "↑", isEnabled: true,
                  action: .moveWindowUpInTile),
            .init(id: "moveWindowDownInTile", title: "Move current window down in tile, or down one space", group: .windowOrder,
                  key: UInt32(kVK_DownArrow), modifiers: base | command, keyLabel: "↓", isEnabled: true,
                  action: .moveWindowDownInTile),
            .init(id: "layoutSingle", title: "One window per tile", group: .tileLayout,
                  key: UInt32(kVK_ANSI_U), modifiers: base, keyLabel: "U", isEnabled: true,
                  action: .arrangeTile(.single)),
            .init(id: "layoutSideBySide", title: "Side by side", group: .tileLayout,
                  key: UInt32(kVK_ANSI_S), modifiers: base, keyLabel: "S", isEnabled: true,
                  action: .arrangeTile(.sideBySide)),
            .init(id: "layoutStacked", title: "Stacked", group: .tileLayout,
                  key: UInt32(kVK_ANSI_T), modifiers: base, keyLabel: "T", isEnabled: true,
                  action: .arrangeTile(.stacked)),
            .init(id: "layoutGrid", title: "2×2 grid", group: .tileLayout,
                  key: UInt32(kVK_ANSI_G), modifiers: base, keyLabel: "G", isEnabled: true,
                  action: .arrangeTile(.grid)),
            .init(id: "layoutWideOverTwo", title: "One wide over two", group: .tileLayout,
                  key: UInt32(kVK_ANSI_W), modifiers: base, keyLabel: "W", isEnabled: true,
                  action: .arrangeTile(.wideOverTwo)),
        ]
        // Added with multiple displays, after the tile bindings for the same reason.
        bindings += [
            .init(id: "moveSpaceToPreviousDisplay", title: "Move space to the display on the left",
                  group: .displayMoving, key: UInt32(kVK_LeftArrow), modifiers: base | command | shift,
                  keyLabel: "←", isEnabled: false, action: .moveSpaceToDisplay(direction: -1)),
            .init(id: "moveSpaceToNextDisplay", title: "Move space to the display on the right",
                  group: .displayMoving, key: UInt32(kVK_RightArrow), modifiers: base | command | shift,
                  keyLabel: "→", isEnabled: false, action: .moveSpaceToDisplay(direction: 1)),
        ]
        // Added when ⇧ came to mean share, after every older binding for the same reason.
        bindings += [
            .init(id: "shareWindowUpSpace", title: "Share window with the space above", group: .spaceSharing,
                  key: UInt32(kVK_UpArrow), modifiers: base | shift, keyLabel: "↑", isEnabled: true,
                  action: .shareWindowUpSpace),
            .init(id: "shareWindowDownSpace", title: "Share window with the space below", group: .spaceSharing,
                  key: UInt32(kVK_DownArrow), modifiers: base | shift, keyLabel: "↓", isEnabled: true,
                  action: .shareWindowDownSpace),
        ]
        bindings.append(.init(id: "toggleFileExplorer", title: "Show or hide file explorer", group: .stagehand,
                              key: UInt32(kVK_Space), modifiers: UInt32(controlKey), keyLabel: "space", isEnabled: true,
                              action: .toggleFileExplorer))
        return bindings
    }()

    static let defaultsByID = Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0) })

    public static func defaultBinding(id: String) -> Self? {
        defaultsByID[id]
    }
}
