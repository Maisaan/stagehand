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

    /// An attached sheet and where it sits; `placement` is nil while it has no size yet.
    struct AttachedSheet {
        let element: AXUIElement
        var windowNumber: CGWindowID?
        var placement: SheetPlacement?
        var avoidsOverlay = false
        var readInFlight = false
        var readPending = false
    }

    /// A sheet read off the main thread. A sheet that is still opening can report zero
    /// height; it has no placement until its resize notification brings a real size.
    struct SheetRead: @unchecked Sendable {
        let element: AXUIElement
        let windowNumber: CGWindowID?
        let placement: SheetPlacement?
        let avoidsOverlay: Bool
    }

    nonisolated static func isProtectedPaymentExecutablePath(_ path: String) -> Bool {
        path.hasSuffix("/com.apple.PassKit.PaymentAuthorizationUIExtension")
    }

    /// Read the process table once. The kernel stores a truncated executable name,
    /// so verify only matching candidates by path instead of opening every process.
    nonisolated private static func paymentExtensionPIDs() -> Set<pid_t>? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var bytes = 0
        guard sysctl(&mib, 4, nil, &bytes, nil, 0) == 0, bytes > 0 else { return nil }
        let stride = MemoryLayout<kinfo_proc>.stride
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: bytes / stride + 64)
        let status = processes.withUnsafeMutableBytes { buffer in
            bytes = buffer.count
            return sysctl(&mib, 4, buffer.baseAddress, &bytes, nil, 0)
        }
        guard status == 0, bytes >= stride else { return nil }
        var matches = Set<pid_t>()
        let executable = "com.apple.PassKit.PaymentAuthorizationUIExtension"
        for process in processes.prefix(bytes / stride) {
            let candidate = withUnsafeBytes(of: process.kp_proc.p_comm) { bytes in
                let name = bytes.prefix { $0 != 0 }
                return !name.isEmpty && executable.utf8.starts(with: name)
            }
            guard candidate else { continue }
            let pid = process.kp_proc.p_pid
            guard let path = ProcessIdentifierResolver.executablePath(pid: pid) else { return nil }
            if isProtectedPaymentExecutablePath(path) { matches.insert(pid) }
        }
        return matches
    }

    /// A hosted payment view may have no separate WindowServer entry. In that
    /// case, or when the lookup failed, do not draw on a possibly protected sheet.
    nonisolated static func avoidsSheetOverlay(
        sheetPID: pid_t, frame: CGRect, paymentPIDs: Set<pid_t>?,
        windows: [(pid: pid_t, windowNumber: CGWindowID, frame: CGRect)]
    ) -> Bool {
        guard let paymentPIDs, sheetPID > 0 else { return true }
        return paymentPIDs.contains { pid in
            if pid == sheetPID { return true }
            let visible = windows.filter { $0.pid == pid && !$0.frame.isEmpty }
            return visible.isEmpty || visible.contains { $0.frame.intersects(frame) }
        }
    }

    nonisolated static func matchingSheetWindowNumber(
        pid: pid_t,
        ownerNumber: CGWindowID?,
        frame: CGRect,
        windows: [(pid: pid_t, windowNumber: CGWindowID, frame: CGRect)]
    ) -> CGWindowID? {
        guard pid > 0 else { return nil }
        let matches = windows.compactMap { window -> CGWindowID? in
            guard window.pid == pid,
                  window.windowNumber != kCGNullWindowID,
                  ownerNumber.map({ window.windowNumber != $0 }) ?? true,
                  abs(window.frame.minX - frame.minX) <= 1,
                  abs(window.frame.minY - frame.minY) <= 1,
                  abs(window.frame.width - frame.width) <= 1,
                  abs(window.frame.height - frame.height) <= 1 else {
                return nil
            }
            return window.windowNumber
        }
        return matches.count == 1 ? matches[0] : nil
    }

    nonisolated func readSheet(_ element: AXUIElement, ownerID: String,
                                       in snapshot: IdentitySnapshot) -> SheetRead {
        guard let owner = snapshot.windows.first(where: { $0.id == ownerID }),
              let sheetFrame = accessibility.readFrame(element), sheetFrame.width > 1, sheetFrame.height > 1,
              let ownerFrame = accessibility.readFrame(owner.element) else {
            return SheetRead(element: element, windowNumber: nil, placement: nil, avoidsOverlay: true)
        }
        let directNumber = accessibility.windowNumber(element).flatMap { $0 == owner.number ? nil : $0 }
        let paymentPIDs = Self.paymentExtensionPIDs()
        let needsWindows = directNumber == nil || paymentPIDs?.isEmpty == false
        let visible = needsWindows ? Self.onScreenWindows(includingModalPanels: true).map {
            (pid: $0.pid, windowNumber: $0.windowNumber, frame: $0.frame)
        } : []
        let sheetWindowNumber = directNumber ?? Self.matchingSheetWindowNumber(
            pid: owner.pid,
            ownerNumber: owner.number,
            frame: sheetFrame,
            windows: visible
        )
        return SheetRead(
            element: element,
            windowNumber: sheetWindowNumber,
            placement: SheetPlacement(sheet: sheetFrame, owner: ownerFrame),
            avoidsOverlay: Self.avoidsSheetOverlay(sheetPID: AccessibilityClient.pid(of: element), frame: sheetFrame,
                                                  paymentPIDs: paymentPIDs, windows: visible)
        )
    }

    /// A terminal retitles several times a second while a command runs; read on the main
    /// thread, each title waited on the app (up to 175 ms under load, 2026-11-21). One read
    /// per window is in flight at a time, and changes during it are read once after it.
    func readTitleOffMain(windowID id: String, element: AXUIElement) {
        guard titleReadsInFlight.insert(id).inserted else {
            titleRereadsPending.insert(id)
            return
        }
        let request = TitleReadRequest(element: element)
        let accessibility = self.accessibility
        observationQueue(pid: AccessibilityClient.pid(of: element)).async { [weak self] in
            let title = accessibility.attribute(request.element, kAXTitleAttribute) as? String
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyTitleRead(title, windowID: id, element: request.element) }
            }
        }
    }

    private func applyTitleRead(_ title: String?, windowID id: String, element: AXUIElement) {
        titleReadsInFlight.remove(id)
        let reread = titleRereadsPending.remove(id) != nil
        guard started, let tracked = windows[id], tracked.isAdmitted else { return }
        if let title, title != tracked.record.title {
            windows[id]?.record = tracked.record.withTitle(title)
            MainThreadActivity.during("title change consumer") { onTitleChange?(id, title) }
        }
        if reread { readTitleOffMain(windowID: id, element: element) }
    }

    private struct TitleReadRequest: @unchecked Sendable {
        let element: AXUIElement
    }

    func windowID(owningSheet element: AXUIElement) -> String? {
        windows.first { $0.value.sheet.map { CFEqual($0.element, element) } == true }?.key
    }

    private func observationQueue(pid: pid_t) -> DispatchQueue {
        if let queue = observationQueues[pid] { return queue }
        let queue = DispatchQueue(label: "app.stagehand.observation.\(pid)", qos: .userInitiated)
        observationQueues[pid] = queue
        return queue
    }

    private func logSheet(_ id: String, _ event: String) {
        guard focusDiagnosticsEnabled else { return }
        windowSystemLogger.notice("Sheet t=\(ProcessInfo.processInfo.systemUptime, privacy: .public) window=\(id, privacy: .public) \(event, privacy: .public)")
    }

    /// The app announced a sheet. Its owner and frame are read on the app's queue,
    /// since the app is busy animating the sheet in.
    func sheetCreated(_ element: AXUIElement) {
        let pid = AccessibilityClient.pid(of: element)
        let request = SheetLookup(system: self, element: element, snapshot: identitySnapshot())
        observationQueue(pid: pid).async {
            let ownerID = request.system.trackedWindowID(matching: request.element, isSheet: true, in: request.snapshot)
            let read = ownerID.map { request.system.readSheet(request.element, ownerID: $0, in: request.snapshot) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let ownerID, let read else { return }
                    request.system.attachSheet(read, to: ownerID, source: "created")
                }
            }
        }
    }

    private struct SheetLookup: @unchecked Sendable {
        let system: WindowSystem
        let element: AXUIElement
        let snapshot: IdentitySnapshot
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
        let request = SheetSubscription(system: self, observer: observer, element: read.element,
                                        context: Unmanaged.passUnretained(self).toOpaque())
        observationQueue(pid: tracked.record.pid).async {
            let destroyed = AXObserverAddNotification(request.observer, request.element,
                                                      kAXUIElementDestroyedNotification as CFString, request.context)
            _ = AXObserverAddNotification(request.observer, request.element,
                                          kAXResizedNotification as CFString, request.context)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // A sheet that closed before its subscription no longer exists.
                    guard destroyed == .invalidUIElement,
                          let id = request.system.windowID(owningSheet: request.element) else { return }
                    request.system.detachSheet(from: id, reason: "invalid")
                }
            }
        }
    }

    private struct SheetSubscription: @unchecked Sendable {
        let system: WindowSystem
        let observer: AXObserver
        let element: AXUIElement
        let context: UnsafeMutableRawPointer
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
        let request = SheetLookup(system: self, element: sheet.element, snapshot: identitySnapshot())
        observationQueue(pid: tracked.record.pid).async {
            let read = request.system.readSheet(request.element, ownerID: id, in: request.snapshot)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let system = request.system
                    guard let current = system.windows[id]?.sheet, CFEqual(current.element, request.element) else { return }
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

    /// Where an attached sheet sits on its window. AppKit centers a sheet below the
    /// title bar and moves it with the window, so it is kept relative to the top center.
    struct SheetPlacement: Equatable, Sendable {
        let midXOffset: CGFloat
        let minYOffset: CGFloat
        let size: CGSize

        init(sheet: CGRect, owner: CGRect) {
            midXOffset = sheet.midX - owner.midX
            minYOffset = sheet.minY - owner.minY
            size = sheet.size
        }

        func frame(over owner: CGRect) -> CGRect {
            CGRect(x: owner.midX + midXOffset - size.width / 2, y: owner.minY + minYOffset,
                   width: size.width, height: size.height)
        }
    }
}
