public enum NavigationAction: Equatable, Sendable {
    case focusPrevious
    case focusNext
    case previousSpace
    case nextSpace
    case reorderPrevious
    case reorderNext
    case moveWindowUpSpace
    case moveWindowDownSpace
    case goToSpace(index: Int)
    case moveToSpace(index: Int, follow: Bool)
    case shareToSpace(index: Int)
    case shareWindowUpSpace
    case shareWindowDownSpace
    case shrinkWidth
    case growWidth
    case nextWidthPreset
    case previousWidthPreset
    case shrinkHeight
    case growHeight
    case togglePause
    case showSettings
    case toggleShortcutHints
    case toggleFileExplorer
    case focusPaneAbove
    case focusPaneBelow
    case moveWindowLeftInTile
    case moveWindowRightInTile
    case moveWindowUpInTile
    case moveWindowDownInTile
    case arrangeTile(PaneLayout)
    case moveSpaceToDisplay(direction: Int)

    public var isStagehandCommand: Bool {
        switch self {
        case .togglePause, .showSettings, .toggleShortcutHints, .toggleFileExplorer: true
        default: false
        }
    }
}
