import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func parkingFailureDetails(window: WindowRecord, preferredSide: WindowParkingSide?) -> [String: String] {
        var details = [
            "bundleIdentifier": window.bundleIdentifier,
            "pid": String(window.pid),
            "windowID": window.id,
            "preferredSide": preferredSide == .left ? "left" : preferredSide == .right ? "right" : "none",
            "remnantWidth": String(Double(parkedRemnantWidth(forBundleIdentifier: window.bundleIdentifier))),
            "parked": String(windowSystem.isParked(windowID: window.id))
        ]
        if let frame = windowSystem.observedFrame(windowID: window.id) {
            details["observedX"] = String(Double(frame.minX))
            details["observedY"] = String(Double(frame.minY))
            details["observedWidth"] = String(Double(frame.width))
            details["observedHeight"] = String(Double(frame.height))
        }
        return details
    }

    enum HiddenWindowParking {
        case completed
        case interrupted
        case failed(details: [String: String])
    }

    /// Parks every managed window outside `keeping` and off the other displays, on its parking
    /// display, on the side its layout frame falls. One that turns out minimized or closed leaves the ribbon.
    func parkHiddenWindows(keeping keptIDs: Set<String>,
                                   layoutFrames: [String: CGRect]) async -> HiddenWindowParking {
        let arrangement = displayArrangement
        let focused = focusedDisplay(in: arrangement)
        let keptIDs = keptIDs.union(windowsShownOnOtherDisplays(in: arrangement))
        for window in windows where !keptIDs.contains(window.id) {
            let display = focused.map { parkingDisplay(windowID: window.id, in: arrangement, focused: $0) }
            let parkingSide = display.flatMap { display in
                freeParkingSide(
                    preferred: focused.flatMap { preferredParkingSide(for: layoutFrames[window.id], relativeTo: $0.visibleFrame) },
                    sharedEdges: arrangement.sharedEdges(of: display.id)
                )
            }
            let remnantWidth = parkedRemnantWidth(forBundleIdentifier: window.bundleIdentifier)
            let parking = await parkWindow(
                windowID: window.id,
                park: {
                    windowSystem.park(windowID: $0, bounds: display?.visibleFrame,
                                      preferredSide: parkingSide, remnantWidth: remnantWidth)
                },
                observedFrame: { windowSystem.observedFrame(windowID: $0) },
                unavailability: { windowSystem.unavailability(windowID: $0) },
                canRetry: { self.isRunning && !self.isSuspended && self.desktopScope.refresh() == .home }
            )
            guard isRunning, !isSuspended, !Task.isCancelled else { return .interrupted }
            guard desktopScope.refresh() == .home else {
                nativeDesktopChanged()
                return .interrupted
            }
            switch parking {
            case .unavailable(let reason):
                dropUnavailableWindow(window.id, reason: reason, detectedBy: "parking")
            case .failed:
                warning = "Stagehand couldn't move \(window.appName) out of this space. It paused and restored your windows."
                    + (remnantWidth > WindowTuning.parkedRemnantWidth ? ""
                       : " If \(window.appName) keeps its windows on screen, allow it a wider parked edge in Settings > Layout.")
                return .failed(details: parkingFailureDetails(window: window, preferredSide: parkingSide))
            case .parked, .deferred:
                break
            }
        }
        return .completed
    }
}
