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
          state.focusedWindowID != nil || state.focusedEdge != nil else { return false }
    if source == .windowRemoval {
        return previousState.currentSpace.windowIDs != state.currentSpace.windowIDs
    }
    if hadPreview { return true }
    guard let previous = previousState.focusedWindowID, let next = state.focusedWindowID,
          previous != next else {
        return previousState.focusedWindowID != state.focusedWindowID || previousState.focusedEdge != state.focusedEdge
    }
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

/// Result of one layout pass. `.failed` pauses and restores; `.interrupted` means the
/// session, worker, or Desktop changed underneath it.
enum LayoutOutcome: Equatable {
    case completed
    case interrupted
    case targetUnavailable(windowID: String, reason: WindowUnavailability)
    case failed(reason: String)
}

enum RibbonTranslationOutcome: Equatable {
    case readyForFocus
    case superseded
    case failed
}

enum NavigationTransitionOutcome: Equatable {
    case completed
    case superseded
    case failed
}

/// Moves the ribbon first and requests focus as the motion ends. An app that is
/// activating is busy and answers each window move late, so moving its window
/// while it activates freezes the window the user is watching mid-slide. Typing
/// stays buffered until focus is confirmed. A motion superseded by a newer
/// navigation with no typing skips activating its destination altogether.
@MainActor
func runMotionFirstNavigation(
    translate: () async -> RibbonTranslationOutcome,
    focus: () async -> Bool,
    focusConfirmed: () -> Void,
    commitInput: () -> Void,
    revealBorder: () -> Void
) async -> NavigationTransitionOutcome {
    revealBorder()
    switch await translate() {
    case .superseded: return .superseded
    case .failed: return .failed
    case .readyForFocus: break
    }
    guard await focus() else { return .failed }
    commitInput()
    focusConfirmed()
    return .completed
}

/// Starts the ribbon motion and the focus request together, for a window removal:
/// the focus moves to a window already on screen. Input is committed only once
/// focus is confirmed. A failed focus cancels the motion. `revealBorderFirst`
/// shows the border on the destination from the start.
@MainActor
func runConcurrentNavigation(
    revealBorderFirst: Bool,
    translate: @escaping () async -> RibbonTranslationOutcome,
    cancelTranslation: () -> Void,
    focus: () async -> Bool,
    focusConfirmed: () -> Void,
    commitInput: () -> Void,
    revealBorder: () -> Void
) async -> NavigationTransitionOutcome {
    if revealBorderFirst { revealBorder() }
    let translation = Task { @MainActor in await translate() }
    await Task.yield()
    let focused = await focus()
    guard focused else {
        cancelTranslation()
        _ = await translation.value
        return .failed
    }
    // A verified destination can receive input while the ribbon finishes moving.
    commitInput()
    focusConfirmed()
    let translationOutcome = await translation.value
    switch translationOutcome {
    case .superseded: return .superseded
    case .failed: return .failed
    case .readyForFocus: break
    }
    if !revealBorderFirst { revealBorder() }
    return .completed
}

func preferredParkingSide(for frame: CGRect?, relativeTo bounds: CGRect) -> WindowParkingSide? {
    guard let frame, !bounds.isEmpty, frame.midX.isFinite, bounds.midX.isFinite else { return nil }
    return frame.midX < bounds.midX ? .left : .right
}

/// With one shared edge, the free side every time keeps the parking check's side stable.
func freeParkingSide(preferred: WindowParkingSide?, sharedEdges: Set<WindowParkingSide>) -> WindowParkingSide? {
    guard sharedEdges.count == 1 else { return preferred }
    return sharedEdges.contains(.left) ? .right : .left
}

/// The display the window is on when one of its spaces is there, else the first
/// candidate: the display of its lowest-numbered space.
func displayToParkOn(candidates: [Display], displays: [Display], currentFrame: CGRect?) -> Display? {
    guard candidates.count > 1, let currentFrame else { return candidates.first }
    let onDisplay = displays.max { $0.frame.overlapArea(with: currentFrame) < $1.frame.overlapArea(with: currentFrame) }
    guard let onDisplay, onDisplay.frame.overlapArea(with: currentFrame) > 0,
          candidates.contains(where: { $0.id == onDisplay.id }) else { return candidates.first }
    return onDisplay
}

