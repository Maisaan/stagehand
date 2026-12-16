import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    /// Nil for a record another live Stagehand owns: this process may not take its window.
    public func recoveryPID(windowID: String) -> pid_t? {
        guard let record = recovery.journal.records[windowID] else { return nil }
        if record.ownerPID != ProcessInfo.processInfo.processIdentifier,
           let owner = NSRunningApplication(processIdentifier: record.ownerPID),
           ProcessLiveness.isLive(owner),
           record.isOwnedByProcess(pid: owner.resolvedProcessIdentifier,
                                   launchDate: ProcessLaunchDate.launchDate(for: owner)) {
            return nil
        }
        return record.pid
    }

    /// Restore exact windows left at ribbon or parking positions by an interrupted process.
    /// A failed AX read stays in the journal for the next attempt.
    public func recoverInterruptedSession() -> Bool {
        guard isAccessibilityTrusted else { return false }
        // Behind the lock screen every app's window list reads empty: nothing can be
        // found, and nothing is gone. Wait without counting an inventory (2026-10-26
        // 11:56Z: a relaunch while locked found all seven records "absent").
        guard NativeUserSessionReader.isActive() else {
            return recovery.interrupted.contains { recovery.journal.records[$0] != nil }
        }
        var foundInterruptedWindow = false
        for id in recovery.interrupted {
            guard let record = recovery.journal.records[id] else { continue }
            if let owner = NSRunningApplication(processIdentifier: record.ownerPID),
               ProcessLiveness.isLive(owner),
               record.isOwnedByProcess(pid: owner.resolvedProcessIdentifier,
                                       launchDate: ProcessLaunchDate.launchDate(for: owner)) {
                // Another live Stagehand owns the window, or this one is still
                // managing it. Once this process has stopped, its own leftovers
                // from a failed restoreAll are retried like any other record.
                let ownRecord = record.ownerPID == ProcessInfo.processInfo.processIdentifier
                guard ownRecord, !started else {
                    foundInterruptedWindow = true
                    continue
                }
            }
            guard let app = NSRunningApplication(processIdentifier: record.pid),
                  ProcessLiveness.isLive(app),
                  record.matchesProcess(bundleIdentifier: app.bundleIdentifier,
                                        pid: app.resolvedProcessIdentifier,
                                        launchDate: ProcessLaunchDate.launchDate(for: app)) else {
                try? recovery.journal.remove(windowID: record.windowID)
                continue
            }
            let element: AXUIElement
            switch recoveryElement(for: record) {
            case .found(let match):
                element = match
            case .unavailable:
                foundInterruptedWindow = true
                continue
            case .fullScreen:
                // macOS owns it, as when AXFullScreen reads true below. Waiting for a
                // second inventory blocked every Start until the app quit.
                forgetRecovery(windowID: record.windowID)
                continue
            case .onOtherSpace:
                // Unreachable from here, not gone: keep the record and do not count an
                // inventory, which a second Start would have taken as closed and deleted.
                recovery.missing.remove(id)
                foundInterruptedWindow = true
                continue
            case .absent:
                // Some apps publish their AX window list late after Stagehand launches.
                // Require a second complete inventory before treating a window as closed.
                if recovery.missing.insert(id).inserted {
                    foundInterruptedWindow = true
                } else {
                    try? recovery.journal.remove(windowID: id)
                }
                continue
            }
            recovery.missing.remove(id)
            foundInterruptedWindow = true
            guard let minimized = accessibility.attribute(element, kAXMinimizedAttribute) as? Bool else { continue }
            let fullscreen = accessibility.copyAttribute(element, "AXFullScreen")
            guard fullscreen.error != .cannotComplete else { continue }
            if fullscreen.value as? Bool == true {
                forgetRecovery(windowID: record.windowID)
                continue
            }
            if let current = accessibility.readFrame(element), sameBounds(current, record.frame) ||
                returnToRecordedFrame(element, windowID: id, frame: record.frame) {
                forgetRecovery(windowID: record.windowID)
            } else if minimized {
                // The Dock tile hides a parked position. Keep the record so the
                // frame is written once the window is shown again.
                recovery.deferred.insert(id)
            }
        }
        recovery.interrupted = recovery.interrupted.filter { recovery.journal.records[$0] != nil }
        recovery.deferred = recovery.deferred.filter { recovery.journal.records[$0] != nil }
        return foundInterruptedWindow
    }

    private func recoveryElement(for record: WindowRecoveryRecord) -> RecoverySearch {
        let appElement = AXUIElementCreateApplication(record.pid)
        guard let elements = accessibility.copyAttribute(appElement, kAXWindowsAttribute).value as? [AXUIElement] else {
            return .unavailable
        }
        return RecoverySearch.match(elements, numbers: elements.map { accessibility.windowNumber($0) },
                                    target: record.windowNumber, identityAvailable: RecoverySearch.identityAvailable,
                                    targetPlacement: {
                                        NativeSpaces.placement(of: NativeSpaces.spaces(windowNumber: record.windowNumber),
                                                               currentSpaces: NativeSpaces.currentSpaces())
                                    })
    }

    func pollDeferredRecovery() {
        guard isAccessibilityTrusted else { return }
        for id in recovery.deferred {
            guard let record = recovery.journal.records[id] else {
                recovery.deferred.remove(id)
                continue
            }
            guard let app = NSRunningApplication(processIdentifier: record.pid), ProcessLiveness.isLive(app),
                  record.matchesProcess(bundleIdentifier: app.bundleIdentifier,
                                        pid: app.resolvedProcessIdentifier,
                                        launchDate: ProcessLaunchDate.launchDate(for: app)) else {
                forgetRecovery(windowID: id)
                continue
            }
            // A window this process is managing again is the model's to place.
            if started, let tracked = windows[id], tracked.isAdmitted { continue }
            let element: AXUIElement
            if let tracked = windows[id] {
                element = tracked.element
            } else {
                switch recoveryElement(for: record) {
                case .found(let match): element = match
                case .absent, .fullScreen: forgetRecovery(windowID: id); continue
                case .unavailable, .onOtherSpace: continue
                }
            }
            guard accessibility.attribute(element, "AXFullScreen") as? Bool != true else {
                forgetRecovery(windowID: id)
                continue
            }
            if let current = accessibility.readFrame(element), sameBounds(current, record.frame) ||
                returnToRecordedFrame(element, windowID: id, frame: record.frame) {
                forgetRecovery(windowID: id)
                if focusDiagnosticsEnabled { windowSystemLogger.notice("Recovery deferred=\(id, privacy: .public) restored=true") }
            }
        }
    }

    /// A de-miniaturized window whose recovery was deferred goes back to its
    /// journaled frame before the model lays it out again.
    func completeDeferredRecovery(windowID id: String) {
        guard let tracked = windows[id] else { return }
        let deferred = recovery.deferred.compactMap { recovery.journal.records[$0] }.first {
            $0.windowID == id || $0.pid == tracked.record.pid && $0.windowNumber == tracked.windowNumber
        }
        guard let deferred else { return }
        if let current = accessibility.readFrame(tracked.element), sameBounds(current, deferred.frame) ||
            returnToRecordedFrame(tracked.element, windowID: deferred.windowID, frame: deferred.frame) {
            forgetRecovery(windowID: deferred.windowID)
            forgetRecovery(windowID: id)
        }
    }

    /// The window is back where it started, or macOS now owns it. Clear the record
    /// and any tracking left from this process so the next move captures afresh.
    private func forgetRecovery(windowID: String) {
        if focusDiagnosticsEnabled { windowSystemLogger.notice("Recovery forgotten=\(windowID, privacy: .public)") }
        try? recovery.journal.remove(windowID: windowID)
        recovery.interrupted.remove(windowID)
        recovery.deferred.remove(windowID)
        if windows[windowID] != nil {
            windows[windowID]?.originalFrame = nil
            windows[windowID]?.parking = WindowParking()
        }
    }

    /// Stops tracking a window that left the scan or became a child. A window
    /// Stagehand has moved is put back first; if its process is gone the record is
    /// useless, and if the write fails the record stays and the ID is reported as
    /// pending so a later pass can retry.
    func dropTrackedWindow(id: String) {
        if focusDiagnosticsEnabled { windowSystemLogger.notice("Tracking dropped=\(id, privacy: .public) record=\(self.recovery.journal.records[id] != nil, privacy: .public)") }
        defer { windows.removeValue(forKey: id) }
        guard let tracked = windows[id],
              tracked.parking.restoreFrame != nil || tracked.originalFrame != nil else { return }
        let processAlive = NSRunningApplication(processIdentifier: tracked.record.pid).map(ProcessLiveness.isLive) ?? false
        guard processAlive else {
            recovery.discard(windowID: id)
            return
        }
        if returnToOriginalFrame(windowID: id) == .failed, recovery.journal.records[id] != nil {
            recovery.interrupted.insert(id)
            if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan dropped=\(id, privacy: .public) restoreFailed=true recordKept=true") }
        }
    }

    @discardableResult
    public func captureOriginalFrame(windowID: String) -> Bool {
        if nativeWindows.contains(windowID: windowID) {
            nativeWindows.captureOriginalFrame(windowID: windowID)
            return true
        }
        guard let tracked = windows[windowID] else { return false }
        guard tracked.originalFrame == nil else { return true }
        // A record for this window already on disk predates the current position,
        // which may be a parking spot left by an earlier pass or a dropped tracking.
        // A window first tracked under a fallback key keeps that key in the journal.
        if let existing = recovery.journal.records[windowID] ?? tracked.windowNumber.flatMap({ number in
               recovery.journal.records.values.first { $0.pid == tracked.record.pid && $0.windowNumber == number }
           }),
           let app = NSRunningApplication(processIdentifier: tracked.record.pid),
           existing.matchesProcess(bundleIdentifier: app.bundleIdentifier, pid: app.resolvedProcessIdentifier,
                                   launchDate: ProcessLaunchDate.launchDate(for: app)),
           existing.windowNumber == tracked.windowNumber {
            // Restoring removes the record by the current key; one left under the old key
            // would later move the window back to this frame.
            if existing.windowID != windowID, let rekeyed = WindowRecoveryRecord.validated(
                windowID: windowID, bundleIdentifier: existing.bundleIdentifier, pid: existing.pid,
                windowNumber: tracked.windowNumber, launchDate: existing.launchDate,
                ownerPID: ProcessInfo.processInfo.processIdentifier,
                ownerLaunchDate: ProcessLaunchDate.launchDate(for: .current), frame: existing.frame
            ) {
                do {
                    try recovery.journal.save(rekeyed)
                    try recovery.journal.remove(windowID: existing.windowID)
                } catch {
                    windowSystemLogger.error("Window recovery rekey failed for \(windowID, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return false
                }
            }
            windows[windowID]?.originalFrame = existing.frame
            return true
        }
        guard let frame = accessibility.readFrame(tracked.element) else { return false }
        // Without an on-disk record a crash would leave the window wherever the
        // ribbon or parking put it. Refuse to move it at all in that case.
        guard let record = WindowRecoveryRecord.validated(
            windowID: windowID, bundleIdentifier: tracked.record.bundleIdentifier, pid: tracked.record.pid,
            windowNumber: tracked.windowNumber,
            launchDate: ProcessLaunchDate.launchDate(pid: tracked.record.pid),
            ownerPID: ProcessInfo.processInfo.processIdentifier,
            ownerLaunchDate: ProcessLaunchDate.launchDate(for: .current), frame: frame
        ) else {
            windowSystemLogger.error("Refused to manage window \(windowID, privacy: .public): no recovery record can be written")
            return false
        }
        do {
            try recovery.journal.save(record)
        } catch {
            windowSystemLogger.error("Window recovery save failed for \(windowID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
        if focusDiagnosticsEnabled { windowSystemLogger.notice("Recovery recorded=\(windowID, privacy: .public) frame=\(String(describing: frame), privacy: .public)") }
        windows[windowID]?.originalFrame = frame
        return true
    }

    /// Call on pause/quit, before releasing tracking, to return windows to their original positions.
    /// A window that cannot be put back keeps its journal record and is reported through
    /// `pendingRecoveryWindowIDs`, so the model can warn and a later pass can retry.
    public func restoreAll(retrying: Bool = true) {
        nativeWindows.restoreAll()
        var failed = Set<String>()
        for id in Array(windows.keys) where returnToOriginalFrame(windowID: id) == .failed {
            failed.insert(id)
        }
        // A busy app answers a later request; a bounded retry covers the common
        // case without holding pause or quit for long. An app that is not answering
        // is left to the recovery watch, which retries once it answers.
        for delay in WindowTuning.restoreRetryDelaysMilliseconds
        where retrying && failed.contains(where: { !isNotAnswering(windowID: $0) }) {
            MainThreadActivity.during("restoreAll wait") { Thread.sleep(forTimeInterval: Double(delay) / 1_000) }
            failed = failed.filter { returnToOriginalFrame(windowID: $0) == .failed }
        }
        for id in failed where recovery.journal.records[id] != nil {
            recovery.interrupted.insert(id)
        }
    }

    private func isNotAnswering(windowID: String) -> Bool {
        windows[windowID].map { responsiveness.isNotAnswering($0.record.pid) } ?? false
    }

    private enum RestoreOutcome {
        case restored
        /// Nothing to do now: the window is in native fullscreen, which hands it back
        /// to macOS. Its record stays for the next recovery pass without a warning.
        case deferred
        case failed
    }

    /// Unparks the window and writes the frame Stagehand found it at. On success the
    /// window no longer needs recovery, so its record is removed.
    private func returnToOriginalFrame(windowID id: String) -> RestoreOutcome {
        guard let tracked = windows[id] else { return .restored }
        guard tracked.parking.restoreFrame != nil || tracked.originalFrame != nil else { return .restored }
        guard NSRunningApplication(processIdentifier: tracked.record.pid).map(ProcessLiveness.isLive) == true else {
            forgetRecovery(windowID: id)
            return .restored
        }
        guard accessibility.attribute(tracked.element, "AXFullScreen") as? Bool != true else { return .deferred }
        if accessibility.attribute(tracked.element, kAXMinimizedAttribute) as? Bool == true {
            // restore() never reverses a user's minimize, but the frame can often be
            // written behind the Dock tile. Otherwise wait for de-miniaturization.
            guard let target = tracked.originalFrame ?? tracked.parking.restoreFrame else { return .restored }
            guard moveWithOwnedWindows(windowID: id, move: {
                returnToRecordedFrame(tracked.element, windowID: id, frame: target)
            }) else {
                if recovery.journal.records[id] != nil {
                    recovery.interrupted.insert(id)
                    recovery.deferred.insert(id)
                }
                return .deferred
            }
            forgetRecovery(windowID: id)
            return .restored
        }
        // Do not discard the original frame if unparking failed.
        // A later recovery attempt must still know where the window started.
        guard restore(windowID: id) else { return .failed }
        if let originalFrame = tracked.originalFrame {
            guard moveWithOwnedWindows(windowID: id, move: {
                returnToRecordedFrame(tracked.element, windowID: id, frame: originalFrame)
            }) else { return .failed }
            windows[id]?.originalFrame = nil
            try? recovery.journal.remove(windowID: id)
            if focusDiagnosticsEnabled { windowSystemLogger.notice("Recovery restored=\(id, privacy: .public) frame=\(String(describing: originalFrame), privacy: .public)") }
        }
        recovery.interrupted.remove(id)
        return .restored
    }

    /// An app may clamp an AX resize at the screen edge, so a frame it placed past the edge cannot be written back.
    func returnToRecordedFrame(_ element: AXUIElement, windowID: String, frame: CGRect) -> Bool {
        let result = accessibility.frameWriteResult(element, frame: frame)
        if result == .sizeChosenByApp {
            windowSystemLogger.notice("Recovery window=\(windowID, privacy: .public) sizeChosenByApp=true requested=\(String(describing: frame), privacy: .public) actual=\(String(describing: self.accessibility.readFrame(element)), privacy: .public)")
        }
        return result.returnsWindowToOrigin
    }
}
