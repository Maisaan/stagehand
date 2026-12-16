import Foundation
import StagehandPlatform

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
