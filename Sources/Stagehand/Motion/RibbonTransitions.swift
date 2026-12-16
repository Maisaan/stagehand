import AppKit
import StagehandCore
import StagehandPlatform

let traceGestures = ProcessInfo.processInfo.arguments.contains("--trace-gestures")

enum RibbonTransitionSource: Equatable {
    case managed
    case observedFocus
    case windowRemoval
}

func shouldSlideRibbon(from previousState: WorkspaceState, to state: WorkspaceState,
                       source: RibbonTransitionSource, hadPreview: Bool, reduceMotion: Bool) -> Bool {
    guard source != .observedFocus,
          !reduceMotion,
          previousState.activeSpaceIndex == state.activeSpaceIndex,
          state.focusedWindowID != nil else { return false }
    if source == .windowRemoval {
        return previousState.currentSpace.windowIDs != state.currentSpace.windowIDs
    }
    if hadPreview { return true }
    guard let previous = previousState.focusedWindowID, let next = state.focusedWindowID,
          previous != next else { return previousState.focusedWindowID != state.focusedWindowID }
    // Focus moving within one tile keeps the tile's place, so the ribbon stays.
    return !focusStaysInTile(from: previous, to: next, previousState: previousState, state: state)
}

/// Both windows share a tile in the active space before and after the change.
private func focusStaysInTile(from previous: String, to next: String,
                              previousState: WorkspaceState, state: WorkspaceState) -> Bool {
    guard let tile = state.currentSpace.tileIndex(of: next),
          let previousTile = previousState.currentSpace.tileIndex(of: previous) else { return false }
    return state.currentSpace.tiles[tile].windowIDs.contains(previous)
        && previousState.currentSpace.tiles[previousTile].windowIDs.contains(next)
}

func framesMatch(observed: CGRect, target: CGRect, tolerance: CGFloat = 1) -> Bool {
    abs(observed.minX - target.minX) <= tolerance
        && abs(observed.minY - target.minY) <= tolerance
        && abs(observed.width - target.width) <= tolerance
        && abs(observed.height - target.height) <= tolerance
}

func adjustedWindowHeight(current: CGFloat, available: CGFloat, growing: Bool) -> CGFloat? {
    guard current.isFinite, current > 0, available.isFinite, available > 0 else { return nil }
    let limit = available * (growing ? 1 : 0.25)
    guard growing ? current < limit : current > limit else { return nil }
    let adjustment = available * (growing ? 0.05 : -0.05)
    return growing ? min(current + adjustment, limit) : max(current + adjustment, limit)
}

func preferredHeightAfterResize(previous: CGRect, observed: CGRect, available: CGRect) -> CGFloat {
    let edgeTolerance: CGFloat = 4
    let grewFromTop = observed.height > previous.height + 3
        && observed.minY < previous.minY - 3
        && abs(observed.maxY - previous.maxY) <= edgeTolerance
    return grewFromTop && observed.minY <= available.minY + edgeTolerance
        ? available.height : observed.height
}

struct WindowFocusHistory {
    private var windowIDs: [String] = []

    mutating func record(windowID: String) {
        windowIDs.removeAll { $0 == windowID }
        windowIDs.append(windowID)
    }

    mutating func remove(windowIDs removedWindowIDs: Set<String>) {
        windowIDs.removeAll { removedWindowIDs.contains($0) }
    }

    func mostRecentWindowID(among availableWindowIDs: Set<String>) -> String? {
        windowIDs.last { availableWindowIDs.contains($0) }
    }
}

func focusMostRecentWindowAfterLoss(
    previousFocusedWindowID: String?,
    history: WindowFocusHistory,
    state: inout WorkspaceState
) {
    guard let previousFocusedWindowID,
          !state.currentSpace.windowIDs.contains(previousFocusedWindowID),
          let windowID = history.mostRecentWindowID(among: Set(state.currentSpace.windowIDs)) else { return }
    state.focus(windowID: windowID)
}

@MainActor
func prepareObservedFocus(
    state: WorkspaceState,
    notificationWindowID: String,
    focusedWindowID: String?,
    focusedWindowDisplay: DisplayID? = nil
) -> WorkspaceState? {
    guard notificationWindowID == focusedWindowID else { return nil }
    return LayoutRequestPolicy.preferences.prepare(state: state, focusedWindowID: focusedWindowID,
                                                   focusedWindowDisplay: focusedWindowDisplay)
}