struct SharedEdgeSlide: Equatable {
    var from: [String: CGRect]
    var to: [String: CGRect]
    var snappedWindowIDs: Set<String>
}

func isBeyondSharedEdge(_ frame: CGRect, displayFrame: CGRect, sharedEdges: Set<WindowParkingSide>) -> Bool {
    (sharedEdges.contains(.left) && frame.minX < displayFrame.minX)
        || (sharedEdges.contains(.right) && frame.maxX > displayFrame.maxX)
}

/// A window resting across an edge shared with another display would draw there,
/// so it counts as hidden and parks. The focused window always shows.
func restingOffSharedEdges(_ placements: [WindowPlacement], displayFrame: CGRect,
                           sharedEdges: Set<WindowParkingSide>) -> [WindowPlacement] {
    guard !sharedEdges.isEmpty else { return placements }
    return placements.map { placement in
        guard placement.isVisible, !placement.isFocused,
              isBeyondSharedEdge(placement.frame, displayFrame: displayFrame, sharedEdges: sharedEdges) else {
            return placement
        }
        return WindowPlacement(windowID: placement.windowID, frame: placement.frame, isVisible: false, isFocused: false)
    }
}

/// A window sliding across an edge shared with another display would show there mid-slide.
func sharedEdgeSafeSlide(from: [String: CGRect], to: [String: CGRect], displayFrame: CGRect,
                         sharedEdges: Set<WindowParkingSide>) -> SharedEdgeSlide {
    var slide = SharedEdgeSlide(from: from, to: to, snappedWindowIDs: [])
    guard !sharedEdges.isEmpty else { return slide }
    func beyondSharedEdge(_ frame: CGRect) -> Bool {
        isBeyondSharedEdge(frame, displayFrame: displayFrame, sharedEdges: sharedEdges)
    }
    for (windowID, target) in to {
        guard let start = from[windowID] else { continue }
        if beyondSharedEdge(target) {
            guard start != target else { continue }
            slide.to[windowID] = start
        } else if beyondSharedEdge(start) {
            slide.from[windowID] = target
        } else {
            continue
        }
        slide.snappedWindowIDs.insert(windowID)
    }
    return slide
}

struct RibbonPositionWriteFailure: Equatable {
    let windowID: String
    let requestedFrame: CGRect
    let actualFrame: CGRect?
}

enum WindowParkingOutcome: Equatable {
    case parked
    case deferred
    case unavailable(WindowUnavailability)
    case failed
}

@discardableResult
func removeTerminatedApplication(
    pid: Int32,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>
) -> Set<String> {
    let removedIDs = Set(windows.lazy.filter { $0.pid == pid }.map(\.id))
    guard !removedIDs.isEmpty else { return [] }
    windows.removeAll { removedIDs.contains($0.id) }
    restoration.reconcile(state: &state, windowIDs: windows.map(\.id),
                          trackedWindowIDs: trackedWindowIDs.subtracting(removedIDs))
    return removedIDs
}

/// The app's windows leave the layout but stay tracked, so their memberships are
/// remembered for when it answers again.
func removeApplicationWindows(
    pid: Int32,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>
) -> Set<String> {
    let removedIDs = Set(windows.lazy.filter { $0.pid == pid }.map(\.id))
    guard !removedIDs.isEmpty else { return [] }
    windows.removeAll { removedIDs.contains($0.id) }
    restoration.reconcile(state: &state, windowIDs: windows.map(\.id), trackedWindowIDs: trackedWindowIDs)
    return removedIDs
}

@discardableResult
func removeDestroyedWindow(
    windowID: String,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>
) -> Bool {
    guard windows.contains(where: { $0.id == windowID }) else { return false }
    windows.removeAll { $0.id == windowID }
    restoration.reconcile(state: &state, windowIDs: windows.map(\.id),
                          trackedWindowIDs: trackedWindowIDs.subtracting([windowID]))
    return true
}

