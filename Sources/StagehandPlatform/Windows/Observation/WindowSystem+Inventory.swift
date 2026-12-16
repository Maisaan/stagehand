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

    /// AX reports a new window before the window server shows it, so the scan that
    /// AXWindowCreated starts can reject it as not on this Desktop, and no notification
    /// says when it appears: a new Terminal window waited 155 ms and System Settings 891 ms
    /// for an unrelated scan (2026-11-21). Watch the window list until it shows up.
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
                let visible = await Self.onScreenWindowsOffMain(includingModalPanels: true)
                guard self.started else { return }
                let appeared = self.awaitedWindows.contains { awaited in
                    visible.contains { window in
                        window.pid == awaited.pid &&
                        (awaited.windowNumber.map { $0 == window.windowNumber } ?? self.sameBounds(window.frame, awaited.frame))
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

    /// Seconds until the next inventory poll after `unchangedPolls` polls in a row
    /// found nothing new: the base cadence, doubling up to the maximum.
    nonisolated static func inventoryPollSeconds(unchangedPolls: Int) -> Int {
        let base = WindowTuning.applicationInventoryPollSeconds
        let doubled = base << min(max(unchangedPolls, 0), 8)
        return min(max(doubled, base), WindowTuning.applicationInventoryMaxPollSeconds)
    }

    func startApplicationInventory() {
        applicationInventoryTask?.cancel()
        let initialVisibleWindows = Self.onScreenWindows()
        lastApplicationInventory = applicationInventory(
            eligible: eligibleApplications(from: NSWorkspace.shared.runningApplications,
                                           accessoryPIDs: Set(initialVisibleWindows.map(\.pid))),
            visibleWindows: initialVisibleWindows
        )
        applicationInventoryTask = Task { @MainActor [weak self] in
            var unchangedPolls = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(Self.inventoryPollSeconds(unchangedPolls: unchangedPolls))) }
                catch { return }
                guard let self, self.started, !Task.isCancelled else { return }
                // A skipped poll keeps the base cadence: a switch that just ended may
                // have been the moment a window appeared.
                if self.inventoryPaused || self.wantsInventory?() == false {
                    unchangedPolls = 0
                    continue
                }
                // The window list is read off the main thread; the rest is cheap.
                let visibleWindows = await Self.onScreenWindowsOffMain()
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

    typealias VisibleWindow = (pid: pid_t, windowNumber: CGWindowID, frame: CGRect, isModalPanel: Bool)

    /// Normal-level windows on the current Desktop. App-modal alerts sit at the
    /// modal panel level instead. A WindowServer round trip; see onScreenWindowsOffMain.
    nonisolated static func onScreenWindows(includingModalPanels: Bool = false) -> [VisibleWindow] {
        guard let info = MainThreadActivity.during("windowList", {
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        }) as? [[String: Any]] else { return [] }
        let modalPanelLevel = Int(CGWindowLevelForKey(.modalPanelWindow))
        return info.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? NSNumber,
                  let windowNumber = window[kCGWindowNumber as String] as? NSNumber,
                  let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0 || includingModalPanels && layer == modalPanelLevel,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return (pid.int32Value, windowNumber.uint32Value, frame, layer != 0)
        }
    }

    /// The window list read on the scan queue. On 2026-10-25, with WindowServer
    /// loaded, one main-thread read waited 9 s; the main thread's own window
    /// ordering then waited behind it, so the callers also avoid reading during
    /// a switch.
    static func onScreenWindowsOffMain(includingModalPanels: Bool = false) async -> [VisibleWindow] {
        await withCheckedContinuation { continuation in
            scanQueue.async { continuation.resume(returning: onScreenWindows(includingModalPanels: includingModalPanels)) }
        }
    }
}
