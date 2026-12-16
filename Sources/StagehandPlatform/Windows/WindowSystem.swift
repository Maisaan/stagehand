import AppKit
@preconcurrency import ApplicationServices

@MainActor
public final class WindowSystem {
    public var onChange: (() -> Void)?
    public var onWindowCreated: (() -> Void)?
    public var onFrameChange: ((String, CGRect) -> Void)?
    public var onSheetChange: ((String) -> Void)?
    public var onFocusedWindowChange: ((String) -> Void)?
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
    public var managedBundleIdentifiers: Set<String>?
    public internal(set) var lastFocusReport: WindowFocusReport?
    public internal(set) var lastObservedFocusedWindowID: String?

    public var trackedWindowIDs: Set<String> {
        Set(windows.keys).union(nativeWindows.trackedWindowIDs)
    }

    var parkingStatistics = ParkingStatistics()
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
    public var wantsObservedFocus: (() -> Bool)?
    public var windowWantingFrameChanges: (() -> String?)?
    public var wantsInventory: (() -> Bool)?
    var applicationObservations: [pid_t: ApplicationObservation] = [:]
    var observationRetries: [pid_t: Task<Void, Never>] = [:]
    var observationQueues: [pid_t: DispatchQueue] = [:]
    let launchDiscovery = ApplicationLaunchDiscovery()
    var applicationInventoryTask: Task<Void, Never>?
    var inventoryPaused = false
    var lastApplicationInventory: ApplicationInventory?
    var workspaceTokens: [NSObjectProtocol] = []
    var applicationTokens: [NSObjectProtocol] = []
    var nextFallbackID: UInt64 = 0
    var started = false
    let systemElement = AXUIElementCreateSystemWide()
    let nativeWindows = NativeWindowRegistry()
    let recovery = RecoveryLedger()
    public var pendingRecoveryWindowIDs: Set<String> { recovery.pending }
    public var hasPendingRecovery: Bool { !pendingRecoveryWindowIDs.isEmpty }

    public func isApplicationNotAnswering(pid: pid_t) -> Bool { responsiveness.isNotAnswering(pid) }

    public init() {
        let responsiveness = ApplicationResponsiveness()
        self.responsiveness = responsiveness
        enhancedUserInterface = EnhancedUserInterfaceSuspension(responsiveness: responsiveness)
        accessibility = AccessibilityClient(responsiveness: responsiveness, enhancedUserInterface: enhancedUserInterface)
        AXUIElementSetMessagingTimeout(systemElement, WindowTuning.accessibilityMessagingTimeoutSeconds)
        responsiveness.onChange = { [weak self] pid, change, duration in
            Task { @MainActor in
                guard let self else { return }
                let app = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?"
                windowSystemLogger.notice("Responsiveness pid=\(pid, privacy: .public) app=\(app, privacy: .public) \(change.rawValue, privacy: .public) after=\(duration.wholeMilliseconds, privacy: .public)ms")
                self.onApplicationResponsivenessChange?(pid, change, duration)
            }
        }
        recovery.onDeferredPoll = { [weak self] in self?.pollDeferredRecovery() }
        forwardNativeWindowEvents()
    }

    private var ifStarted: WindowSystem? { started ? self : nil }

    private func forwardNativeWindowEvents() {
        nativeWindows.onChange = { [weak self] in self?.ifStarted?.onChange?() }
        nativeWindows.onFrameChange = { [weak self] id, frame in self?.ifStarted?.onFrameChange?(id, frame) }
        nativeWindows.onFocusedWindowChange = { [weak self] id in self?.ifStarted?.onFocusedWindowChange?(id) }
        nativeWindows.onWindowDestroyed = { [weak self] id in self?.ifStarted?.onWindowDestroyed?(id) }
        nativeWindows.onWindowMiniaturized = { [weak self] id in self?.ifStarted?.onWindowMiniaturized?(id) }
        nativeWindows.onWindowDeminiaturized = { [weak self] id in self?.ifStarted?.onWindowDeminiaturized?(id) }
        nativeWindows.onSheetChange = { [weak self] id in self?.ifStarted?.onSheetChange?(id) }
    }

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
        observeApplicationNotifications()
        observeSessionAndDisplayNotifications()
        let scan = scanWindowsForStart()
        startApplicationInventory(initialEligible: scan.eligible, initialVisibleWindows: scan.visibleWindows)
        return scan.records
    }

    func applicationTerminated(pid: pid_t) {
        trackedStateGeneration &+= 1
        motionWriter.forget(pid: pid)
        enhancedUserInterface.forget(pid: pid)
        responsiveness.forget(pid)
        removeObserver(pid: pid)
        let removedIDs = windows.compactMap { $0.value.record.pid == pid ? $0.key : nil }
        for id in removedIDs {
            windows.removeValue(forKey: id)
        }
        ownedWindows.removeAll {
            removedIDs.contains($0.parentID) || AccessibilityValues.pid(of: $0.element) == pid
        }
        let terminatedRecords = Set(recovery.journal.records.values.filter { $0.pid == pid }.map(\.windowID))
        recovery.discard(windowIDs: terminatedRecords)
        onApplicationTerminated?(pid)
    }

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
        for id in Array(windows.keys) {
            windows[id]?.isAdmitted = false
            windows[id]?.observationComplete = false
            windows[id]?.observationInFlight = false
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
        frameReadsInFlight.removeAll()
        frameRereadsPending.removeAll()
        titleReadsInFlight.removeAll()
        titleRereadsPending.removeAll()
    }

    deinit {
        MainActor.assumeIsolated {
            for pid in Array(observers.keys) { removeObserver(pid: pid) }
            for retry in observationRetries.values { retry.cancel() }
            applicationInventoryTask?.cancel()
            recovery.cancelDeferredPoll()
            visibilityWatch?.cancel()
            let center = NSWorkspace.shared.notificationCenter
            for token in workspaceTokens { center.removeObserver(token) }
            for token in applicationTokens { NotificationCenter.default.removeObserver(token) }
        }
    }

    var trackedStateGeneration = 0
    var windowCreatedAt: [pid_t: ContinuousClock.Instant] = [:]
    var awaitedWindows: [AwaitedWindow] = []
    var visibilityWatch: Task<Void, Never>?
    var reportedMissingMetadata: [pid_t: Set<String>] = [:]
    var titleReadsInFlight: Set<String> = []
    var titleRereadsPending: Set<String> = []
    var frameReadsInFlight: Set<String> = []
    var frameRereadsPending: Set<String> = []

    public func record(windowID: String) -> WindowRecord? {
        nativeWindows.record(windowID: windowID) ?? windows[windowID]?.record
    }

    public func beginLayout() { responsiveness.beginLayout() }
    public func endLayout() { responsiveness.endLayout() }

}
