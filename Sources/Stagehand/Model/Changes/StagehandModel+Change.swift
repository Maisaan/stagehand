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
        case contestedWindowsFollowPointer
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
        let crossesDisplays: Bool
    }

    enum ChangeEnd: String {
        case noEffect, merged, superseded, refused, skipped, interrupted, failed, cancelled
    }

    struct ActiveChange {
        let id: Int
        let operation: String
        var supersededBy: Int?
        var trace: ChangeTrace
    }
}
