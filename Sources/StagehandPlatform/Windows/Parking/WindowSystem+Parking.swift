import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    struct ParkCheck: Equatable {
        var at: TimeInterval
        var side: WindowParkingSide?
        var remnantWidth: CGFloat
        var displayGeneration: Int
        var bounds: CGRect?
    }

    /// How long a parked window verified at the side is trusted without reading it again,
    /// when no notification says it moved: a backstop for apps that move windows silently.
    nonisolated static let parkCheckLifetime: TimeInterval = 30

    /// Why a parking request must read the window, or nil when it can skip.
    /// Each layout made up to three parking rounds, and each read the minimized state and
    /// frame of every parked window and verified it again: ~45 main-thread round trips
    /// to other apps per switch (2026-10-26 launch trace). e31ae1f added the read because
    /// a parked window can come back onscreen; its move notification now says so.
    nonisolated static func parkCheckReason(isParked: Bool, observationComplete: Bool, check: ParkCheck?,
                                            bounds: CGRect?, side: WindowParkingSide?, remnantWidth: CGFloat,
                                            displayGeneration: Int, now: TimeInterval) -> String? {
        guard isParked else { return "notParked" }
        guard observationComplete else { return "observationIncomplete" }
        guard let check else { return "noCheck" }
        guard check.displayGeneration == displayGeneration else { return "displaysChanged" }
        guard check.bounds == bounds else { return "boundsChanged" }
        guard check.side == side else { return "sideChanged" }
        guard check.remnantWidth == remnantWidth else { return "widthChanged" }
        guard now - check.at < parkCheckLifetime else { return "expired" }
        return nil
    }

    /// For change_completed: parking requests, skips, and read reasons since the last call.
    public func takeParkingStatistics() -> [String: String] {
        defer {
            parkRequests = 0
            parkSkipped = 0
            parkReadReasons.removeAll()
        }
        return ["parkRequests": String(parkRequests), "parkSkipped": String(parkSkipped),
                "parkReadReasons": parkReadReasons.sorted { $0.key < $1.key }
                    .map { "\($0.key):\($0.value)" }.joined(separator: " ")]
    }

    /// A move, resize, or (de)minimize notification: the window may no longer be where
    /// parking last verified it. Matched by element identity, which needs no call to the
    /// app; failing that, every window of its app is checked again.
    func invalidateParkCheck(for element: AXUIElement) {
        if let id = windows.first(where: { CFEqual($0.value.element, element) })?.key {
            windows[id]?.parkCheck = nil
            return
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        for id in Array(windows.keys) where windows[id]?.record.pid == pid { windows[id]?.parkCheck = nil }
    }

    /// Whether parking read this window after the latest screen-parameters change.
    public func parkingReadSinceDisplayChange(windowID: String) -> Bool {
        windows[windowID]?.parkReadDisplayGeneration == displayGeneration
    }

    public func isParked(windowID: String) -> Bool {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.isParked(windowID: windowID) }
        return windows[windowID]?.parking.isParked == true
    }

    /// Parks just this window, preserving other windows belonging to the same app.
    /// A thin side remnant avoids macOS's fully-offscreen clamp without changing Y.
    /// Without `bounds`, it parks inside the visible frame of the display it overlaps most.
    @discardableResult
    public func park(windowID: String, bounds requestedBounds: CGRect? = nil, preferredSide: WindowParkingSide? = nil,
                     remnantWidth: CGFloat = WindowTuning.parkedRemnantWidth) -> Bool {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.park(windowID: windowID) }
        guard let tracked = windows[windowID] else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        parkRequests += 1
        guard let reason = Self.parkCheckReason(
            isParked: tracked.parking.isParked, observationComplete: tracked.observationComplete,
            check: tracked.parkCheck, bounds: requestedBounds, side: preferredSide, remnantWidth: remnantWidth,
            displayGeneration: displayGeneration, now: now) else {
            parkSkipped += 1
            return true
        }
        parkReadReasons[reason, default: 0] += 1
        windows[windowID]?.parkReadDisplayGeneration = displayGeneration
        motionWriter.settle(pid: tracked.record.pid)
        // AX can move a parked window back onscreen after our last frame read.
        // Check its physical position on every parking request.
        guard accessibility.attribute(tracked.element, kAXMinimizedAttribute) as? Bool != true else { return false }
        guard let currentFrame = accessibility.readFrame(tracked.element) else { return false }
        guard captureOriginalFrame(windowID: windowID) else { return false }
        let screens = NSScreen.screens
        guard let primaryTop = screens.first?.frame.maxY else { return false }
        let displays = screens.map { screen -> CGRect in
            CGRect(x: screen.frame.minX, y: primaryTop - screen.frame.maxY,
                   width: screen.frame.width, height: screen.frame.height)
        }
        let bounds: CGRect
        if let requestedBounds {
            bounds = requestedBounds
        } else {
            guard let screenIndex = displays.indices.max(by: {
                displays[$0].overlapArea(with: currentFrame) < displays[$1].overlapArea(with: currentFrame)
            }) else { return false }
            let visible = screens[screenIndex].visibleFrame
            bounds = CGRect(x: visible.minX, y: primaryTop - visible.maxY,
                            width: visible.width, height: visible.height)
        }
        var parking = tracked.parking
        let success = parking.park(frame: currentFrame, bounds: bounds, displays: displays,
                                   preferredSide: preferredSide, remnantWidth: remnantWidth,
                                   setPosition: { position in
            let accepted = self.moveWithOwnedWindows(windowID: windowID) {
                self.accessibility.writePosition(tracked.element, position: position)
            }
            if self.focusDiagnosticsEnabled { windowSystemLogger.notice("Parking write pid=\(tracked.record.pid, privacy: .public) requested=\(String(describing: position), privacy: .public) accepted=\(accepted, privacy: .public)") }
            return accepted
        },
                                   readFrame: { self.accessibility.readFrame(tracked.element) })
        windows[windowID]?.parking = parking
        windows[windowID]?.parkCheck = success
            ? ParkCheck(at: now, side: preferredSide, remnantWidth: remnantWidth,
                        displayGeneration: displayGeneration, bounds: requestedBounds) : nil
        if focusDiagnosticsEnabled {
            // A parked window was verified by the write's readback; read back only a refusal.
            let actual = success ? "verified" : String(describing: self.accessibility.readFrame(tracked.element))
            let minimized = success ? "false" : String(describing: self.accessibility.attribute(tracked.element, kAXMinimizedAttribute) as? Bool)
            windowSystemLogger.notice("Parking pid=\(tracked.record.pid, privacy: .public) success=\(success, privacy: .public) remnantWidth=\(remnantWidth, privacy: .public) actual=\(actual, privacy: .public) minimized=\(minimized, privacy: .public) restorePending=\(parking.restoreFrame != nil, privacy: .public)")
        }
        return success
    }

    /// Unparks without requesting app activation. Focus is a separate operation.
    @discardableResult
    public func restore(windowID: String) -> Bool {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.restore(windowID: windowID) }
        guard let tracked = windows[windowID] else { return false }
        guard tracked.parking.restoreFrame != nil else { return true }
        // A user-minimized window remains theirs; Stagehand never reverses that action.
        guard accessibility.attribute(tracked.element, kAXMinimizedAttribute) as? Bool != true else { return false }
        var parking = tracked.parking
        let success = parking.restore(setFrame: { requested in
            self.moveWithOwnedWindows(windowID: windowID) {
                self.accessibility.writeFrame(tracked.element, frame: requested, resizeFirst: false)
            }
        },
                                      readFrame: { self.accessibility.readFrame(tracked.element) })
        windows[windowID]?.parking = parking
        if focusDiagnosticsEnabled {
            let actual = success ? "verified" : String(describing: self.accessibility.readFrame(tracked.element))
            windowSystemLogger.notice("Parking restore pid=\(tracked.record.pid, privacy: .public) success=\(success, privacy: .public) actual=\(actual, privacy: .public) restorePending=\(parking.restoreFrame != nil, privacy: .public)")
        }
        return success
    }
}
