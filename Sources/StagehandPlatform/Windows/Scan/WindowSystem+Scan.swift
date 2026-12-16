import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    public func scanWindows() -> [WindowRecord] {
        guard isAccessibilityTrusted else {
            return windows.values.filter(\.isAdmitted).map(\.record) + nativeWindows.records
        }
        let plan = beginScan(visibleWindows: Self.onScreenWindows(includingModalPanels: true))
        return applyScan(plan, reads: plan.reads.readAll())
    }

    /// Reads Accessibility data on a background queue, then applies it on the main
    /// actor. Returns nil when windows changed availability or another scan ran
    /// during the read; callers should scan again later.
    public func scanWindowsOffMain() async -> [WindowRecord]? {
        guard isAccessibilityTrusted else { return scanWindows() }
        let visibleWindows = await Self.onScreenWindowsOffMain(includingModalPanels: true)
        guard started else { return nil }
        let plan = beginScan(visibleWindows: visibleWindows)
        let generation = trackedStateGeneration
        let reads = await withCheckedContinuation { continuation in
            Self.scanQueue.async { continuation.resume(returning: plan.reads.readAll()) }
        }
        guard started, generation == trackedStateGeneration else { return nil }
        return applyScan(plan, reads: reads)
    }

    static let scanQueue = DispatchQueue(label: "app.stagehand.scan-accessibility", qos: .userInitiated)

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

    private func applyScan(_ plan: ScanPlan, reads: [pid_t: ApplicationWindowRead]) -> [WindowRecord] {
        trackedStateGeneration &+= 1
        reportedMissingMetadata = reportedMissingMetadata.filter { plan.livePIDs.contains($0.key) }
        let visibleWindows = plan.visibleWindows
        var seen = Set<String>()
        var result: [WindowRecord] = []
        var ownedWindows: [OwnedWindow] = []
        var awaited: [AwaitedWindow] = []
        defer { awaitVisibility(of: awaited) }
        for app in plan.apps {
            let appPID = app.resolvedProcessIdentifier
            guard let read = reads[appPID] else { continue }
            if focusDiagnosticsEnabled {
                windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) AXWindowsStatus=\(read.windowsStatus.rawValue, privacy: .public) count=\(read.candidates?.count ?? -1, privacy: .public)")
            }
            guard let candidates = read.candidates else {
                // A temporarily busy application must not lose its space memberships.
                for tracked in windows.values where tracked.record.pid == appPID {
                    seen.insert(tracked.record.id)
                    if tracked.isAdmitted { result.append(tracked.record) }
                }
                ownedWindows.append(contentsOf: self.ownedWindows.filter {
                    var pid: pid_t = 0
                    return AXUIElementGetPid($0.element, &pid) == .success && pid == appPID
                })
                continue
            }
            let hasStandardWindow = candidates.contains {
                $0.metadata.subrole == kAXStandardWindowSubrole && $0.metadata.minimized != true
            }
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
            for candidate in candidates where !candidate.isChild {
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
                        sameBounds($0.value.record.frame, frame)
                    }.map(\.key)
                } ?? []
                let existingID = identityMatch ?? (geometryMatches.count == 1 ? geometryMatches[0] : nil)
                let existing = existingID.flatMap { windows[$0] }
                // Presence in AXWindows means the window still exists, even if an
                // individual attribute temporarily times out. Keep restoration data.
                if let existingID { seen.insert(existingID) }
                guard let subrole = candidate.metadata.subrole,
                      let currentFrame = candidate.metadata.frame,
                      let minimized = candidate.metadata.minimized else {
                    // Reported above, once per change, with the window number and errors.
                    if let existing, existing.isAdmitted { result.append(existing.record) }
                    continue
                }
                let fullscreen = candidate.metadata.fullscreen
                if fullscreen.error == .cannotComplete {
                    if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=fullscreenReadTimeout") }
                    if let existing, existing.isAdmitted { result.append(existing.record) }
                    continue
                }
                // Only Dock apps qualify, so agent prompts such as Gatekeeper's stay floating.
                // An admitted standalone dialog stays when its app later opens a standard window.
                let standaloneDialog = candidate.isUnattachedDialog && app.activationPolicy == .regular &&
                    (!hasStandardWindow || existing?.isAdmitted == true)
                guard subrole == kAXStandardWindowSubrole || (candidate.hostsTrackedChild && existing?.isAdmitted == true) ||
                        standaloneDialog,
                      currentFrame.width > 1, currentFrame.height > 1 else {
                    if focusDiagnosticsEnabled {
                        windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=nonstandardOrInvalidFrame window=\(candidate.windowNumber.map(String.init) ?? "nil", privacy: .public) subrole=\(subrole, privacy: .public) modal=\(candidate.metadata.modal, privacy: .public) frame=\(String(describing: currentFrame), privacy: .public) tracked=\(existingID ?? "nil", privacy: .public)")
                    }
                    continue
                }
                guard fullscreen.value as? Bool != true else {
                    if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) unavailable=fullscreen") }
                    continue
                }
                guard !minimized else {
                    if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) unavailable=minimized") }
                    continue
                }
                if existing?.isAdmitted != true {
                    // PID and bounds remain available without Screen Recording access.
                    // Reject ambiguous geometry rather than accidentally admitting a
                    // same-sized window belonging to another native macOS Desktop.
                    let visibleMatch = visibleWindows.contains { visible in
                        guard visible.pid == appPID,
                              !visible.isModalPanel || standaloneDialog else { return false }
                        return candidate.windowNumber.map { $0 == visible.windowNumber }
                            ?? sameBounds(visible.frame, currentFrame)
                    }
                    let geometryMatches = candidates.filter({
                        $0.metadata.frame.map { sameBounds($0, currentFrame) } == true
                    }).count
                    guard visibleMatch, candidate.windowNumber != nil || geometryMatches == 1 else {
                        if !visibleMatch, let created = windowCreatedAt[appPID],
                           created.duration(to: .now) < WindowTuning.createdWindowVisibilityWait {
                            awaited.append(AwaitedWindow(pid: appPID, windowNumber: candidate.windowNumber,
                                                         frame: currentFrame, deadline: created + WindowTuning.createdWindowVisibilityWait))
                        }
                        if focusDiagnosticsEnabled {
                            let visible = visibleWindows.filter { $0.pid == appPID }.map {
                                "\($0.windowNumber)" + ($0.isModalPanel ? "(modal)" : "")
                            }
                            let number = candidate.windowNumber.map(String.init) ?? "nil"
                            windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=desktopAdmission visibleMatch=\(visibleMatch, privacy: .public) sameGeometryCount=\(geometryMatches, privacy: .public) window=\(number, privacy: .public) subrole=\(subrole, privacy: .public) standalone=\(standaloneDialog, privacy: .public) visible=\(visible.joined(separator: ","), privacy: .public)")
                        }
                        continue
                    }
                }
                guard let movable = candidate.movable, movable.status == .success else {
                    if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=positionSettableReadFailed") }
                    if let existing, existing.isAdmitted { result.append(existing.record) }
                    continue
                }
                guard movable.value else {
                    if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan pid=\(appPID, privacy: .public) rejected=notMovable") }
                    continue
                }
                let id: String
                if let existingID {
                    id = existingID
                } else if let windowNumber = candidate.windowNumber {
                    id = "\(appPID):\(windowNumber)"
                } else {
                    nextFallbackID += 1
                    id = "\(appPID):fallback:\(nextFallbackID)"
                }
                let resizable = candidate.resizable
                let record = WindowRecord(
                    id: id,
                    appName: app.localizedName ?? "Unknown app",
                    title: candidate.metadata.title ?? existing?.record.title ?? "",
                    bundleIdentifier: app.bundleIdentifier ?? "",
                    pid: appPID,
                    frame: windows[id]?.logicalFrame ?? currentFrame,
                    isResizable: resizable?.status == .success ? resizable?.value == true
                        : existing?.record.isResizable ?? false
                )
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
                seen.insert(id)
                result.append(record)
            }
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
                ownedWindows.append(OwnedWindow(element: candidate.element, parentID: parentID))
            }
        }
        self.ownedWindows = ownedWindows
        for id in Array(windows.keys) where !seen.contains(id) {
            guard let pid = windows[id]?.record.pid, plan.livePIDs.contains(pid) else {
                dropTrackedWindow(id: id)
                continue
            }
            windows[id]?.missedScans += 1
            if windows[id]?.missedScans ?? 0 >= 2 {
                dropTrackedWindow(id: id)
            } else if let tracked = windows[id], tracked.isAdmitted {
                result.append(tracked.record)
            }
        }
        if focusDiagnosticsEnabled { windowSystemLogger.notice("Scan admittedExternal=\(result.count, privacy: .public) registeredNative=\(self.nativeWindows.records.count, privacy: .public)") }
        return result + (managedBundleIdentifiers == nil ? nativeWindows.records : [])
    }
}
