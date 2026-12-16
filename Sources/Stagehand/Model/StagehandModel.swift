import AppKit
import Combine
import StagehandCore
import StagehandPlatform

@MainActor
final class StagehandModel: ObservableObject {
    // Written only by StagehandModel and its extensions; views treat these as read-only.
    @Published var state = WorkspaceState() {
        didSet { if isRunning, state != oldValue { scheduleLayoutSave() } }
    }
    @Published var windows: [WindowRecord] = []
    @Published var isRunning = false
    @Published var isSuspended = false
    @Published var accessibilityGranted = false
    @Published var launchAtLoginEnabled = false
    @Published var launchAtLoginRequiresApproval = false
    @Published var inputIssues: [String] = []
    @Published var warning: String? {
        didSet {
            warningAwaitsRecovery = false
            if let warning, !isSuspended { overlays.showWarning(warning) }
        }
    }
    var warningAwaitsRecovery = false
    @Published var fileExplorerRequiresNotchHover: Bool {
        didSet { preferences.set(fileExplorerRequiresNotchHover, forKey: PreferenceKey.fileExplorerRequiresNotchHover) }
    }
    @Published var fileExplorerHotCornerEnabled: Bool {
        didSet {
            preferences.set(fileExplorerHotCornerEnabled, forKey: PreferenceKey.fileExplorerHotCornerEnabled)
            overlays.fileExplorerHotCornerEnabled = fileExplorerHotCornerEnabled
        }
    }
    @Published var gesturesEnabled: Bool {
        didSet {
            preferences.set(gesturesEnabled, forKey: PreferenceKey.gesturesEnabled)
            input.gesturesEnabled = gesturesEnabled && !isSuspended
            updateInputStatus()
        }
    }
    @Published var shortcutSwipesEnabled: Bool {
        didSet {
            preferences.set(shortcutSwipesEnabled, forKey: PreferenceKey.shortcutSwipesEnabled)
            input.shortcutSwipesEnabled = shortcutSwipesEnabled && !isSuspended
            updateShortcutHints()
            updateInputStatus()
        }
    }
    @Published var reverseShortcutSwipeDirection: Bool {
        didSet {
            preferences.set(reverseShortcutSwipeDirection, forKey: PreferenceKey.reverseShortcutSwipeDirection)
            input.reverseShortcutSwipeDirection = reverseShortcutSwipeDirection
            updateShortcutHints()
            updateInputStatus()
        }
    }
    @Published var gap: Double {
        didSet {
            preferences.set(gap, forKey: PreferenceKey.tileGap)
            if isRunning && !isSuspended { enqueue(.preferences) }
        }
    }
    @Published var paneGap: Double {
        didSet {
            let clamped = GapInput.clamped(paneGap, to: GapInput.paneGapBounds)
            if clamped != paneGap { paneGap = clamped; return }
            preferences.set(paneGap, forKey: PreferenceKey.paneGap)
            if isRunning && !isSuspended { enqueue(.preferences) }
        }
    }
    /// A step left or right in the active space steps every other space's ribbon too.
    @Published var linkedRibbons: Bool {
        didSet { preferences.set(linkedRibbons, forKey: PreferenceKey.linkedRibbons) }
    }
    /// Width fractions the preset shortcuts step through; see `SpaceState.normalizedWidthPresets`.
    @Published var widthPresets: [Double] {
        didSet {
            // Observers re-enter on assignment for a wrapped property; normalize once.
            let normalized = SpaceState.normalizedWidthPresets(widthPresets)
            if normalized != widthPresets { widthPresets = normalized; return }
            preferences.set(widthPresets, forKey: PreferenceKey.widthPresets)
        }
    }
    /// Apps whose parked windows may keep a strip up to `wideParkedEdgeWidth` visible
    /// instead of failing the layout. For apps that clamp their windows onscreen.
    @Published var wideParkedEdgeBundleIdentifiers: [String] {
        didSet {
            var seen = Set<String>()
            let normalized = wideParkedEdgeBundleIdentifiers.filter { !$0.isEmpty && seen.insert($0).inserted }
            if normalized != wideParkedEdgeBundleIdentifiers { wideParkedEdgeBundleIdentifiers = normalized; return }
            preferences.set(wideParkedEdgeBundleIdentifiers,
                                      forKey: PreferenceKey.wideParkedEdgeBundleIdentifiers)
        }
    }
    @Published var wideParkedEdgeWidth: Double {
        didSet {
            let clamped = Self.clampedWideParkedEdgeWidth(wideParkedEdgeWidth)
            if clamped != wideParkedEdgeWidth { wideParkedEdgeWidth = clamped; return }
            preferences.set(wideParkedEdgeWidth, forKey: PreferenceKey.wideParkedEdgeWidth)
        }
    }
    @Published var focusBorderColors: [NSColor]
    @Published var shortcutBindings: [ShortcutBinding]

