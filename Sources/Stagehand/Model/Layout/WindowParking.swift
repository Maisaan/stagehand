import AppKit
import StagehandCore
import StagehandPlatform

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

enum WindowParkingOutcome: Equatable {
    case parked
    case deferred
    case unavailable(WindowUnavailability)
    case failed
}

let windowWriteRetryDelays: [Duration] = [.milliseconds(8), .milliseconds(24), .milliseconds(56)]

@MainActor
func parkWindow(
    windowID: String,
    park: (String) -> Bool,
    observedFrame: (String) -> CGRect?,
    unavailability: (String) -> WindowUnavailability? = { _ in nil },
    canRetry: () -> Bool = { true }
) async -> WindowParkingOutcome {
    for delay in [Duration.zero] + windowWriteRetryDelays {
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
