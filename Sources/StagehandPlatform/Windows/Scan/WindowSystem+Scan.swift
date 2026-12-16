import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    public func scanWindows() -> [WindowRecord] {
        guard isAccessibilityTrusted else {
            return withManagedNativeWindows(windows.values.filter(\.isAdmitted).map(\.record))
        }
        let plan = beginScan(visibleWindows: VisibleWindowList.read(includingModalPanels: true))
        return applyScan(plan, reads: plan.reads.readAll())
    }

    /// Reads Accessibility data on a background queue, then applies it on the main
    /// actor. Returns nil when windows changed availability or another scan ran
    /// during the read; callers should scan again later.
    public func scanWindowsOffMain() async -> [WindowRecord]? {
        guard isAccessibilityTrusted else { return scanWindows() }
        let visibleWindows = await VisibleWindowList.readOffMain(includingModalPanels: true)
        guard started else { return nil }
        let plan = beginScan(visibleWindows: visibleWindows)
        let generation = trackedStateGeneration
        let reads = await WindowQueues.result(on: WindowQueues.scan) { plan.reads.readAll() }
        guard started, generation == trackedStateGeneration else { return nil }
        return applyScan(plan, reads: reads)
    }

    private struct ScanPlan: @unchecked Sendable {
        let apps: [NSRunningApplication]
        let livePIDs: Set<pid_t>
        let visibleWindows: [VisibleWindow]
        let reads: ApplicationWindowReader
    }

    /// `visibleWindows` is the window list including modal panels, which count only
    /// toward a standalone dialog's admission.
    private func beginScan(visibleWindows: [VisibleWindow]) -> ScanPlan {
        let runningApps = MainThreadActivity.during("runningApplications") { NSWorkspace.shared.runningApplications }
        let accessoryPIDs = Set(visibleWindows.filter { !$0.isModalPanel }.map(\.pid))
            .union(windows.values.map(\.record.pid))
        let apps = eligibleApplications(from: runningApps, accessoryPIDs: accessoryPIDs)
        let livePIDs = Set(apps.map(\.resolvedProcessIdentifier))
        for pid in Array(observers.keys) where !livePIDs.contains(pid) {
            removeObserver(pid: pid)
        }
        if focusDiagnosticsEnabled {
            windowSystemLogger.notice("Scan t=\(ProcessInfo.processInfo.systemUptime, privacy: .public) runningApps=\(runningApps.count, privacy: .public) eligibleApps=\(apps.count, privacy: .public) cgVisibleWindows=\(visibleWindows.count, privacy: .public)")
        }
        if started {
            for app in apps {
                observeApplication(AXUIElementCreateApplication(app.resolvedProcessIdentifier), pid: app.resolvedProcessIdentifier)
            }
        }
        return ScanPlan(apps: apps, livePIDs: livePIDs, visibleWindows: visibleWindows,
                        reads: ApplicationWindowReader(pids: apps.map(\.resolvedProcessIdentifier),
                                                     identities: identityMatcher()))
    }

    private struct ScanOutcome {
        var seen = Set<String>()
        var records: [WindowRecord] = []
        var ownedWindows: [OwnedWindow] = []
        var awaited: [AwaitedWindow] = []
    }

    private struct ScanApplication {
        let app: NSRunningApplication
        let pid: pid_t
        let candidates: [ApplicationWindowRead.Candidate]
        let hasStandardWindow: Bool
        let visibleWindows: [VisibleWindow]
    }

    private func applyScan(_ plan: ScanPlan, reads: [pid_t: ApplicationWindowRead]) -> [WindowRecord] {
        trackedStateGeneration &+= 1
        reportedMissingMetadata = reportedMissingMetadata.filter { plan.livePIDs.contains($0.key) }
        var outcome = ScanOutcome()
        defer { awaitVisibility(of: outcome.awaited) }
        for app in plan.apps {
            let appPID = app.resolvedProcessIdentifier
            guard let read = reads[appPID] else { continue }
            if focusDiagnosticsEnabled {
                windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) AXWindowsStatus=\(read.windowsStatus.rawValue, privacy: .public) count=\(read.candidates?.count ?? -1, privacy: .public)")
            }
            guard let candidates = read.candidates else {
                keepBusyApplication(pid: appPID, in: &outcome)
                continue
            }
            let scanned = ScanApplication(
                app: app, pid: appPID, candidates: candidates,
                hasStandardWindow: candidates.contains {
                    $0.metadata.subrole == kAXStandardWindowSubrole && $0.metadata.minimized != true
                },
                visibleWindows: plan.visibleWindows)
            reportMissingMetadata(of: candidates, pid: appPID)
            for candidate in candidates where !candidate.isChild {
                applyCandidate(candidate, of: scanned, into: &outcome)
            }
            linkChildWindows(of: candidates, pid: appPID, into: &outcome)
        }
        self.ownedWindows = outcome.ownedWindows
        expireUnseenWindows(livePIDs: plan.livePIDs, into: &outcome)
        if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan admittedExternal=\(outcome.records.count, privacy: .public) registeredNative=\(self.nativeWindows.records.count, privacy: .public)") }
        return withManagedNativeWindows(outcome.records)
    }

    /// Stagehand's own windows join only when management is not restricted to named apps.
    private func withManagedNativeWindows(_ external: [WindowRecord]) -> [WindowRecord] {
        external + (managedBundleIdentifiers == nil ? nativeWindows.records : [])
    }

    /// A temporarily busy application must not lose its space memberships.
    private func keepBusyApplication(pid appPID: pid_t, in outcome: inout ScanOutcome) {
        for tracked in windows.values where tracked.record.pid == appPID {
            outcome.seen.insert(tracked.record.id)
            if tracked.isAdmitted { outcome.records.append(tracked.record) }
        }
        outcome.ownedWindows.append(contentsOf: ownedWindows.filter { AccessibilityValues.pid(of: $0.element) == appPID })
    }

    private func reportMissingMetadata(of candidates: [ApplicationWindowRead.Candidate], pid appPID: pid_t) {
        let missingMetadata = Set(candidates.filter { !$0.isChild }.compactMap { candidate -> String? in
            guard let missing = candidate.metadata.missing else { return nil }
            return "window=\(candidate.windowNumber.map(String.init) ?? "nil") missing: \(missing)"
        })
        if focusDiagnosticsEnabled {
            for description in missingMetadata.subtracting(reportedMissingMetadata[appPID] ?? []) {
                windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=missingMetadata \(description, privacy: .public)")
            }
        }
        reportedMissingMetadata[appPID] = missingMetadata
    }

    private func existingWindowID(of candidate: ApplicationWindowRead.Candidate, pid appPID: pid_t) -> String? {
        let element = candidate.element
        let identityMatch = windows.first {
            guard $0.value.record.pid == appPID else { return false }
            if let candidateNumber = candidate.windowNumber,
               let trackedNumber = $0.value.windowNumber {
                return candidateNumber == trackedNumber
            }
            return CFEqual($0.value.element, element)
        }?.key
        let geometryMatches = candidate.metadata.frame.map { frame in
            windows.filter {
                $0.value.record.pid == appPID &&
                (candidate.windowNumber == nil || $0.value.windowNumber == nil) &&
                FrameTolerance.sameBounds($0.value.record.frame, frame)
            }.map(\.key)
        } ?? []
        return identityMatch ?? (geometryMatches.count == 1 ? geometryMatches[0] : nil)
    }

    private func applyCandidate(_ candidate: ApplicationWindowRead.Candidate, of scanned: ScanApplication,
                                into outcome: inout ScanOutcome) {
        let appPID = scanned.pid
        let existingID = existingWindowID(of: candidate, pid: appPID)
        let existing = existingID.flatMap { windows[$0] }
        // Presence in AXWindows means the window still exists, even if an
        // individual attribute temporarily times out. Keep restoration data.
        if let existingID { outcome.seen.insert(existingID) }
        guard let subrole = candidate.metadata.subrole,
              let currentFrame = candidate.metadata.frame,
              let minimized = candidate.metadata.minimized else {
            // Reported above, once per change, with the window number and errors.
            if let existing, existing.isAdmitted { outcome.records.append(existing.record) }
            return
        }
        let fullscreen = candidate.metadata.fullscreen
        if fullscreen.error == .cannotComplete {
            if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=fullscreenReadTimeout") }
            if let existing, existing.isAdmitted { outcome.records.append(existing.record) }
            return
        }
        // Only Dock apps qualify, so agent prompts such as Gatekeeper's stay floating.
        // An admitted standalone dialog stays when its app later opens a standard window.
        let standaloneDialog = candidate.isUnattachedDialog && scanned.app.activationPolicy == .regular &&
            (!scanned.hasStandardWindow || existing?.isAdmitted == true)
        guard subrole == kAXStandardWindowSubrole || (candidate.hostsTrackedChild && existing?.isAdmitted == true) ||
                standaloneDialog,
              currentFrame.width > 1, currentFrame.height > 1 else {
            if focusDiagnosticsEnabled {
                windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=nonstandardOrInvalidFrame window=\(candidate.windowNumber.map(String.init) ?? "nil", privacy: .public) subrole=\(subrole, privacy: .public) modal=\(candidate.metadata.modal, privacy: .public) frame=\(String(describing: currentFrame), privacy: .public) tracked=\(existingID ?? "nil", privacy: .public)")
            }
            return
        }
        guard fullscreen.value as? Bool != true else {
            if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) unavailable=fullscreen") }
            return
        }
        guard !minimized else {
            if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) unavailable=minimized") }
            return
        }
        if existing?.isAdmitted != true {
            guard admitsOnDesktop(candidate, of: scanned, frame: currentFrame, subrole: subrole,
                                  standaloneDialog: standaloneDialog, into: &outcome) else { return }
        }
        guard let movable = candidate.movable, movable.status == .success else {
            if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=positionSettableReadFailed") }
            if let existing, existing.isAdmitted { outcome.records.append(existing.record) }
            return
        }
        guard movable.value else {
            if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=notMovable") }
            return
        }
        let id = trackingID(of: candidate, existingID: existingID, pid: appPID)
        let resizable = candidate.resizable
        let record = WindowRecord(
            id: id,
            appName: scanned.app.localizedName ?? "Unknown app",
            title: candidate.metadata.title ?? existing?.record.title ?? "",
            bundleIdentifier: scanned.app.bundleIdentifier ?? "",
            pid: appPID,
            frame: windows[id]?.logicalFrame ?? currentFrame,
            isResizable: resizable?.status == .success ? resizable?.value == true
                : existing?.record.isResizable ?? false
        )
        track(candidate, id: id, record: record, pid: appPID)
        outcome.seen.insert(id)
        outcome.records.append(record)
    }

    private func admitsOnDesktop(_ candidate: ApplicationWindowRead.Candidate, of scanned: ScanApplication,
                                 frame currentFrame: CGRect, subrole: String, standaloneDialog: Bool,
                                 into outcome: inout ScanOutcome) -> Bool {
        let appPID = scanned.pid
        // PID and bounds remain available without Screen Recording access.
        // Reject ambiguous geometry rather than accidentally admitting a
        // same-sized window belonging to another native macOS Desktop.
        let visibleMatch = scanned.visibleWindows.contains { visible in
            guard visible.pid == appPID,
                  !visible.isModalPanel || standaloneDialog else { return false }
            return candidate.windowNumber.map { $0 == visible.windowNumber }
                ?? FrameTolerance.sameBounds(visible.frame, currentFrame)
        }
        let geometryMatches = scanned.candidates.filter({
            $0.metadata.frame.map { FrameTolerance.sameBounds($0, currentFrame) } == true
        }).count
        guard visibleMatch, candidate.windowNumber != nil || geometryMatches == 1 else {
            if !visibleMatch, let created = windowCreatedAt[appPID],
               created.duration(to: .now) < WindowTuning.createdWindowVisibilityWait {
                outcome.awaited.append(AwaitedWindow(pid: appPID, windowNumber: candidate.windowNumber,
                                                     frame: currentFrame, deadline: created + WindowTuning.createdWindowVisibilityWait))
            }
            if focusDiagnosticsEnabled {
                let visible = scanned.visibleWindows.filter { $0.pid == appPID }.map {
                    "\($0.windowNumber)" + ($0.isModalPanel ? "(modal)" : "")
                }
                let number = candidate.windowNumber.map(String.init) ?? "nil"
                windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=desktopAdmission visibleMatch=\(visibleMatch, privacy: .public) sameGeometryCount=\(geometryMatches, privacy: .public) window=\(number, privacy: .public) subrole=\(subrole, privacy: .public) standalone=\(standaloneDialog, privacy: .public) visible=\(visible.joined(separator: ","), privacy: .public)")
            }
            return false
        }
        return true
    }

    private func trackingID(of candidate: ApplicationWindowRead.Candidate, existingID: String?, pid appPID: pid_t) -> String {
        if let existingID {
            return existingID
        } else if let windowNumber = candidate.windowNumber {
            return "\(appPID):\(windowNumber)"
        }
        return Self.unjournaledFallbackID(pid: appPID, counter: &nextFallbackID,
                                          journaledIDs: recovery.journal.records.keys)
    }

    static func unjournaledFallbackID(pid: pid_t, counter: inout UInt64, journaledIDs: some Collection<String>) -> String {
        while true {
            counter += 1
            let id = "\(pid):fallback:\(counter)"
            if !journaledIDs.contains(id) { return id }
        }
    }

    private func track(_ candidate: ApplicationWindowRead.Candidate, id: String, record: WindowRecord, pid appPID: pid_t) {
        let element = candidate.element
        if windows[id] != nil {
            var replacedElement = false
            if let currentElement = windows[id]?.element, !CFEqual(currentElement, element) {
                if let observer = observers[appPID] {
                    unobserveWindow(currentElement, observer: observer)
                }
                windows[id]?.element = element
                windows[id]?.observationComplete = false
                replacedElement = true
            }
            if windows[id]?.windowNumber == nil {
                windows[id]?.windowNumber = candidate.windowNumber
            }
            windows[id]?.record = record
            windows[id]?.isAdmitted = true
            windows[id]?.missedScans = 0
            windows[id]?.isDialog = candidate.metadata.subrole == kAXDialogSubrole
            if let observer = observers[appPID],
               replacedElement || windows[id]?.observationComplete == false {
                windows[id]?.observationComplete = observeWindow(element, observer: observer)
            }
        } else {
            windows[id] = TrackedWindow(
                element: element,
                windowNumber: candidate.windowNumber,
                record: record,
                isDialog: candidate.metadata.subrole == kAXDialogSubrole
            )
            if let observer = observers[appPID] {
                windows[id]?.observationComplete = observeWindow(element, observer: observer)
            }
        }
    }

    private func linkChildWindows(of candidates: [ApplicationWindowRead.Candidate], pid appPID: pid_t,
                                  into outcome: inout ScanOutcome) {
        // Match owners against the current tracked windows, which may include
        // windows admitted earlier in this scan.
        let identities = identitySnapshot()
        if focusDiagnosticsEnabled {
            for candidate in candidates where candidate.isChild {
                windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) child window=\(candidate.windowNumber.map(String.init) ?? "nil", privacy: .public) subrole=\(candidate.metadata.subrole ?? "nil", privacy: .public) modal=\(candidate.metadata.modal, privacy: .public) owner=\(candidate.ownerNumber.map(String.init) ?? "nil", privacy: .public)")
            }
        }
        for candidate in candidates where candidate.isChild && candidate.metadata.minimized != true {
            guard let owner = candidate.owner, let ownerPID = candidate.ownerPID,
                  let parentID = identities.windowID(pid: ownerPID, number: candidate.ownerNumber,
                                                      element: owner),
                  windows[parentID]?.isAdmitted == true else { continue }
            if let previousID = identities.windowID(pid: appPID, number: candidate.windowNumber,
                                                     element: candidate.element),
               previousID != parentID {
                dropTrackedWindow(id: previousID)
            }
            outcome.ownedWindows.append(OwnedWindow(element: candidate.element, parentID: parentID))
        }
    }

    private func expireUnseenWindows(livePIDs: Set<pid_t>, into outcome: inout ScanOutcome) {
        for id in Array(windows.keys) where !outcome.seen.contains(id) {
            guard let pid = windows[id]?.record.pid, livePIDs.contains(pid) else {
                dropTrackedWindow(id: id)
                continue
            }
            windows[id]?.missedScans += 1
            if windows[id]?.missedScans ?? 0 >= 2 {
                dropTrackedWindow(id: id)
            } else if let tracked = windows[id], tracked.isAdmitted {
                outcome.records.append(tracked.record)
            }
        }
    }
}
