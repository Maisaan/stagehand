import AppKit

/// Window recovery that has to wait for the user to come back. Accessibility reaches only
/// the current Space's windows: a pause or quit while the user is on another Space or the
/// lock screen cannot put windows back, and before this nothing tried again until Start
/// (2026-10-26 11:56Z: seven windows stayed parked at the screen edges).
extension StagehandModel {
    func armRecoveryWatch() {
        guard recoveryWatchTask == nil else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.didWakeNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.retryRecovery(trigger: name.rawValue) }
            }
            recoveryWatchTokens.append((workspace, token))
        }
        let distributed = DistributedNotificationCenter.default()
        let unlock = distributed.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"),
                                             object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.retryRecovery(trigger: "screenIsUnlocked") }
        }
        recoveryWatchTokens.append((distributed, unlock))
        recoveryWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.retryRecovery(trigger: "timer")
            }
        }
    }

    func disarmRecoveryWatch() {
        for (center, token) in recoveryWatchTokens { center.removeObserver(token) }
        recoveryWatchTokens.removeAll()
        recoveryWatchTask?.cancel()
        recoveryWatchTask = nil
    }

    func retryRecovery(trigger: String) {
        guard !isRunning else {
            disarmRecoveryWatch()
            return
        }
        let pendingBefore = windowSystem.pendingRecoveryWindowIDs.count
        _ = windowSystem.recoverInterruptedSession()
        let pendingAfter = windowSystem.pendingRecoveryWindowIDs.count
        if pendingAfter != pendingBefore || pendingAfter == 0 {
            diagnostics.record("recovery_retry", details: [
                "trigger": trigger, "pendingBefore": String(pendingBefore), "pendingAfter": String(pendingAfter)
            ])
        }
        finishRecoveryIfReady()
    }

    /// Once nothing is pending: stop watching, and start if launch was waiting for it.
    func finishRecoveryIfReady() {
        guard !windowSystem.hasPendingRecovery else { return }
        disarmRecoveryWatch()
        if warningAwaitsRecovery {
            warning = nil
        }
        guard startAfterRecovery, !isRunning, accessibilityGranted else { return }
        startAfterRecovery = false
        diagnostics.record("recovery_completed_start")
        start()
    }
}