    static let wideParkedEdgeWidthBounds: ClosedRange<Double> =
        Double(WindowTuning.parkedRemnantWidth)...Double(WindowTuning.maximumParkedRemnantWidth)
    static let defaultWideParkedEdgeWidth: Double = 240

    let ribbonAnimationConfiguration = RibbonAnimationConfiguration.default
    @Published var diagnosticLoggingEnabled: Bool {
        didSet {
            preferences.set(diagnosticLoggingEnabled, forKey: PreferenceKey.diagnosticLoggingEnabled)
            windowSystem.focusDiagnosticsEnabled = diagnosticLoggingEnabled
            mainThreadWatchdog?.setEnabled(diagnosticLoggingEnabled)
            resourceSampler?.setEnabled(diagnosticLoggingEnabled)
            if diagnosticLoggingEnabled {
                diagnostics.isEnabled = true
                diagnostics.record("logging_enabled", details: BuildIdentity.running.diagnosticDetails)
            } else {
                diagnostics.record("logging_disabled")
                diagnostics.isEnabled = false
            }
        }
    }

    var showSettings: (() -> Void)?
    var onStateChange: (() -> Void)?
    let windowSystem: any WindowManaging
    let desktopScope: DesktopScope
    let input: any InputControlling
    let focusGate: FocusInputGate
    let overlays: any NavigationPresenting
    let diagnostics: DiagnosticLogger
    let ribbonMotion: RibbonMotion
    /// Whether a held left button is carrying a drag-and-drop or moving a window.
    let pointer: PointerDragTracker
    var presentationFrames: [String: CGRect]?
    var gestureBase: [String: CGRect]? {
        didSet { gesturePreviewCache = nil }
    }
    /// The last complete preview. Resting fingers repeat a displacement every display tick.
    var gesturePreviewCache: (displacement: Double, frames: [String: CGRect])?
    var gesturePrepared: Set<String> = []
    /// Windows the preview never writes: ones only another display shows, and ones whose
    /// first move was refused and whose frame could not be read (closing, or their app
    /// is not answering), which it stops retrying.
    var gestureUnwritable: Set<String> = []
    /// Windows the preview held back from an edge shared with another display, logged once each.
    var gestureSharedEdgeSnaps: Set<String> = []
    /// The frames last written for each other display's shown space, by display.
    var otherDisplayFrames: [DisplayID: [String: CGRect]] = [:]
    let placeholders: any ContestedPlaceholderPresenting
    /// The display each window shown on two displays is on, as the last layout picked it.
    var contestedHolders: [String: DisplayID] = [:]
    /// The placeholders shown, by display, at the frames last given to them.
    var placeholderFrames: [DisplayID: [String: CGRect]] = [:]
    var contestedHolderTrigger = ContestedHolderTrigger.layout
    /// The managed displays and the one under the pointer, while some window is contested.
    var contestedPointerDisplays: [Display] = []
    var contestedPointerDisplay: DisplayID?
    /// The displays the last arrangement left Stagehand to manage, and their numbers.
    var managedDisplays: ManagedDisplays?
    var managedDisplayNumbers: [DisplayID: CGDirectDisplayID] = [:]
    /// In Accessibility coordinates. Tests substitute it.
    var pointerLocationProvider: @MainActor () -> CGPoint = {
        let location = NSEvent.mouseLocation
        return CGPoint(x: location.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - location.y)
    }
    var gestureAxis: GestureAxis?
    var motionWrittenPositions: [String: CGPoint] = [:]
    var motionBackingScaleFactor: CGFloat = 1
    let emptySpace: any EmptySpaceKeyboardHolding
    var refreshTask: Task<Void, Never>?
    /// While paused with window recovery pending: notification tokens and a fallback
    /// timer that retry it when the user returns to the windows' Desktop.
    var recoveryWatchTokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    var recoveryWatchTask: Task<Void, Never>?
    /// Start once pending recovery completes: set at launch when the previous session
    /// ended by quitting, the case in which launch would have started.
    var startAfterRecovery = false
    /// How the last session ended: a pause or quit reason, written by stop and cleared by
    /// start, so a crash leaves none. Read at launch to decide startAfterRecovery.
    static let lastSessionEndKey = "StagehandLastSessionEnd"
    var lastSessionEnd: String? { preferences.string(forKey: Self.lastSessionEndKey) }
    /// Which refresh task is reading windows right now, and whether a change arrived
    /// during that read, so it scans once more instead of being cancelled.
    var refreshGeneration = 0
    var refreshScanningGeneration: Int?
    var refreshRescanRequested = false
    /// The refresh task that was asked to scan at once and has not started reading yet.
    var refreshImmediateGeneration: Int?
    /// Refresh attempts (busy waits and stale scans together) before the loop
    /// gives up and logs refresh_starved.
    var refreshRetryLimit = 60
    /// Stale off-main scans before one refresh falls back to a synchronous scan.
    var refreshStaleScanFallback = 3
    let layoutStore: WorkspaceLayoutStore?
    let preferences: UserDefaults
    var layoutSaveTask: Task<Void, Never>?
    /// The saved layout is applied only to the first start after launch. Later
    /// starts resume the in-memory layout.
    var savedLayoutConsidered = false
    var observedFocusTask: Task<Void, Never>?
    let changes = ChangeQueue<PendingChange>()
    var lastAppliedFrames: [String: CGRect] = [:]
    /// Where each window is as far as Stagehand knows: the frame its last layout
    /// wrote and verified, or the last scan reported. A slide starts from these
    /// instead of reading every window's frame again from its app.
    var knownFrames: [String: CGRect] = [:]
    var preferredHeights: [String: CGFloat] = [:] {
        didSet { if isRunning, preferredHeights != oldValue { scheduleLayoutSave() } }
    }
    /// Sizes apps refused to go below, learned from layouts and kept across
    /// them, so a multi-pane tile is sized to fit at once and a tile that cannot
    /// fit is refused before it is made. Only in memory; forgotten with the window.
    var learnedMinimumWidths: [String: CGFloat] = [:]
    var learnedMinimumHeights: [String: CGFloat] = [:]
    /// A tile change was refused instead of applied; Stagehand keeps running.
    var onTileChangeRefused: ((TileRefusal) -> Void)?
    var lastTransition = Date.distantPast
    var automaticResumeTask: Task<Void, Never>?
    var automaticResumeAttempted = false
    var recoveryInProgress = false
    var desktopCheckTask: Task<Void, Never>?
    var sleepObserver: NSObjectProtocol?
    var unlockObserver: NSObjectProtocol?
    var lockObserver: NSObjectProtocol?
    /// Logs main-thread stalls while diagnostic logging is on (the app session only).
    var mainThreadWatchdog: MainThreadWatchdog?
    var resourceSampler: ResourceSampler?
    /// AXIsProcessTrusted() is cheap; macOS sends no notification when the user
    /// revokes Accessibility, and didBecomeActive only fires when Stagehand's own
    /// windows come forward.
    var accessibilityMonitorTask: Task<Void, Never>?
    var accessibilityPollInterval: Duration = .seconds(2)
    static let accessibilityRevokedWarning = "macOS revoked Stagehand's Accessibility permission, so Stagehand paused and restored your windows. Allow Stagehand in Privacy & Security > Accessibility, then press Start."
    static let accessibilityRevokedPendingWarning = "macOS revoked Stagehand's Accessibility permission, so Stagehand paused. Some windows couldn't be moved back without it; they return once you allow Stagehand in Privacy & Security > Accessibility again."
    /// Read live, as NSScreen is: visible frames change with the Dock and menu bar. Tests substitute displays.
    var displayArrangementProvider: @MainActor () -> DisplayArrangement = { DisplayArrangement.current() }
    var displayCheckTask: Task<Void, Never>?
    /// Display sets change in steps (clamshell, wake, a cable). Wait this long after
    /// the set changes before giving a new display a space and laying out again.
    var displayCheckDelay: Duration = .seconds(1)
    /// Consecutive checks that found no Desktop identity. The first few repeat
    /// quickly for the unlock case; after that, checks slow down and session
    /// notifications carry the recovery.
    var desktopCheckAttempts = 0
    static let quickDesktopChecks = 6
    /// Checks left at the unlock interval. Unlocking posts a notification, but
    /// WindowServer can keep reporting the lock for a moment after it.
    var unlockDesktopChecks = 0
    static let unlockDesktopCheckCount = 40
    var desktopCheckDelay: Duration {
        if unlockDesktopChecks > 0 { return .milliseconds(50) }
        return desktopCheckAttempts <= Self.quickDesktopChecks ? .milliseconds(500) : .seconds(5)
    }
    var workspaceRestoration = WorkspaceRestoration()
    /// Ribbon places of apps that quit, for the windows of their next launch.
    var relaunchPlaces = RelaunchPlaces()
    var now: () -> Date = Date.init
    var focusHistory = WindowFocusHistory()
    /// Windows that left the ribbon by minimizing. When one returns, it joins next
    /// to the focused window instead of its old place in the ribbon.
    var minimizedWindowIDs: Set<String> = []
    /// Apps whose windows left the layout because they stopped answering. Their
    /// windows stay tracked, so they return to their places when the app answers.
    var setAsidePIDs: Set<pid_t> = []
    var setAsideNotice: String?
    var lastLayoutMilliseconds = 0
    var lastFocusTokenExpired = false
    var lastChangeID = 0
    var activeChange: ActiveChange?
    /// Receives every change's trace as it ends, logged or not.
    var changeTraceSink: ((EndedChangeTrace) -> Void)?
    /// Receives every gesture follow as it ends, logged or not.
    var gestureFollowSink: ((GestureFollowEnded) -> Void)?
    var lastGestureID = 0
    var gestureFollow: GestureFollowStart?
    var settleStart: SettleStart?
    var pointerInteraction: PointerInteraction?
    lazy var focusBorder = FocusBorderController(
        overlays: overlays,
        windowNumber: { [weak self] in self?.windowSystem.windowNumber(for: $0) },
        isDialog: { [weak self] in self?.windowSystem.isDialog(windowID: $0) ?? false }
    )
    var isLayingOutWindows = false
    var preferencesNeedLayout = false
    var isRecordingShortcut = false

