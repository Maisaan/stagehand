import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    public func recoveryPID(windowID: String) -> pid_t? {
        guard let record = recovery.journal.records[windowID] else { return nil }
        if record.ownerPID != ProcessInfo.processInfo.processIdentifier, Self.ownerIsLive(record) {
            return nil
        }
        return record.pid
    }

    public func recoverInterruptedSession() -> Bool {
        guard isAccessibilityTrusted else { return false }
        guard NativeUserSessionReader.isActive() else {
            return recovery.interrupted.contains { recovery.journal.records[$0] != nil }
        }
        var foundInterruptedWindow = false
        var deferredRemovals = Set<String>()
        for id in recovery.interrupted {
            if recoverInterruptedWindow(id, deferringJournalRemovalInto: &deferredRemovals) {
                foundInterruptedWindow = true
            }
        }
        if !deferredRemovals.isEmpty { try? recovery.journal.remove(windowIDs: deferredRemovals) }
        recovery.interrupted = recovery.interrupted.filter { recovery.journal.records[$0] != nil }
        recovery.deferred = recovery.deferred.filter { recovery.journal.records[$0] != nil }
        return foundInterruptedWindow
    }

    private func recoverInterruptedWindow(_ id: String,
                                          deferringJournalRemovalInto deferredRemovals: inout Set<String>) -> Bool {
        guard let record = recovery.journal.records[id] else { return false }
        if Self.ownerIsLive(record) {
            let ownRecord = record.ownerPID == ProcessInfo.processInfo.processIdentifier
            guard ownRecord, !started else { return true }
        }
        guard Self.applicationIsLive(record) else {
            deferredRemovals.insert(record.windowID)
            return false
        }
        let element: AXUIElement
        switch recoveryElement(for: record) {
        case .found(let match):
            element = match
        case .unavailable:
            return true
        case .fullScreen:
            forgetRecovery(windowID: record.windowID, deferringJournalRemovalInto: &deferredRemovals)
            return false
        case .onOtherSpace:
            recovery.missing.remove(id)
            return true
        case .absent:
            if recovery.missing.insert(id).inserted { return true }
            deferredRemovals.insert(id)
            return false
        }
        recovery.missing.remove(id)
        guard let minimized = accessibility.attribute(element, kAXMinimizedAttribute) as? Bool else { return true }
        let fullscreen = accessibility.copyAttribute(element, "AXFullScreen")
        guard fullscreen.error != .cannotComplete else { return true }
        if fullscreen.value as? Bool == true {
            forgetRecovery(windowID: record.windowID, deferringJournalRemovalInto: &deferredRemovals)
            return true
        }
        if isAtOrReturnedTo(record.frame, element, windowID: id) {
            forgetRecovery(windowID: record.windowID, deferringJournalRemovalInto: &deferredRemovals)
        } else if minimized {
            recovery.deferred.insert(id)
        }
        return true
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
            guard Self.applicationIsLive(record) else {
                forgetRecovery(windowID: id)
                continue
            }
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
            if isAtOrReturnedTo(record.frame, element, windowID: id) {
                forgetRecovery(windowID: id)
                if focusDiagnosticsEnabled { windowSystemLogger.notice("Recovery deferred=\(id, privacy: .public) restored=true") }
            }
        }
    }

    func completeDeferredRecovery(windowID id: String) {
        guard let tracked = windows[id] else { return }
        let deferred = recovery.deferred.compactMap { recovery.journal.records[$0] }.first {
            $0.windowID == id || $0.pid == tracked.record.pid && $0.windowNumber == tracked.windowNumber
        }
        guard let deferred else { return }
        if isAtOrReturnedTo(deferred.frame, tracked.element, windowID: deferred.windowID) {
            forgetRecovery(windowID: deferred.windowID)
            forgetRecovery(windowID: id)
        }
    }

    private func forgetRecovery(windowID: String, deferringJournalRemovalInto deferredRemovals: inout Set<String>) {
        if focusDiagnosticsEnabled { windowSystemLogger.notice("Recovery forgotten=\(windowID, privacy: .public)") }
        deferredRemovals.insert(windowID)
        clearRecoveryState(windowID: windowID)
    }

    private func forgetRecovery(windowID: String) {
        if focusDiagnosticsEnabled { windowSystemLogger.notice("Recovery forgotten=\(windowID, privacy: .public)") }
        try? recovery.journal.remove(windowID: windowID)
        clearRecoveryState(windowID: windowID)
    }

    private func clearRecoveryState(windowID: String) {
        recovery.interrupted.remove(windowID)
        recovery.deferred.remove(windowID)
        if windows[windowID] != nil {
            windows[windowID]?.originalFrame = nil
            windows[windowID]?.parking = WindowParking()
        }
    }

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
    public func captureOriginalFrame(windowID: String, currentFrame: CGRect? = nil) -> Bool {
        if nativeWindows.contains(windowID: windowID) {
            nativeWindows.captureOriginalFrame(windowID: windowID)
            return true
        }
        guard let tracked = windows[windowID] else { return false }
        guard tracked.originalFrame == nil else { return true }
        if let existing = recovery.journal.records[windowID] ?? tracked.windowNumber.flatMap({ number in
               recovery.journal.records.values.first { $0.pid == tracked.record.pid && $0.windowNumber == number }
           }),
           let app = NSRunningApplication(processIdentifier: tracked.record.pid),
           existing.matchesProcess(bundleIdentifier: app.bundleIdentifier, pid: app.resolvedProcessIdentifier,
                                   launchDate: ProcessLaunchDate.launchDate(for: app)),
           existing.windowNumber == tracked.windowNumber {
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
        guard let frame = currentFrame ?? accessibility.readFrame(tracked.element) else { return false }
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
            try recovery.journal.replace(record)
        } catch {
            windowSystemLogger.error("Window recovery save failed for \(windowID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
        if focusDiagnosticsEnabled { windowSystemLogger.notice("Recovery recorded=\(windowID, privacy: .public) frame=\(String(describing: frame), privacy: .public)") }
        windows[windowID]?.originalFrame = frame
        return true
    }

    public func restoreAll(retrying: Bool = true) {
        nativeWindows.restoreAll()
        var deferredRemovals = Set<String>()
        defer {
            if !deferredRemovals.isEmpty { try? recovery.journal.remove(windowIDs: deferredRemovals) }
        }
        var failed = Set<String>()
        for id in Array(windows.keys)
        where returnToOriginalFrame(windowID: id, deferringJournalRemovalInto: &deferredRemovals) == .failed {
            failed.insert(id)
        }
        for delay in WindowTuning.restoreRetryDelaysMilliseconds
        where retrying && failed.contains(where: { !isNotAnswering(windowID: $0) }) {
            MainThreadActivity.during("restoreAll wait") { Thread.sleep(forTimeInterval: Double(delay) / 1_000) }
            failed = failed.filter {
                returnToOriginalFrame(windowID: $0, deferringJournalRemovalInto: &deferredRemovals) == .failed
            }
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
        case deferred
        case failed
    }

    private func returnToOriginalFrame(windowID id: String) -> RestoreOutcome {
        var removals = Set<String>()
        let outcome = returnToOriginalFrame(windowID: id, deferringJournalRemovalInto: &removals)
        if !removals.isEmpty { try? recovery.journal.remove(windowIDs: removals) }
        return outcome
    }

    private func returnToOriginalFrame(windowID id: String,
                                       deferringJournalRemovalInto deferredRemovals: inout Set<String>) -> RestoreOutcome {
        guard let tracked = windows[id] else { return .restored }
        guard tracked.parking.restoreFrame != nil || tracked.originalFrame != nil else { return .restored }
        guard NSRunningApplication(processIdentifier: tracked.record.pid).map(ProcessLiveness.isLive) == true else {
            forgetRecovery(windowID: id, deferringJournalRemovalInto: &deferredRemovals)
            return .restored
        }
        guard accessibility.attribute(tracked.element, "AXFullScreen") as? Bool != true else { return .deferred }
        if accessibility.attribute(tracked.element, kAXMinimizedAttribute) as? Bool == true {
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
            forgetRecovery(windowID: id, deferringJournalRemovalInto: &deferredRemovals)
            return .restored
        }
        guard restore(windowID: id) else { return .failed }
        if let originalFrame = tracked.originalFrame {
            guard moveWithOwnedWindows(windowID: id, move: {
                returnToRecordedFrame(tracked.element, windowID: id, frame: originalFrame)
            }) else { return .failed }
            windows[id]?.originalFrame = nil
            deferredRemovals.insert(id)
            if focusDiagnosticsEnabled { windowSystemLogger.notice("Recovery restored=\(id, privacy: .public) frame=\(String(describing: originalFrame), privacy: .public)") }
        }
        recovery.interrupted.remove(id)
        return .restored
    }

    private static func ownerIsLive(_ record: WindowRecoveryRecord) -> Bool {
        guard let owner = NSRunningApplication(processIdentifier: record.ownerPID), ProcessLiveness.isLive(owner) else {
            return false
        }
        return record.isOwnedByProcess(pid: owner.resolvedProcessIdentifier,
                                       launchDate: ProcessLaunchDate.launchDate(for: owner))
    }

    private static func applicationIsLive(_ record: WindowRecoveryRecord) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: record.pid), ProcessLiveness.isLive(app) else {
            return false
        }
        return record.matchesProcess(bundleIdentifier: app.bundleIdentifier,
                                     pid: app.resolvedProcessIdentifier,
                                     launchDate: ProcessLaunchDate.launchDate(for: app))
    }

    private func isAtOrReturnedTo(_ frame: CGRect, _ element: AXUIElement, windowID: String) -> Bool {
        guard let current = accessibility.readFrame(element) else { return false }
        return FrameTolerance.sameBounds(current, frame) || returnToRecordedFrame(element, windowID: windowID, frame: frame)
    }

    func returnToRecordedFrame(_ element: AXUIElement, windowID: String, frame: CGRect) -> Bool {
        let result = accessibility.frameWriteResult(element, frame: frame)
        if result == .sizeChosenByApp {
            windowSystemLogger.notice("Recovery window=\(windowID, privacy: .public) sizeChosenByApp=true requested=\(String(describing: frame), privacy: .public) actual=\(String(describing: self.accessibility.readFrame(element)), privacy: .public)")
        }
        return result.returnsWindowToOrigin
    }
}
