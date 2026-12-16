import AppKit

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
