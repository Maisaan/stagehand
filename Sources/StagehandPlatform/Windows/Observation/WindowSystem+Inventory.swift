import AppKit
@preconcurrency import ApplicationServices

func canManageWindows(
    for activationPolicy: NSApplication.ActivationPolicy,
    hasVisibleOrTrackedWindow: Bool
) -> Bool {
    activationPolicy == .regular || activationPolicy == .accessory && hasVisibleOrTrackedWindow
}

extension WindowSystem {
    struct VisibleWindowIdentity: Hashable {
        let pid: pid_t
        let windowNumber: CGWindowID
    }

    struct ApplicationInventory: Equatable {
        let applicationPIDs: Set<pid_t>
        let visibleWindows: Set<VisibleWindowIdentity>
    }

    struct AwaitedWindow {
        let pid: pid_t
        let windowNumber: CGWindowID?
        let frame: CGRect
        let deadline: ContinuousClock.Instant
    }

    func awaitVisibility(of awaited: [AwaitedWindow]) {
        awaitedWindows = awaited
        guard !awaited.isEmpty, visibilityWatch == nil else { return }
        visibilityWatch = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.visibilityWatch = nil } }
            while true {
                do { try await Task.sleep(for: WindowTuning.createdWindowVisibilityPoll) }
                catch { return }
                guard let self, self.started else { return }
                self.awaitedWindows.removeAll { $0.deadline < .now }
                guard !self.awaitedWindows.isEmpty else { return }
                let visible = await VisibleWindowList.readOffMain(includingModalPanels: true)
                guard self.started else { return }
                let appeared = self.awaitedWindows.contains { awaited in
                    visible.contains { window in
                        window.pid == awaited.pid &&
                        (awaited.windowNumber.map { $0 == window.windowNumber } ?? FrameTolerance.sameBounds(window.frame, awaited.frame))
                    }
                }
                if appeared {
                    self.awaitedWindows.removeAll()
                    if let created = self.onWindowCreated { created() } else { self.onChange?() }
                    return
                }
            }
        }
    }

    nonisolated static func inventoryPollSeconds(unchangedPolls: Int) -> Int {
        let base = WindowTuning.applicationInventoryPollSeconds
        let doubled = base << min(max(unchangedPolls, 0), 8)
        return min(max(doubled, base), WindowTuning.applicationInventoryMaxPollSeconds)
    }

    func startApplicationInventory(initialEligible: [NSRunningApplication]? = nil,
                                   initialVisibleWindows: [VisibleWindow]? = nil) {
        applicationInventoryTask?.cancel()
        let visibleWindows = initialVisibleWindows ?? VisibleWindowList.read()
        let eligible = initialEligible ?? eligibleApplications(
            from: NSWorkspace.shared.runningApplications,
            accessoryPIDs: Set(visibleWindows.map(\.pid))
        )
        lastApplicationInventory = applicationInventory(eligible: eligible, visibleWindows: visibleWindows)
        applicationInventoryTask = Task { @MainActor [weak self] in
            var unchangedPolls = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(Self.inventoryPollSeconds(unchangedPolls: unchangedPolls))) }
                catch { return }
                guard let self, self.started, !Task.isCancelled else { return }
                if self.inventoryPaused || self.wantsInventory?() == false {
                    unchangedPolls = 0
                    continue
                }
                let visibleWindows = await VisibleWindowList.readOffMain()
                guard self.started, !Task.isCancelled else { return }
                let eligible = self.eligibleApplications(from: NSWorkspace.shared.runningApplications,
                                                         accessoryPIDs: Set(visibleWindows.map(\.pid)))
                var scheduled = false
                for app in eligible where self.observers[app.resolvedProcessIdentifier] == nil {
                    scheduled = self.scheduleDiscovery(for: app) || scheduled
                }
                let inventory = self.applicationInventory(eligible: eligible, visibleWindows: visibleWindows)
                let changed = inventory != self.lastApplicationInventory
                self.lastApplicationInventory = inventory
                unchangedPolls = scheduled || changed ? 0 : unchangedPolls + 1
                if scheduled || changed { self.onChange?() }
            }
        }
    }

    private func applicationInventory(
        eligible: [NSRunningApplication],
        visibleWindows: [VisibleWindow]
    ) -> ApplicationInventory {
        ApplicationInventory(
            applicationPIDs: Set(eligible.map(\.resolvedProcessIdentifier)),
            visibleWindows: Set(visibleWindows.map {
                VisibleWindowIdentity(pid: $0.pid, windowNumber: $0.windowNumber)
            })
        )
    }

    @discardableResult
    func scheduleDiscovery(for app: NSRunningApplication) -> Bool {
        let pid = app.resolvedProcessIdentifier
        guard ProcessLiveness.isLive(app), pid != ProcessInfo.processInfo.processIdentifier,
              !windows.values.contains(where: { $0.record.pid == pid && $0.isAdmitted }) else { return false }
        return launchDiscovery.schedule(pid: pid) { [weak self] in
            guard let self, self.started,
                  let runningApp = NSRunningApplication(processIdentifier: pid), ProcessLiveness.isLive(runningApp),
                  !self.windows.values.contains(where: { $0.record.pid == pid && $0.isAdmitted }) else {
                return false
            }
            self.onChange?()
            return true
        }
    }

    func eligibleApplications(
        from applications: [NSRunningApplication],
        accessoryPIDs: Set<pid_t>
    ) -> [NSRunningApplication] {
        applications.filter { app in
            let pid = app.resolvedProcessIdentifier
            return pid > 0 && pid != ProcessInfo.processInfo.processIdentifier &&
            managedBundleIdentifiers.map { allowed in app.bundleIdentifier.map(allowed.contains) ?? false } ?? true &&
            canManageWindows(
                for: app.activationPolicy,
                hasVisibleOrTrackedWindow: accessoryPIDs.contains(pid)
            ) && ProcessLiveness.isLive(app)
        }
    }
}
