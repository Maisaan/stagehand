import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    /// Moves a window during ribbon motion without waiting for its app. Only the
    /// newest position is written; finishMotionWrites() waits for the last one.
    /// Returns false when the window cannot be moved, such as a parked window.
    @discardableResult
    public func setMotionPosition(windowID: String, position: CGPoint) -> Bool {
        guard position.x.isFinite, position.y.isFinite else { return false }
        if nativeWindows.contains(windowID: windowID) {
            return nativeWindows.setPosition(windowID: windowID, position: position)
        }
        guard let tracked = windows[windowID], tracked.isAdmitted,
              !tracked.parking.isParked else { return false }
        guard captureOriginalFrame(windowID: windowID) else { return false }
        // Attached dialogs move with their owner, which needs before-and-after reads.
        if ownedWindows.contains(where: { $0.parentID == windowID }) {
            return moveWithOwnedWindows(windowID: windowID) {
                accessibility.writePosition(tracked.element, position: position)
            }
        }
        motionWriter.write(windowID: windowID, pid: tracked.record.pid, element: tracked.element, position: position)
        return true
    }

    /// Brings a window to the front without activating its app, so the window
    /// being switched to is on top from the first frame; activation follows later.
    public func raiseWithoutActivating(windowID: String) {
        guard !nativeWindows.contains(windowID: windowID),
              let tracked = windows[windowID], tracked.isAdmitted else { return }
        motionWriter.raise(pid: tracked.record.pid, element: tracked.element)
    }

    public func finishMotionWrites() async {
        await motionWriter.flush()
    }

    /// Since the last reset: positions requested, AX writes sent and how apps answered them,
    /// the slowest write, and the longest any window, and `focusedWindowID`, went without moving.
    public func motionWriteStatistics(reset: Bool, focusedWindowID: String?) -> [String: String] {
        let statistics = motionWriter.statistics
        if reset { motionWriter.resetStatistics() }
        return ["motionPositionsRequested": String(statistics.summary.requested),
                "motionWritesSent": String(statistics.summary.sent),
                "motionWritesAcknowledged": String(statistics.summary.acknowledged),
                "motionWritesUnacknowledged": String(statistics.summary.unacknowledged),
                "motionWritesFailed": String(statistics.summary.failed),
                "slowestMotionWriteMilliseconds": String(statistics.slowestMilliseconds),
                "largestMotionGapMilliseconds": String(statistics.largestGapMilliseconds.values.max() ?? 0),
                "focusedMotionGapMilliseconds": String(focusedWindowID.flatMap {
                    statistics.largestGapMilliseconds[$0] } ?? 0),
                "enhancedUserInterfacePIDs": statistics.enhancedUserInterfacePIDs.sorted().map(String.init)
                    .joined(separator: ",")]
    }

    public func motionWriteSummary(reset: Bool) -> MotionWriteSummary {
        let summary = motionWriter.statistics.summary
        if reset { motionWriter.resetStatistics() }
        return summary
    }
}