@discardableResult
func removeUnavailableWindow(
    windowID: String,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>
) -> Bool {
    guard windows.contains(where: { $0.id == windowID }) else { return false }
    windows.removeAll { $0.id == windowID }
    restoration.reconcile(
        state: &state,
        windowIDs: windows.map(\.id),
        trackedWindowIDs: trackedWindowIDs
    )
    return true
}

@discardableResult
func restoreAvailableWindow(
    _ window: WindowRecord,
    windows: inout [WindowRecord],
    state: inout WorkspaceState,
    restoration: inout WorkspaceRestoration,
    trackedWindowIDs: Set<String>,
    initialWidthFractions: [String: Double] = [:]
) -> Bool {
    guard !windows.contains(where: { $0.id == window.id }) else { return false }
    windows.append(window)
    restoration.reconcile(
        state: &state,
        windowIDs: windows.map(\.id),
        trackedWindowIDs: trackedWindowIDs,
        initialWidthFractions: initialWidthFractions
    )
    return true
}

@MainActor
func writeRibbonPositions(
    frames: [String: CGRect],
    writtenPositions: inout [String: CGPoint],
    backingScaleFactor: CGFloat,
    setPosition: (String, CGPoint) -> Bool
) {
    for (windowID, frame) in frames {
        let position = RibbonMotion.pixelAligned(frame.origin, backingScaleFactor: backingScaleFactor)
        if writtenPositions[windowID] == position { continue }
        if setPosition(windowID, position) {
            writtenPositions[windowID] = position
        } else {
            // AX writes during animation are presentation hints. Leave the value
            // unwritten so a later display tick can retry, then verify at commit.
            writtenPositions.removeValue(forKey: windowID)
        }
    }
}

@MainActor
func commitRibbonPositions(
    frames: [String: CGRect],
    backingScaleFactor: CGFloat,
    setPosition: (String, CGPoint) -> Bool,
    observedFrame: (String) -> CGRect?
) -> [RibbonPositionWriteFailure] {
    frames.compactMap { windowID, frame in
        let position = RibbonMotion.pixelAligned(frame.origin, backingScaleFactor: backingScaleFactor)
        guard let before = observedFrame(windowID) else {
            // A window that cannot be read is closing or its app is not answering;
            // a write would wait on the same app. The caller does not retry it.
            return RibbonPositionWriteFailure(windowID: windowID, requestedFrame: frame, actualFrame: nil)
        }
        if ribbonPositionMatches(before.origin, position) { return nil }
        _ = setPosition(windowID, position)
        let actual = observedFrame(windowID)
        guard actual.map({ ribbonPositionMatches($0.origin, position) }) != true else { return nil }
        return RibbonPositionWriteFailure(windowID: windowID, requestedFrame: frame, actualFrame: actual)
    }
}

private func ribbonPositionMatches(_ lhs: CGPoint, _ rhs: CGPoint, tolerance: CGFloat = 1) -> Bool {
    lhs.x.isFinite && lhs.y.isFinite && rhs.x.isFinite && rhs.y.isFinite &&
        abs(lhs.x - rhs.x) <= tolerance && abs(lhs.y - rhs.y) <= tolerance
}

@MainActor
func parkWindow(
    windowID: String,
    park: (String) -> Bool,
    observedFrame: (String) -> CGRect?,
    unavailability: (String) -> WindowUnavailability? = { _ in nil },
    canRetry: () -> Bool = { true }
) async -> WindowParkingOutcome {
    for delay in [Duration.zero, .milliseconds(8), .milliseconds(24), .milliseconds(56)] {
        if delay != .zero {
            do { try await Task.sleep(for: delay) }
            catch { return .deferred }
        }
        guard !Task.isCancelled, canRetry() else { return .deferred }
        if park(windowID) { return .parked }
        if let reason = unavailability(windowID) { return .unavailable(reason) }
        if observedFrame(windowID) == nil { return .deferred }
    }
    return .failed
}
