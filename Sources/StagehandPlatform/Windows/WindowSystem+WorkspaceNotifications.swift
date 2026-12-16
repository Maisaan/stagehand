import AppKit

extension WindowSystem {
    func observeApplicationNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                    .map(\.resolvedProcessIdentifier).flatMap { $0 > 0 ? $0 : nil }
                MainActor.assumeIsolated {
                    guard let self, self.started else { return }
                    self.handleApplicationNotification(name, pid: pid)
                }
            })
        }
    }

    private func handleApplicationNotification(_ name: Notification.Name, pid: pid_t?) {
        if focusDiagnosticsEnabled {
            windowSystemLogger.notice("Discovery t=\(ProcessInfo.processInfo.systemUptime, privacy: .public) workspace=\(name.rawValue, privacy: .public) pid=\(pid.map(String.init) ?? "nil", privacy: .public)")
        }
        if name == NSWorkspace.didActivateApplicationNotification {
            reportCurrentFocus()
            if let pid, pid != ProcessInfo.processInfo.processIdentifier,
               let app = NSRunningApplication(processIdentifier: pid),
               CompanionPanelPlacer.isSystemAgent(app), !windows.values.contains(where: { $0.record.pid == pid }) {
                onAccessoryActivation?(pid)
            }
        }
        if name == NSWorkspace.didTerminateApplicationNotification {
            // Without the process there is nothing to drop; pid 0 would
            // otherwise flow into removeObserver and the journal.
            guard let pid else { return }
            applicationTerminated(pid: pid)
        }
        if name == NSWorkspace.didLaunchApplicationNotification || name == NSWorkspace.didActivateApplicationNotification,
           let pid, let app = NSRunningApplication(processIdentifier: pid) {
            scheduleDiscovery(for: app)
        }
        onChange?()
    }

    func observeSessionAndDisplayNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.started else { return }
                self.onNativeDesktopChange?()
            }
        })
        for name in [NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.started else { return }
                    self.inventoryPaused = name == NSWorkspace.sessionDidResignActiveNotification
                    self.onNativeDesktopChange?()
                }
            })
        }
        workspaceTokens.append(center.addObserver(forName: NSWorkspace.screensDidSleepNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.started else { return }
                self.inventoryPaused = true
            }
        })
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.started else { return }
                    self.inventoryPaused = false
                    self.onNativeDesktopChange?()
                    self.onChange?()
                }
            })
        }
        applicationTokens.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.displayGeneration &+= 1
                guard self.started else { return }
                self.onScreenParametersChange?()
            }
        })
    }
}