    struct PointerInteraction {
        let windowID: String
        let placements: [WindowPlacement]
        var needsLayout: Bool
    }

    /// Whether this model may read and write the user's saved layout.
    enum Persistence: Equatable {
        /// The normal app session.
        case standard
        /// Diagnostic and acceptance runs: they start and pause against
        /// disposable windows and must not replace the real saved layout.
        case ephemeral
    }

    init(
        overlays: any NavigationPresenting = NavigationOverlays(),
        diagnostics: DiagnosticLogger? = nil,
        diagnosticLogURL: URL = DiagnosticLogger.defaultLogURL,
        windowSystem injectedWindowSystem: (any WindowManaging)? = nil,
        input injectedInput: (any InputControlling)? = nil,
        emptySpace injectedEmptySpace: (any EmptySpaceKeyboardHolding)? = nil,
        placeholders injectedPlaceholders: (any ContestedPlaceholderPresenting)? = nil,
        desktopScope: DesktopScope = DesktopScope(),
        focusGate: FocusInputGate = FocusInputGate(),
        ribbonMotion: RibbonMotion = RibbonMotion(),
        pointer: PointerDragTracker = PointerDragTracker(),
        layoutStore: WorkspaceLayoutStore? = nil,
        persistence: Persistence = .standard,
        preferences: UserDefaults = .standard
    ) {
        self.preferences = preferences
        windowSystem = injectedWindowSystem ?? WindowSystem()
        // An injected window system means a test run and an ephemeral model a
        // diagnostic run; neither may read or replace the user's saved layout
        // unless given a store explicitly.
        self.layoutStore = layoutStore
            ?? (injectedWindowSystem == nil && persistence == .standard ? WorkspaceLayoutStore() : nil)
        emptySpace = injectedEmptySpace ?? EmptySpaceKeyboardHolder()
        placeholders = injectedPlaceholders ?? ContestedWindowPlaceholders()
        self.desktopScope = desktopScope
        self.focusGate = focusGate
        self.ribbonMotion = ribbonMotion
        self.pointer = pointer
        self.overlays = overlays
        let shortcutLoad = ShortcutBinding.loadReportingIssues(from: preferences)
        let shortcutBindings = shortcutLoad.bindings
        self.shortcutBindings = shortcutBindings
        input = injectedInput ?? InputController(shortcutBindings: shortcutBindings,
                                                 shortcutLoadIssues: shortcutLoad.issues)
        diagnosticLoggingEnabled = preferences.bool(forKey: PreferenceKey.diagnosticLoggingEnabled)
        self.diagnostics = diagnostics ?? DiagnosticLogger(
            logURL: diagnosticLogURL,
            enabled: preferences.bool(forKey: PreferenceKey.diagnosticLoggingEnabled)
        )
        fileExplorerRequiresNotchHover = preferences.bool(forKey: PreferenceKey.fileExplorerRequiresNotchHover)
        fileExplorerHotCornerEnabled = preferences.object(forKey: PreferenceKey.fileExplorerHotCornerEnabled) as? Bool ?? true
        gesturesEnabled = preferences.object(forKey: PreferenceKey.gesturesEnabled) as? Bool ?? false
        shortcutSwipesEnabled = preferences.bool(forKey: PreferenceKey.shortcutSwipesEnabled)
        reverseShortcutSwipeDirection = preferences.object(forKey: PreferenceKey.reverseShortcutSwipeDirection) as? Bool ?? true
        gap = GapInput.clamped(preferences.object(forKey: PreferenceKey.tileGap) as? Double ?? 8)
        paneGap = GapInput.clamped(preferences.object(forKey: PreferenceKey.paneGap) as? Double ?? 8,
                                   to: GapInput.paneGapBounds)
        linkedRibbons = preferences.bool(forKey: PreferenceKey.linkedRibbons)
        widthPresets = SpaceState.normalizedWidthPresets(
            preferences.array(forKey: PreferenceKey.widthPresets) as? [Double] ?? SpaceState.defaultWidthPresets
        )
        wideParkedEdgeBundleIdentifiers = preferences.stringArray(forKey: PreferenceKey.wideParkedEdgeBundleIdentifiers) ?? []
        wideParkedEdgeWidth = Self.clampedWideParkedEdgeWidth(
            preferences.object(forKey: PreferenceKey.wideParkedEdgeWidth) as? Double ?? Self.defaultWideParkedEdgeWidth
        )
        let defaultBorderColor = Self.savedColor(
            forKey: PreferenceKey.legacyFocusBorderColor,
            in: preferences,
            alpha: BorderView.defaultColor.alphaComponent
        ) ?? BorderView.defaultColor
        focusBorderColors = Self.savedColors(
            forKey: PreferenceKey.focusBorderColors,
            count: WorkspaceState.spaceCount,
            in: preferences,
            alpha: BorderView.defaultColor.alphaComponent
        ) ?? Array(repeating: defaultBorderColor, count: WorkspaceState.spaceCount)
        input.reverseShortcutSwipeDirection = reverseShortcutSwipeDirection
        onTileChangeRefused = { [weak self] refusal in self?.showTileRefusal(refusal) }
        input.onAction = { [weak self] action in self?.navigateFromKeyboard(action) }
        input.onGesture = { [weak self] event in self?.handleGesture(event) }
        overlays.onFocusWindow = { [weak self] id, spaceIndex in
            guard let self else { return }
            if let spaceIndex { self.focusWindow(id, inSpace: spaceIndex) } else { self.focusWindow(id) }
        }
        overlays.onSelectSpace = { [weak self] index in self?.navigate(.goToSpace(index: index)) }
        overlays.onShareWindow = { [weak self] id, index in
            self?.shareMembership(windowID: id, spaceIndex: index)
        }
        overlays.onRemoveWindow = { [weak self] id, spaceIndex in
            guard let self else { return }
            if let spaceIndex {
                self.removeMembership(windowID: id, fromSpaceIndex: spaceIndex)
            } else {
                self.removeMembership(windowID: id)
            }
        }
        overlays.navigationDisplays = { [weak self] in self?.navigationDisplays() ?? [] }
        overlays.spaceBorderColor = { [weak self] index in self?.focusBorderColor(forSpace: index) ?? BorderView.defaultColor }
        placeholders.onClick = { [weak self] id, display in self?.placeholderClicked(windowID: id, on: display) }
        overlays.fileExplorerHotCornerEnabled = fileExplorerHotCornerEnabled
        overlays.canRevealNavigation = { [weak self] in
            guard let self, self.isRunning, !self.isSuspended else { return false }
            return self.desktopScope.refresh() == .home
        }
        pointer.onCarriesDropChanged = { InputController.setHeldClickCarriesDrop($0) }
        // Answered every time: a report made before the trackpad saw the button go down
        // was ignored there, and the tracker reports each press only once.
        input.onDropCheckRequested = { [weak self] in
            guard let self, self.pointer.isDragAndDrop else { return }
            InputController.setHeldClickCarriesDrop(true)
        }
        pointer.onDragAndDropEnded = { [weak self] details in
            self?.diagnostics.record("drag_and_drop_ended", details: details)
        }
        overlays.pointerCarriesDrop = { [weak self] in
            guard let self else { return false }
            return self.pointer.isButtonDown && self.pointer.isDragAndDrop
        }
        overlays.setBorderColor(focusBorderColor)
        updateShortcutHints()
        input.onStatusChange = { [weak self] in self?.updateInputStatus() }
        windowSystem.onChange = { [weak self] in self?.scheduleRefresh() }
        // A new window is what a launch waits for; moves and resizes come in bursts
        // and keep the debounce.
        windowSystem.onWindowCreated = { [weak self] in self?.scheduleRefresh(immediately: true) }
        windowSystem.onApplicationTerminated = { [weak self] pid in
            self?.applicationTerminated(pid: pid)
        }
        windowSystem.onWindowDestroyed = { [weak self] id in
            self?.windowDestroyed(windowID: id)
        }
        windowSystem.onWindowMiniaturized = { [weak self] id in
            self?.windowMiniaturized(windowID: id)
        }
        windowSystem.onWindowDeminiaturized = { [weak self] id in
            self?.windowDeminiaturized(windowID: id)
        }
        windowSystem.onApplicationResponsivenessChange = { [weak self] pid, change, duration in
            self?.applicationResponsivenessChanged(pid: pid, change: change, after: duration)
        }
        windowSystem.onFocusedWindowChange = { [weak self] id in self?.observedFocusChanged(windowID: id) }
        windowSystem.onTitleChange = { [weak self] id, title in self?.windowTitleChanged(windowID: id, title: title) }
        windowSystem.wantsObservedFocus = { [weak self] in
            guard let self else { return false }
            return self.isRunning && !self.isSuspended && !self.changes.isProcessing && self.gestureBase == nil
        }
        windowSystem.wantsFrameChange = { [weak self] in
            guard let self else { return false }
            return self.isRunning && !self.isSuspended && !self.isLayingOutWindows && !self.ribbonMotion.isRunning
                && self.gestureBase == nil && self.focusBorder.windowID != nil
        }
        windowSystem.wantsInventory = { [weak self] in
            guard let self else { return false }
            return !self.changes.isProcessing && !self.ribbonMotion.isRunning && self.gestureBase == nil
        }
        windowSystem.onSheetChange = { [weak self] id in
            // Redraw from the last frame: reading it now would wait on the app mid-animation.
            guard let self, self.isRunning, !self.isSuspended,
                  self.focusBorder.windowID == id, self.state.focusedWindowID == id,
                  let frame = self.focusBorder.frame else { return }
            if self.diagnostics.isEnabled {
                let sheet = self.windowSystem.attachedSheet(windowID: id, over: frame)
                self.diagnostics.record("focused_sheet_changed", details: [
                    "windowID": id,
                    "outline": sheet.map { $0.avoidsOverlay ? "suppressed" : "visible" } ?? "noPlacement"
                ])
            }
            self.updateFocusBorder(windowID: id, frame: frame, refreshShape: false)
        }
        windowSystem.onFrameChange = { [weak self] id, frame in
            guard let self, self.windowSystem.wantsFrameChange?() == true,
                  self.focusBorder.windowID == id, self.state.focusedWindowID == id else { return }
            guard self.desktopScope.refresh() == .home else {
                self.nativeDesktopChanged()
                return
            }
            // Geometry follows native notifications immediately. Corner metadata is
            // refreshed by the coalesced reconciliation after the resize settles.
            self.updateFocusBorder(windowID: id, frame: frame, refreshShape: false)
        }
        windowSystem.onAccessoryActivation = { [weak self] pid in
            guard let self, self.isRunning, !self.isSuspended, let focused = self.focusedWindow,
                  let anchor = self.windowSystem.frame(windowID: focused.id),
                  let bounds = self.availableFrame else { return }
            self.windowSystem.centerCompanionPanel(pid: pid, over: anchor, within: bounds)
        }
        windowSystem.onNativeDesktopChange = { [weak self] in
            self?.nativeDesktopChanged()
        }
        windowSystem.onScreenParametersChange = { [weak self] in
            self?.screenParametersChanged()
        }
        desktopScope.onReadings = { [weak self] readings in self?.recordNativeSpaceReadings(readings) }
        windowSystem.focusDiagnosticsEnabled = diagnosticLoggingEnabled
        if persistence == .standard, injectedWindowSystem == nil {
            mainThreadWatchdog = MainThreadWatchdog { [weak self] waited, activity, measured in
                guard let self else { return }
                let last = self.diagnostics.lastEvent
                self.diagnostics.record("main_thread_stall", details: [
                    "waitedMilliseconds": String(waited),
                    "activity": activity,
                    "lastEvent": last?.name ?? "none",
                    "lastEventAgeMilliseconds": last.map {
                        String(Int((ProcessInfo.processInfo.systemUptime - $0.uptime) * 1_000))
                    } ?? "none",
                    "running": String(self.isRunning),
                    "ribbonMoving": String(self.ribbonMotion.isRunning),
                    "changeRunning": String(self.changes.isProcessing)
                ].merging(measured) { current, _ in current })
            }
            resourceSampler = ResourceSampler { [weak self] name, details in
                // The launch event ages out of a long-running session's log.
                self?.diagnostics.record(name, details: details.merging(BuildIdentity.running.diagnosticDetails) { value, _ in value })
            }
            mainThreadWatchdog?.setEnabled(diagnosticLoggingEnabled)
            resourceSampler?.setEnabled(diagnosticLoggingEnabled)
        }
        ribbonMotion.onStall = { [weak self] in
            self?.diagnostics.record("ribbon_animation_stalled")
        }
        measureGestureFollows()
        refreshLaunchAtLogin()
        focusGate.onNavigationAction = { [weak self] action in self?.navigateFromKeyboard(action) }
        focusGate.setShortcutBindings(shortcutBindings)
        focusGate.setPendingGestureCompletionCheck { InputController.hasPendingGestureCompletion() }
        focusGate.onBeforeKeyboardEvent = { [weak self] in
            guard let self, self.isRunning, !self.isSuspended else { return }
            while let completion = self.input.takePendingGestureCompletion() {
                InputArrival.delivering(completion.arrival) {
                    self.finishGesture(
                        axis: completion.axis,
                        displacement: completion.displacement,
                        velocity: completion.velocity,
                        recognizerAction: completion.recognizerAction,
                        mode: completion.mode
                    )
                }
            }
        }
        focusGate.onAvailabilityChanged = { [weak self] in self?.updateInputStatus() }
        (input as? InputController)?.navigationChordsHandledByTap = { [weak self] in self?.focusGate.isAvailable ?? false }
        focusGate.onInputDiscarded = { [weak self] count in
            self?.diagnostics.record("held_input_discarded", details: ["eventCount": String(count)])
            self?.warning = "Stagehand couldn't confirm the new window, so it did not send \(count) buffered key \(count == 1 ? "event" : "events"). Check your last input."
            NSSound.beep()
        }
        // The gate has already dropped any held keys, the only thing the deadline
        // protects. The switch itself keeps going: an expired timer means the system
        // was slow, not that Stagehand lost track of its windows.
        focusGate.onTransferExpired = { [weak self] token in
            guard let self else { return }
            self.expiredTokens.insert(token)
            self.diagnostics.record("input_transfer_expired", details: [
                "token": String(token),
                "changeRunning": String(self.changes.isProcessing)
            ])
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemWillSleep() }
        }
        // Unlocking the screen posts no NSWorkspace notification. Without this, a
        // long lock leaves resume to the 5 s backoff check.
        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenUnlocked() }
        }
        lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.desktopScope.invalidate()
                self?.diagnostics.record("screen_locked", details: [
                    "running": String(self?.isRunning ?? false)
                ])
            }
        }
        self.diagnostics.record("session_started", details: BuildIdentity.running.diagnosticDetails.merging([
            "pid": String(ProcessInfo.processInfo.processIdentifier),
            "bootTime": BuildIdentity.bootTime()?.ISO8601Format() ?? "unknown"
        ]) { current, _ in current })
        refreshPermissions()
        startAccessibilityMonitor()
    }

    var expiredTokens: Set<UInt64> = []

    var focusedWindow: WindowRecord? { windows.first { $0.id == state.focusedWindowID } }
}
