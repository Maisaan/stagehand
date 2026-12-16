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
    /// Shares the focused window with the space just above or below the active one.
    case shareWindowUpSpace
    case shareWindowDownSpace
    case shrinkWidth
    case growWidth
    /// Steps the focused window's width through the saved presets, wrapping at the ends.
    case nextWidthPreset
    case previousWidthPreset
    case shrinkHeight
    case growHeight
    case togglePause
    case showSettings
    /// Shows or hides the shortcut ribbon at the bottom of the screen.
    case toggleShortcutHints
    case toggleFileExplorer
    /// Focuses the pane above the focused one in its tile. The app crosses into
    /// the previous space at the tile's edge (TileChange.actionPastTileEdge).
    case focusPaneAbove
    case focusPaneBelow
    /// Swaps the focused window with the pane on that side; at the tile's edge it
    /// leaves as its own tile; alone, it joins the neighboring tile's facing edge.
    case moveWindowLeftInTile
    case moveWindowRightInTile
    /// Swaps the focused window with the pane above or below. The app moves it a
    /// space at the tile's edge (TileChange.actionPastTileEdge).
    case moveWindowUpInTile
    case moveWindowDownInTile
    /// Gives the focused window's tile a ready-made layout.
    case arrangeTile(PaneLayout)
    /// Anchors the focused space to the display on that side (negative: left); focus follows it.
    case moveSpaceToDisplay(direction: Int)

    /// Commands for Stagehand itself. They never move focus, so their chords pass
    /// through the keyboard tap to Carbon instead of reserving a focus transfer.
    public var isStagehandCommand: Bool {
        switch self {
        case .togglePause, .showSettings, .toggleShortcutHints, .toggleFileExplorer: true
        default: false
        }
    }
}
