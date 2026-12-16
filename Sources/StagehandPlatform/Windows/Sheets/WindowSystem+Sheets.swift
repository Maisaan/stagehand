import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    /// Where the window's focused sheet sits when the window is at `frame`, plus its
    /// WindowServer identity and whether it must stay free of overlay windows.
    public func attachedSheet(windowID: String, over frame: CGRect) -> AttachedSheetInfo? {
        if nativeWindows.contains(windowID: windowID) { return nativeWindows.attachedSheet(windowID: windowID, over: frame) }
        guard let sheet = windows[windowID]?.sheet,
              let sheetFrame = sheet.placement?.frame(over: frame) else { return nil }
        return AttachedSheetInfo(
            frame: sheetFrame,
            windowNumber: sheet.windowNumber,
            avoidsOverlay: sheet.avoidsOverlay
        )
    }

    /// A sheet is observed for its own end and size. Its moves follow its window, which
    /// the placement already accounts for, so they would only repeat reads during motion.
    nonisolated static let sheetNotifications = [kAXUIElementDestroyedNotification, kAXResizedNotification]

    func windowID(owningSheet element: AXUIElement) -> String? {
        windows.first { $0.value.sheet.map { CFEqual($0.element, element) } == true }?.key
    }

    private func logSheet(_ id: String, _ event: String) {
        guard focusDiagnosticsEnabled else { return }
        windowSystemLogger.notice("Sheet t=\(ProcessInfo.processInfo.systemUptime, privacy: .public) window=\(id, privacy: .public) \(event, privacy: .public)")
    }

    /// The app announced a sheet. Its owner and frame are read on the app's queue,
    /// since the app is busy animating the sheet in.
    func sheetCreated(_ element: AXUIElement) {
        let pid = AccessibilityClient.pid(of: element)
        let request = SheetLookup(element: element, identity: identityMatcher())
        observationQueue(pid: pid).async { [weak self] in
            let ownerID = request.identity.windowID(of: request.element, isSheet: true)
            let read = ownerID.map { request.reader.read(request.element, ownerID: $0, in: request.identity.snapshot) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let ownerID, let read else { return }
                    self?.attachSheet(read, to: ownerID, source: "created")
                }
            }
        }
    }

    private struct SheetLookup: @unchecked Sendable {
        let element: AXUIElement
        let identity: WindowIdentityMatcher

        var reader: SheetReader { SheetReader(accessibility: identity.accessibility) }
    }

    /// Records a sheet from either discovery path. A new sheet is subscribed to its
    /// destroyed and resized notifications, which end it and keep its size current.
    func attachSheet(_ read: SheetRead, to id: String, source: String) {
        guard started, let tracked = windows[id], tracked.isAdmitted else { return }
        if let current = tracked.sheet, CFEqual(current.element, read.element) {
            let newPlacement = read.placement ?? current.placement
            let newWindowNumber = read.windowNumber ?? current.windowNumber
            let newAvoidsOverlay = read.avoidsOverlay
            guard newPlacement != current.placement
                || newWindowNumber != current.windowNumber
                || newAvoidsOverlay != current.avoidsOverlay else { return }
            windows[id]?.sheet?.placement = newPlacement
            windows[id]?.sheet?.windowNumber = newWindowNumber
            windows[id]?.sheet?.avoidsOverlay = newAvoidsOverlay
            logSheet(id, "updated source=\(source) placed=\(newPlacement != nil) avoidsOverlay=\(newAvoidsOverlay)")
            onSheetChange?(id)
            return
        }
        if tracked.sheet != nil { detachSheet(from: id, reason: "replaced") }
        windows[id]?.sheet = AttachedSheet(
            element: read.element,
            windowNumber: read.windowNumber,
            placement: read.placement,
            avoidsOverlay: read.avoidsOverlay
        )
        logSheet(id, "attached source=\(source) size=\(read.placement.map { "\($0.size)" } ?? "none") avoidsOverlay=\(read.avoidsOverlay)")
        onSheetChange?(id)
        guard let observer = observers[tracked.record.pid] else { return }
        let request = ObservationRequest(observer: observer, element: read.element,
                                         context: Unmanaged.passUnretained(self).toOpaque())
        observationQueue(pid: tracked.record.pid).async { [weak self] in
            let destroyed = AXObserverAddNotification(request.observer, request.element,
                                                      kAXUIElementDestroyedNotification as CFString, request.context)
            _ = AXObserverAddNotification(request.observer, request.element,
                                          kAXResizedNotification as CFString, request.context)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // A sheet that closed before its subscription no longer exists.
                    guard destroyed == .invalidUIElement, let self,
                          let id = self.windowID(owningSheet: request.element) else { return }
                    self.detachSheet(from: id, reason: "invalid")
                }
            }
        }
    }

    func detachSheet(from id: String, reason: String) {
        guard let sheet = windows[id]?.sheet, let pid = windows[id]?.record.pid else { return }
        windows[id]?.sheet = nil
        logSheet(id, "detached reason=\(reason)")
        onSheetChange?(id)
        guard let observer = observers[pid] else { return }
        let request = ObservationRequest(observer: observer, element: sheet.element,
                                         context: Unmanaged.passUnretained(self).toOpaque())
        observationQueue(pid: pid).async {
            for name in Self.sheetNotifications {
                AXObserverRemoveNotification(request.observer, request.element, name as CFString)
            }
        }
    }

    /// Re-reads a resized sheet on the app's queue; resizes during a read coalesce into one more.
    func refreshSheet(of id: String) {
        guard let tracked = windows[id], let sheet = tracked.sheet else { return }
        guard !sheet.readInFlight else {
            windows[id]?.sheet?.readPending = true
            return
        }
        windows[id]?.sheet?.readInFlight = true
        let request = SheetLookup(element: sheet.element, identity: identityMatcher())
        observationQueue(pid: tracked.record.pid).async { [weak self] in
            let read = request.reader.read(request.element, ownerID: id, in: request.identity.snapshot)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let system = self, let current = system.windows[id]?.sheet, CFEqual(current.element, request.element) else { return }
                    system.windows[id]?.sheet?.readInFlight = false
                    if current.readPending {
                        system.windows[id]?.sheet?.readPending = false
                        system.refreshSheet(of: id)
                    }
                    system.attachSheet(read, to: id, source: "resized")
                }
            }
        }
    }

}
