import AppKit
@preconcurrency import ApplicationServices

/// Controls external windows through Accessibility and registered Stagehand windows through AppKit.
@MainActor
public final class WindowSystem {
    public var onChange: (() -> Void)?
    public var onWindowCreated: (() -> Void)?
    public var onFrameChange: ((String, CGRect) -> Void)?
    public var onSheetChange: ((String) -> Void)?
    public var onFocusedWindowChange: ((String) -> Void)?
    /// A tracked window's title changed. No rescan is scheduled for it.
    public var onTitleChange: ((String, String) -> Void)?
    public var onApplicationTerminated: ((pid_t) -> Void)?
    public var onWindowDestroyed: ((String) -> Void)?
    public var onWindowMiniaturized: ((String) -> Void)?
    public var onWindowDeminiaturized: ((String) -> Void)?
    public var onNativeDesktopChange: (() -> Void)?
    public var onScreenParametersChange: (() -> Void)?
    public var onAccessoryActivation: ((pid_t) -> Void)?
    public var onApplicationResponsivenessChange: ((pid_t, ApplicationResponsiveness.Change, Duration) -> Void)?
    public var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }
    public var focusDiagnosticsEnabled = false
    /// Restricts management to these apps, excluding Stagehand's own windows. The
    /// acceptance runner uses it so disposable windows are the only ones moved.
    public var managedBundleIdentifiers: Set<String>?
    public internal(set) var lastFocusReport: WindowFocusReport?
    public internal(set) var lastObservedFocusedWindowID: String?

    /// Includes known windows omitted from a scan while busy, minimized, or on another Desktop.
    public var trackedWindowIDs: Set<String> {
        Set(windows.keys).union(nativeWindows.trackedWindowIDs)
    }

    /// Parking requests since the last take: how many skipped their reads, and why the
    /// others read.
    var parkRequests = 0
    var parkSkipped = 0
    var parkReadReasons: [String: Int] = [:]
    var displayGeneration = 0


    var windows: [String: TrackedWindow] = [:]
    var ownedWindows: [OwnedWindow] = []
    var observers: [pid_t: AXObserver] = [:]
    nonisolated let responsiveness: ApplicationResponsiveness
    let enhancedUserInterface: EnhancedUserInterfaceSuspension
    nonisolated let accessibility: AccessibilityClient
    lazy var motionWriter = MotionPositionWriter(enhancedUserInterface: enhancedUserInterface,
                                                         responsiveness: responsiveness)
    var focusReportInFlight = false
    var focusReportPending = false
    /// Answers whether an observed focus change would be used now. Reads nobody
    /// would use, such as during Stagehand's own navigation, are skipped.
    public var wantsObservedFocus: (() -> Bool)?
    /// Answers whether moved or resized windows' frames would be used now. Checked
    /// before identifying the window and reading its frame, which are AX round
    /// trips to an app that may be busy; ribbon motion's own writes echo back here.
    public var wantsFrameChange: (() -> Bool)?
    /// Answers whether the inventory poll may run now. The window list is a
    /// WindowServer round trip; during a switch the main thread's own window
    /// ordering waits behind it, so the poll skips switches and gestures.
    public var wantsInventory: (() -> Bool)?
    var applicationObservations: [pid_t: ApplicationObservation] = [:]
    var observationRetries: [pid_t: Task<Void, Never>] = [:]
    /// One serial queue per app for its notification registrations. A launching app
    /// answers each with cannotComplete only at the messaging timeout; four of those
    /// on the main thread blocked it for ~400 ms on every attempt.
    var observationQueues: [pid_t: DispatchQueue] = [:]
    let launchDiscovery = ApplicationLaunchDiscovery()
    var applicationInventoryTask: Task<Void, Never>?
    /// Set while the login session is inactive or the displays are asleep. The
    /// inventory poll keeps its cadence but skips the CGWindowList read, which
    /// cannot change while nothing is being drawn.
    var inventoryPaused = false
    var lastApplicationInventory: ApplicationInventory?
    private var workspaceTokens: [NSObjectProtocol] = []
    private var applicationTokens: [NSObjectProtocol] = []
    var nextFallbackID: UInt64 = 0
    var started = false
    let systemElement = AXUIElementCreateSystemWide()
    let nativeWindows = NativeWindowRegistry()
    let recoveryJournal = WindowRecoveryJournal()
    var interruptedWindowIDs: Set<String> = []
    var missingRecoveryWindowIDs: Set<String> = []
    /// Records whose window was minimized when restoration was attempted and did not
    /// accept a frame write. They do not block Start; the frame is written when AX
    /// reports the window de-miniaturized, or by the next recovery pass.
    var deferredRecoveryWindowIDs: Set<String> = [] {
        didSet { if !deferredRecoveryWindowIDs.isEmpty { startDeferredRecoveryPoll() } }
    }
    var deferredRecoveryTask: Task<Void, Never>?
    /// Windows an earlier pass could not put back. Each still has a journal record.
    public var pendingRecoveryWindowIDs: Set<String> {
        interruptedWindowIDs.filter { recoveryJournal.records[$0] != nil && !deferredRecoveryWindowIDs.contains($0) }
    }
    public var hasPendingRecovery: Bool { !pendingRecoveryWindowIDs.isEmpty }

    public func isApplicationNotAnswering(pid: pid_t) -> Bool { responsiveness.isNotAnswering(pid) }

    public init() {
        let responsiveness = ApplicationResponsiveness()
        self.responsiveness = responsiveness
        enhancedUserInterface = EnhancedUserInterfaceSuspension(responsiveness: responsiveness)
        accessibility = AccessibilityClient(responsiveness: responsiveness, enhancedUserInterface: enhancedUserInterface)
        interruptedWindowIDs = Set(recoveryJournal.records.keys)
        AXUIElementSetMessagingTimeout(systemElement, WindowTuning.accessibilityMessagingTimeoutSeconds)
        responsiveness.onChange = { [weak self] pid, change, duration in
            Task { @MainActor in
                guard let self else { return }
                let app = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?"
                windowSystemLogger.notice("Responsiveness pid=\(pid, privacy: .public) app=\(app, privacy: .public) \(change.rawValue, privacy: .public) after=\(duration.wholeMilliseconds, privacy: .public)ms")
                self.onApplicationResponsivenessChange?(pid, change, duration)
            }
        }
        nativeWindows.onChange = { [weak self] in
            guard let self, self.started else { return }
            self.onChange?()
        }
        nativeWindows.onFrameChange = { [weak self] id, frame in
            guard let self, self.started else { return }
            self.onFrameChange?(id, frame)
        }
        nativeWindows.onFocusedWindowChange = { [weak self] id in
            guard let self, self.started else { return }
            self.onFocusedWindowChange?(id)
        }
        nativeWindows.onWindowDestroyed = { [weak self] id in
            guard let self, self.started else { return }
            self.onWindowDestroyed?(id)
        }
        nativeWindows.onWindowMiniaturized = { [weak self] id in
            guard let self, self.started else { return }
            self.onWindowMiniaturized?(id)
        }
        nativeWindows.onWindowDeminiaturized = { [weak self] id in
            guard let self, self.started else { return }
            self.onWindowDeminiaturized?(id)
        }
        nativeWindows.onSheetChange = { [weak self] id in
            guard let self, self.started else { return }
            self.onSheetChange?(id)
        }
    }

    /// Register Stagehand's settings explicitly. HUD and empty-space windows stay unmanaged.
    @discardableResult
    public func registerOwnWindow(window: NSWindow) -> String {
        nativeWindows.register(window: window)
    }

    public func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    @discardableResult
    public func start() -> [WindowRecord] {
        guard !started else { return scanWindows() }
        started = true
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
                    if self.focusDiagnosticsEnabled {
                        windowSystemLogger.notice("Discovery t=\(ProcessInfo.processInfo.systemUptime, privacy: .public) workspace=\(name.rawValue, privacy: .public) pid=\(pid.map(String.init) ?? "nil", privacy: .public)")
                    }
                    if name == NSWorkspace.didActivateApplicationNotification {
                        self.reportCurrentFocus()
                        if let pid, pid != ProcessInfo.processInfo.processIdentifier,
                           let app = NSRunningApplication(processIdentifier: pid),
                           CompanionPanelPlacer.isSystemAgent(app), !self.windows.values.contains(where: { $0.record.pid == pid }) {
                            self.onAccessoryActivation?(pid)
                        }
                    }
                    if name == NSWorkspace.didTerminateApplicationNotification {
                        // Without the process there is nothing to drop; pid 0 would
                        // otherwise flow into removeObserver and the journal.
                        guard let pid else { return }
                        self.applicationTerminated(pid: pid)
                    }
                    if name == NSWorkspace.didLaunchApplicationNotification || name == NSWorkspace.didActivateApplicationNotification,
                       let pid, let app = NSRunningApplication(processIdentifier: pid) {
                        self.scheduleDiscovery(for: app)
                    }
                    self.onChange?()
                }
            })
        }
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
        let records = scanWindows()
        startApplicationInventory()
        return records
    }

    /// The process is gone, so its windows cannot be restored and their journal
    /// records would only accumulate until the next launch's recovery pass.
    private func applicationTerminated(pid: pid_t) {
        trackedStateGeneration &+= 1
        motionWriter.forget(pid: pid)
        enhancedUserInterface.forget(pid: pid)
        responsiveness.forget(pid)
        removeObserver(pid: pid)
        let removedIDs = windows.compactMap { $0.value.record.pid == pid ? $0.key : nil }
        for id in removedIDs {
            windows.removeValue(forKey: id)
        }
        for record in recoveryJournal.records.values where record.pid == pid {
            try? recoveryJournal.remove(windowID: record.windowID)
            interruptedWindowIDs.remove(record.windowID)
        }
        // Also without tracked windows: an app that closed them while quitting
        // still ended, and its places in the ribbon are kept for its relaunch.
        onApplicationTerminated?(pid)
    }

    /// `windowsReachable` false: the user is away from this Desktop (another Space, the
    /// lock screen), where no window can be read or moved. Restoring is tried once and
    /// left to the journal, without the retries' main-thread waits.
    public func stop(windowsReachable: Bool) {
        started = false
        applicationInventoryTask?.cancel()
        applicationInventoryTask = nil
        inventoryPaused = false
        lastApplicationInventory = nil
        launchDiscovery.cancelAll()
        visibilityWatch?.cancel()
        visibilityWatch = nil
        awaitedWindows.removeAll()
        windowCreatedAt.removeAll()
        restoreAll(retrying: windowsReachable)
        enhancedUserInterface.restoreAll()
        // A subsequent Start can happen on a different native Desktop. Keep
        // stable identities, but admit only its visible windows again.
        for id in Array(windows.keys) {
            windows[id]?.isAdmitted = false
            windows[id]?.observationComplete = false
        }
        ownedWindows.removeAll()
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens { center.removeObserver(token) }
        workspaceTokens.removeAll()
        for token in applicationTokens { NotificationCenter.default.removeObserver(token) }
        applicationTokens.removeAll()
        for pid in Array(observers.keys) { removeObserver(pid: pid) }
        for retry in observationRetries.values { retry.cancel() }
        observationRetries.removeAll()
        applicationObservations.removeAll()
    }

    /// The observer callbacks hold an unretained pointer to this object. Every
    /// run-loop source and notification must be gone before it is freed.
    deinit {
        MainActor.assumeIsolated {
            for pid in Array(observers.keys) { removeObserver(pid: pid) }
            for retry in observationRetries.values { retry.cancel() }
            applicationInventoryTask?.cancel()
            deferredRecoveryTask?.cancel()
            visibilityWatch?.cancel()
            let center = NSWorkspace.shared.notificationCenter
            for token in workspaceTokens { center.removeObserver(token) }
            for token in applicationTokens { NotificationCenter.default.removeObserver(token) }
        }
    }

    /// Advances whenever tracked windows change outside a scan. An off-main scan
    /// whose reads predate the change must not apply them, or it could restore a
    /// window that was just closed or minimized.
    var trackedStateGeneration = 0
    /// When each app last reported a new window, for the visibility watch.
    var windowCreatedAt: [pid_t: ContinuousClock.Instant] = [:]
    var awaitedWindows: [AwaitedWindow] = []
    var visibilityWatch: Task<Void, Never>?
    /// Windows each app lists without the metadata a scan needs, as last reported.
    /// Finder lists one such window permanently; report it once, not every scan.
    var reportedMissingMetadata: [pid_t: Set<String>] = [:]
    var titleReadsInFlight: Set<String> = []
    var titleRereadsPending: Set<String> = []

    public func record(windowID: String) -> WindowRecord? {
        nativeWindows.record(windowID: windowID) ?? windows[windowID]?.record
    }

    public func beginLayout() { responsiveness.beginLayout() }
    public func endLayout() { responsiveness.endLayout() }

}
