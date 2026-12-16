import StagehandCore
import StagehandPlatform

enum FocusConfirmation: Equatable {
    case focused
    case unavailable(WindowUnavailability)
    case failed
}

@MainActor
enum LayoutRequestPolicy: Equatable {
    case navigation
    case preferences

    func beginInputTransfer(using begin: () -> UInt64?) -> UInt64? {
        self == .navigation ? begin() : nil
    }

    func prepare(state: WorkspaceState, focusedWindowID: String?,
                 focusedWindowDisplay: DisplayID? = nil) -> WorkspaceState? {
        guard self == .preferences else { return state }
        guard let focusedWindowID,
              let space = state.spaceIndex(followingFocusTo: focusedWindowID, onDisplay: focusedWindowDisplay)
        else { return nil }
        var state = state
        if space != state.activeSpaceIndex { state.apply(.goToSpace(index: space)) }
        state.focus(windowID: focusedWindowID)
        return state
    }

    func confirmFocus(
        windowID: String,
        currentFocus: () async -> String?,
        activate: () async -> Bool,
        unavailability: () -> WindowUnavailability? = { nil },
        isParked: () -> Bool = { false },
        mayHoldFocus: () -> Bool = { true },
        notResponding: () -> Bool = { false },
        isWindowUserIsIn: () -> Bool = { false }
    ) async -> FocusConfirmation {
        guard self == .navigation else { return await currentFocus() == windowID ? .focused : .failed }
        if notResponding() { return isWindowUserIsIn() ? .focused : .unavailable(.notResponding) }
        if !isParked(), mayHoldFocus(), await currentFocus() == windowID { return .focused }
        if Task.isCancelled { return .failed }
        if await activate() { return .focused }
        if Task.isCancelled { return .failed }
        if mayHoldFocus(), await currentFocus() == windowID { return .focused }
        if Task.isCancelled { return .failed }
        return unavailability().map(FocusConfirmation.unavailable) ?? .failed
    }
}
