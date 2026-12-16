import AppKit
import ServiceManagement
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func startAccessibilityMonitor() {
        accessibilityMonitorTask?.cancel()
        accessibilityMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do { try await Task.sleep(for: self.accessibilityPollInterval) } catch { return }
                guard !Task.isCancelled else { return }
                self.checkAccessibility()
            }
        }
    }

    /// One poll. A revocation while running pauses; a grant after a revocation
    /// restores windows the pause could not move back.
    func checkAccessibility() {
        let trusted = windowSystem.isAccessibilityTrusted
        guard trusted != accessibilityGranted else { return }
        if trusted {
            accessibilityGranted = true
            diagnostics.record("accessibility_granted", details: ["running": String(isRunning)])
            if !isRunning, recoverInterruptedSession() == false {
                warning = nil
            }
            updateInputStatus()
            onStateChange?()
        } else {
            accessibilityRevoked()
        }
    }

    func accessibilityRevoked() {
        let wasRunning = isRunning
        diagnostics.record("accessibility_revoked", details: workspaceDetails())
        // Pausing restores frames; without the permission the AX writes fail,
        // the recovery journal keeps the original frames, and the next grant
        // replays them.
        if isRunning { stop(reason: "accessibility_revoked", automatic: false) }
        accessibilityGranted = false
        updateInputStatus()
        if wasRunning {
            warning = windowSystem.hasPendingRecovery
                ? Self.accessibilityRevokedPendingWarning
                : Self.accessibilityRevokedWarning
        }
        onStateChange?()
    }

    func refreshPermissions() {
        let trusted = windowSystem.isAccessibilityTrusted
        if isRunning, !trusted {
            accessibilityRevoked()
            return
        }
        accessibilityGranted = trusted
        if isRunning, !isSuspended { focusGate.start() }
        updateInputStatus()
    }

    func refreshLaunchAtLogin() {
        switch SMAppService.mainApp.status {
        case .enabled:
            launchAtLoginEnabled = true
            launchAtLoginRequiresApproval = false
        case .requiresApproval:
            launchAtLoginEnabled = false
            launchAtLoginRequiresApproval = true
        case .notRegistered, .notFound:
            launchAtLoginEnabled = false
            launchAtLoginRequiresApproval = false
        @unknown default:
            launchAtLoginEnabled = false
            launchAtLoginRequiresApproval = false
        }
    }

    func setLaunchAtLoginEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        defer { refreshLaunchAtLogin() }

        if enabled {
            switch service.status {
            case .enabled:
                return
            case .requiresApproval:
                SMAppService.openSystemSettingsLoginItems()
            case .notRegistered, .notFound:
                try service.register()
            @unknown default:
                try service.register()
            }
        } else if service.status != .notRegistered {
            try service.unregister()
        }
    }

    func requestAccessibility() {
        windowSystem.requestAccessibilityPermission()
        refreshPermissions()
    }

    func updateInputStatus() {
        var issues = input.issues
        if isRunning && !isSuspended && !focusGate.isAvailable {
            issues.append(focusGate.isSecureInputEnabled
                          ? "Secure Input is on, so Stagehand can't protect typing while switching windows."
                          : "Typing protection is unavailable. Re-enable Accessibility for Stagehand, then retry.")
        }
        if gesturesEnabled || shortcutSwipesEnabled {
            issues.append(contentsOf: InputController.nativeGestureConflicts())
        }
        var seen = Set<String>()
        inputIssues = issues.filter { seen.insert($0).inserted }
    }
}
