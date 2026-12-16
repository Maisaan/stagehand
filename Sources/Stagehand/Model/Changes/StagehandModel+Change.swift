import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    enum Change: Equatable {
        case action(NavigationAction)
        case remove(String)
        case share(windowID: String, spaceIndex: Int)
        case focus(String)
        case moveMembership(windowID: String, fromSpaceIndex: Int, toSpaceIndex: Int)
        case shareMembership(windowID: String, fromSpaceIndex: Int, toSpaceIndex: Int)
        case removeMembership(windowID: String, fromSpaceIndex: Int)
        case reorderWindow(windowID: String, toIndex: Int, spaceIndex: Int)
        case focusInSpace(windowID: String, spaceIndex: Int)
        /// The pointer crossed onto a display showing a placeholder: only the contested
        /// windows move to their holders. No app bar, typing hold or focus change.
        case contestedWindowsFollowPointer
        /// A change to the active space's tiles that is refused, without
        /// pausing, when a tile would not fit.
        case tiles(TileChange)
        case observedFocus(String)
        case windowRemoval
        case refresh
        case preferences

        var policy: LayoutRequestPolicy {
            switch self {
            case .preferences, .observedFocus, .moveMembership,
                 .shareMembership, .removeMembership, .reorderWindow, .contestedWindowsFollowPointer: .preferences
            default: .navigation
            }
        }

        var isWindowNavigation: Bool {
            self == .action(.focusNext) || self == .action(.focusPrevious)
        }

        var ribbonTransitionSource: RibbonTransitionSource {
            if case .observedFocus = self { return .observedFocus }
            if case .windowRemoval = self { return .windowRemoval }
            return .managed
        }

        var diagnosticName: String {
            switch self {
            case .action(let action): "action.\(action)"
            case .remove: "removeMembership"
            case .share: "shareMembership"
            case .focus: "focusWindow"
            case .moveMembership: "moveMembershipFromSettings"
            case .shareMembership: "shareMembershipFromSettings"
            case .removeMembership: "removeMembershipFromSettings"
            case .reorderWindow: "reorderWindow"
            case .focusInSpace: "focusWindowFromSettings"
            case .contestedWindowsFollowPointer: "contestedWindowsFollowPointer"
            case .tiles(let change): "tiles.\(change.diagnosticName)"
            case .observedFocus: "observedFocus"
            case .windowRemoval: "windowRemoval"
            case .refresh: "refresh"
            case .preferences: "preferences"
            }
        }

        var focusesAlongsideRibbon: Bool { self == .windowRemoval }

        /// Who asked: a command (shortcut, click, menu or a test driver) or Stagehand itself.
        /// A gesture's change is marked by its gestureID instead.
        var diagnosticOrigin: String {
            switch self {
            case .observedFocus, .windowRemoval, .refresh, .preferences: "system"
            default: "command"
            }
        }
    }

    struct PendingChange {
        let id: Int
        let change: Change
        let token: UInt64?
        let previousState: WorkspaceState?
        let motionStart: [String: CGRect]?
        let trace: ChangeTrace
        /// ⌃⌥←/→ from the keyboard: at the ribbon's end, focus crosses to the next display.
        let crossesDisplays: Bool
    }

    /// How a queued change ended, other than `change_completed`.
    enum ChangeEnd: String {
        case noEffect, merged, superseded, refused, skipped, interrupted, failed, cancelled
    }

    /// The change being processed until its terminal event is logged.
    struct ActiveChange {
        let id: Int
        let operation: String
        var supersededBy: Int?
        var trace: ChangeTrace
    }
}
