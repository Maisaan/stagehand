import AppKit
@preconcurrency import ApplicationServices
import os

extension WindowSystem {
    public func scanWindows() -> [WindowRecord] {
        guard isAccessibilityTrusted else {
            return windows.values.filter(\.isAdmitted).map(\.record) + nativeWindows.records
        }
        let plan = beginScan(visibleWindows: Self.onScreenWindows(includingModalPanels: true))
        return applyScan(plan, reads: Self.readApplications(plan.reads))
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
            Self.scanQueue.async { continuation.resume(returning: Self.readApplications(plan.reads)) }
        }
        guard started, generation == trackedStateGeneration else { return nil }
        return applyScan(plan, reads: reads)
    }

    static let scanQueue = DispatchQueue(label: "app.stagehand.scan-accessibility", qos: .userInitiated)

    private struct ScanPlan: @unchecked Sendable {
        let apps: [NSRunningApplication]
        let livePIDs: Set<pid_t>
        let visibleWindows: [VisibleWindow]
        let reads: ScanReadRequest
    }

    fileprivate struct ScanReadRequest: @unchecked Sendable {
        let system: WindowSystem
        let pids: [pid_t]
        let identities: IdentitySnapshot
    }

    /// Accessibility data for one app, gathered without touching tracked state.
    fileprivate struct ApplicationRead: @unchecked Sendable {
        struct Candidate {
            let element: AXUIElement
            let windowNumber: CGWindowID?
            let metadata: ScanMetadata
            let owner: AXUIElement?
            let ownerPID: pid_t?
            let ownerNumber: CGWindowID?
            let isChild: Bool
            /// A tracked window with an attached child dialog. Chrome reports its browser
            /// window as AXDialog while a JavaScript dialog is open.
            let hostsTrackedChild: Bool
            /// A dialog attached to no window, such as Xcode's component installer.
            /// It joins the ribbon while its Dock app has no standard window.
            let isUnattachedDialog: Bool
            /// Read only for windows that pass the cheap metadata filters.
            let movable: (status: AXError, value: Bool)?
            let resizable: (status: AXError, value: Bool)?
        }
        let windowsStatus: AXError
        let candidates: [Candidate]?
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
                        reads: ScanReadRequest(system: self, pids: apps.map(\.resolvedProcessIdentifier),
                                               identities: identitySnapshot()))
    }

    /// Apps are read in parallel: each slow app waits out the messaging timeout, and read
    /// one after another those waits added up (three at once made a 330 ms scan, 2026-11-21).
    nonisolated private static func readApplications(_ request: ScanReadRequest) -> [pid_t: ApplicationRead] {
        // A pid listed twice must not trap mid-scan with windows parked: it is read once.
        let pids = Array(Set(request.pids))
        let reads = OSAllocatedUnfairLock(initialState: [pid_t: ApplicationRead]())
        DispatchQueue.concurrentPerform(iterations: pids.count) { index in
            let read = request.system.readApplication(pid: pids[index], identities: request.identities)
            reads.withLock { $0[pids[index]] = read }
        }
        return reads.withLock { $0 }
    }

    nonisolated private func readApplication(pid: pid_t, identities: IdentitySnapshot) -> ApplicationRead {
        // Read like a busy app's list, so its windows keep their places; the probe asks it instead.
        guard !responsiveness.isNotAnswering(pid) else { return ApplicationRead(windowsStatus: .cannotComplete, candidates: nil) }
        let appElement = AXUIElementCreateApplication(pid)
        let windowList = accessibility.copyAttribute(appElement, kAXWindowsAttribute)
        guard let elements = windowList.value as? [AXUIElement] else {
            return ApplicationRead(windowsStatus: windowList.error, candidates: nil)
        }
        let basics = elements.map { (element: $0, windowNumber: accessibility.windowNumber($0), metadata: readScanMetadata($0)) }
        let appMain = accessibility.elementAttribute(appElement, kAXMainWindowAttribute)
        let owners = basics.map { candidate -> AXUIElement? in
            guard let owner = accessibility.explicitOwner(of: candidate.element, candidates: candidate.metadata.ownerCandidates,
                                            application: appElement) ?? (candidate.metadata.modal ? appMain : nil),
                  !accessibility.sameWindow(candidate.element, owner) else { return nil }
            return owner
        }
        let childFlags = basics.indices.map { index in
            owners[index].map { owner in
                basics.indices.contains { other in
                    other != index &&
                    basics[other].metadata.subrole == kAXStandardWindowSubrole &&
                    accessibility.sameWindow(basics[other].element, owner)
                } || directTrackedWindowID(matching: owner, in: identities) != nil
            } ?? false
        }
        let candidates = basics.indices.map { index -> ApplicationRead.Candidate in
            let candidate = basics[index]
            let owner = owners[index]
            let isChild = childFlags[index]
            let hostsTrackedChild = !isChild &&
                basics.indices.contains { other in
                    childFlags[other] && owners[other].map { accessibility.sameWindow(candidate.element, $0) } == true
                } && directTrackedWindowID(matching: candidate.element, in: identities) != nil
            var ownerPID: pid_t = 0
            let hasOwnerPID = owner.map { AXUIElementGetPid($0, &ownerPID) == .success } ?? false
            let metadata = candidate.metadata
            let isUnattachedDialog = !isChild && owner == nil && metadata.subrole == kAXDialogSubrole
            let eligible = !isChild &&
                (metadata.subrole == kAXStandardWindowSubrole || hostsTrackedChild || isUnattachedDialog) &&
                metadata.minimized == false && metadata.fullscreen.error != .cannotComplete &&
                metadata.fullscreen.value as? Bool != true &&
                (metadata.frame.map { $0.width > 1 && $0.height > 1 } ?? false)
            func settable(_ name: String) -> (status: AXError, value: Bool) {
                var value: DarwinBoolean = false
                let status = responsiveness.call(pid: pid, .read) {
                    AXUIElementIsAttributeSettable(candidate.element, name as CFString, &value)
                }
                return (status, value.boolValue)
            }
            let movable = eligible ? settable(kAXPositionAttribute) : nil
            return ApplicationRead.Candidate(
                element: candidate.element,
                windowNumber: candidate.windowNumber,
                metadata: metadata,
                owner: owner,
                ownerPID: hasOwnerPID ? ownerPID : nil,
                ownerNumber: isChild ? owner.flatMap { accessibility.windowNumber($0) } : nil,
                isChild: isChild,
                hostsTrackedChild: hostsTrackedChild,
                isUnattachedDialog: isUnattachedDialog,
                movable: movable,
                resizable: movable?.value == true ? settable(kAXSizeAttribute) : nil
            )
        }
        return ApplicationRead(windowsStatus: windowList.error, candidates: candidates)
    }

    private func applyScan(_ plan: ScanPlan, reads: [pid_t: ApplicationRead]) -> [WindowRecord] {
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
                      let parentID = Self.trackedWindowID(pid: ownerPID, number: candidate.ownerNumber,
                                                          element: owner, in: identities),
                      windows[parentID]?.isAdmitted == true else { continue }
                if let previousID = Self.trackedWindowID(pid: appPID, number: candidate.windowNumber,
                                                         element: candidate.element, in: identities),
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

    struct ScanMetadata {
        let frame: CGRect?
        let subrole: String?
        let minimized: Bool?
        let modal: Bool
        let fullscreen: (value: CFTypeRef?, error: AXError)
        let title: String?
        /// AXWindow and AXParent, the places an attached sheet or dialog names its owner.
        let ownerCandidates: [AXUIElement?]
        /// Which of subrole, frame, and minimized the app did not supply, with the
        /// Accessibility error for each; nil when all three are present.
        let missing: String?

        static func missingDescription(subrole: (value: CFTypeRef?, error: AXError),
                                       position: (value: CFTypeRef?, error: AXError),
                                       size: (value: CFTypeRef?, error: AXError),
                                       minimized: (value: CFTypeRef?, error: AXError)) -> String? {
            var missing: [String] = []
            if subrole.value as? String == nil { missing.append("subrole=\(subrole.error.rawValue)") }
            if AccessibilityValues.point(position.value) == nil { missing.append("position=\(position.error.rawValue)") }
            if AccessibilityValues.size(size.value) == nil { missing.append("size=\(size.error.rawValue)") }
            if minimized.value as? Bool == nil { missing.append("minimized=\(minimized.error.rawValue)") }
            return missing.isEmpty ? nil : missing.joined(separator: " ")
        }
    }

    /// Everything a scan needs from one window, in a single round trip when the app
    /// supports batched requests.
    nonisolated func readScanMetadata(_ element: AXUIElement) -> ScanMetadata {
        let names = [kAXPositionAttribute, kAXSizeAttribute, kAXSubroleAttribute, kAXMinimizedAttribute,
                     kAXModalAttribute, "AXFullScreen", kAXTitleAttribute, kAXWindowAttribute, kAXParentAttribute]
        guard let values = accessibility.copyAttributes(element, names) else {
            let subrole = accessibility.copyAttribute(element, kAXSubroleAttribute)
            let position = accessibility.copyAttribute(element, kAXPositionAttribute)
            let size = accessibility.copyAttribute(element, kAXSizeAttribute)
            let minimized = accessibility.copyAttribute(element, kAXMinimizedAttribute)
            return ScanMetadata(
                frame: accessibility.readFrame(element),
                subrole: subrole.value as? String,
                minimized: minimized.value as? Bool,
                modal: accessibility.attribute(element, kAXModalAttribute) as? Bool == true,
                fullscreen: accessibility.copyAttribute(element, "AXFullScreen"),
                title: accessibility.attribute(element, kAXTitleAttribute) as? String,
                ownerCandidates: [kAXWindowAttribute, kAXParentAttribute].map { accessibility.elementAttribute(element, $0) },
                missing: ScanMetadata.missingDescription(subrole: subrole, position: position,
                                                         size: size, minimized: minimized)
                    .map { "unbatched " + $0 }
            )
        }
        let frame = AccessibilityValues.point(values[0].value).flatMap { position in
            AccessibilityValues.size(values[1].value).map { CGRect(origin: position, size: $0) }
        }
        return ScanMetadata(
            frame: frame,
            subrole: values[2].value as? String,
            minimized: values[3].value as? Bool,
            modal: values[4].value as? Bool == true,
            fullscreen: values[5],
            title: values[6].value as? String,
            ownerCandidates: values[7...8].map { value in
                value.value.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID()
                    ? unsafeDowncast($0, to: AXUIElement.self) : nil }
            },
            missing: ScanMetadata.missingDescription(subrole: values[2], position: values[0],
                                                     size: values[1], minimized: values[3])
        )
    }
}
