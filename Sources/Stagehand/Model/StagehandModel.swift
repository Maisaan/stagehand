import AppKit
import Combine
import StagehandCore
import StagehandPlatform

@MainActor
final class StagehandModel: ObservableObject {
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
    @Published var linkedRibbons: Bool {
        didSet { preferences.set(linkedRibbons, forKey: PreferenceKey.linkedRibbons) }
    }
    @Published var widthPresets: [Double] {
        didSet {
            let normalized = SpaceState.normalizedWidthPresets(widthPresets)
            if normalized != widthPresets { widthPresets = normalized; return }
            preferences.set(widthPresets, forKey: PreferenceKey.widthPresets)
        }
    }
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
    let pointer: PointerDragTracker
    var presentationFrames: [String: CGRect]?
    var gestureBase: [String: CGRect]? {
        didSet { gesturePreviewCache = nil }
    }
    var gesturePreviewCache: (displacement: Double, frames: [String: CGRect])?
    var gesturePrepared: Set<String> = []
    var gestureUnwritable: Set<String> = []
    var gestureSharedEdgeSnaps: Set<String> = []
    let placeholders: any ContestedPlaceholderPresenting
    var contestedHolders: [String: DisplayID] = [:]
    var placeholderFrames: [DisplayID: [String: CGRect]] = [:]
    var contestedHolderTrigger = ContestedHolderTrigger.layout
    var contestedPointerDisplays: [Display] = []
    var contestedPointerDisplay: DisplayID?
    var managedDisplays: ManagedDisplays?
    var managedDisplayNumbers: [DisplayID: CGDirectDisplayID] = [:]
    var pointerLocationProvider: @MainActor () -> CGPoint = {
        AccessibilityCoordinates.flipped(NSEvent.mouseLocation, primaryTop: NSScreen.screens.first?.frame.maxY ?? 0)
    }
    var gestureAxis: GestureAxis?
    var motionWrittenPositions: [String: CGPoint] = [:]
    var motionBackingScaleFactor: CGFloat = 1
    let emptySpace: any EmptySpaceKeyboardHolding
    var refreshTask: Task<Void, Never>?
    var recoveryWatchTokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    var recoveryWatchTask: Task<Void, Never>?
    var startAfterRecovery = false
    static let lastSessionEndKey = "StagehandLastSessionEnd"
    var lastSessionEnd: String? { preferences.string(forKey: Self.lastSessionEndKey) }
    var refreshGeneration = 0
    var refreshScanningGeneration: Int?
    var refreshRescanRequested = false
    var refreshImmediateGeneration: Int?
    var refreshForceLayout = false
    var resumeRefreshBegan: TimeInterval?
    var refreshRetryLimit = 60
    var refreshStaleScanFallback = 3
    let layoutStore: WorkspaceLayoutStore?
    let preferences: UserDefaults
    var layoutSaveTask: Task<Void, Never>?
    var savedLayoutConsidered = false
    var observedFocusTask: Task<Void, Never>?
    let changes = ChangeQueue<PendingChange>()
    var frameMemory = FrameMemory()
    var preferredHeights: [String: CGFloat] = [:] {
        didSet { if isRunning, preferredHeights != oldValue { scheduleLayoutSave() } }
    }
    var learnedMinimumWidths: [String: CGFloat] = [:]
    var learnedMinimumHeights: [String: CGFloat] = [:]
    var onTileChangeRefused: ((TileRefusal) -> Void)?
    var lastTransition = Date.distantPast
    var automaticResumeTask: Task<Void, Never>?
    var automaticResumeAttempted = false
    var recoveryInProgress = false
    var desktopCheckTask: Task<Void, Never>?
    var sleepObserver: NSObjectProtocol?
    var unlockObserver: NSObjectProtocol?
    var lockObserver: NSObjectProtocol?
    var mainThreadWatchdog: MainThreadWatchdog?
    var resourceSampler: ResourceSampler?
    var accessibilityMonitorTask: Task<Void, Never>?
    var accessibilityPollInterval: Duration = .seconds(2)
    static let accessibilityRevokedWarning = "macOS revoked Stagehand's Accessibility permission, so Stagehand paused and restored your windows. Allow Stagehand in Privacy & Security > Accessibility, then press Start."
    static let accessibilityRevokedPendingWarning = "macOS revoked Stagehand's Accessibility permission, so Stagehand paused. Some windows couldn't be moved back without it; they return once you allow Stagehand in Privacy & Security > Accessibility again."
    var displayArrangementProvider: @MainActor () -> DisplayArrangement = { DisplayArrangement.current() }
    var displayCheckTask: Task<Void, Never>?
    var displayCheckDelay: Duration = .seconds(1)
    var desktopCheckAttempts = 0
    static let quickDesktopChecks = 6
    var unlockDesktopChecks = 0
    static let unlockDesktopCheckCount = 40
    var desktopCheckDelay: Duration {
        if unlockDesktopChecks > 0 { return .milliseconds(50) }
        return desktopCheckAttempts <= Self.quickDesktopChecks ? .milliseconds(500) : .seconds(5)
    }
    var workspaceRestoration = WorkspaceRestoration()
    var relaunchPlaces = RelaunchPlaces()
    var now: () -> Date = Date.init
    var focusHistory = WindowFocusHistory()
    var minimizedWindowIDs: Set<String> = []
    var setAsidePIDs: Set<pid_t> = []
    var setAsideNotice: String?
    var lastLayoutMilliseconds = 0
    var lastFocusTokenExpired = false
    var lastChangeID = 0
    var activeChange: ActiveChange?
    var changeTraceSink: ((EndedChangeTrace) -> Void)?
    var gestureFollowSink: ((GestureFollowEnded) -> Void)?
    var lastGestureID = 0
    var gestureFollow: GestureFollowStart?
    var settleStart: SettleStart?
    var pointerInteraction: PointerInteraction?
    lazy var focusBorder = FocusBorderController(
        overlays: overlays,
        windowNumber: { [weak self] in self?.windowSystem.windowNumber(for: $0) },
        isDialog: { [weak self] in self?.windowSystem.isDialog(windowID: $0) ?? false },
        reportSquareWindow: { [weak self] windowID, size in
            self?.recordSquareWindowCorner(windowID: windowID, size: size)
        }
    )
    var isLayingOutWindows = false
    var preferencesNeedLayout = false
    var isRecordingShortcut = false

    struct PointerInteraction {
        let windowID: String
        let placements: [WindowPlacement]
        var needsLayout: Bool
    }

    enum Persistence: Equatable {
        case standard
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
        let loggingEnabled = preferences.bool(forKey: PreferenceKey.diagnosticLoggingEnabled)
        diagnosticLoggingEnabled = loggingEnabled
        self.diagnostics = diagnostics ?? DiagnosticLogger(logURL: diagnosticLogURL, enabled: loggingEnabled)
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
        wireNavigation()
        wireWindowLifecycle()
        wireWindowObservation()
        if persistence == .standard, injectedWindowSystem == nil {
            startMainThreadMonitors()
        }
        ribbonMotion.onStall = { [weak self] in
            self?.diagnostics.record("ribbon_animation_stalled")
        }
        measureGestureFollows()
        refreshLaunchAtLogin()
        wireFocusGate(shortcutBindings: shortcutBindings)
        observeSessionNotifications()
        self.diagnostics.record("session_started", details: BuildIdentity.running.diagnosticDetails.merging([
            "pid": String(ProcessInfo.processInfo.processIdentifier),
            "bootTime": BuildIdentity.bootTime()?.ISO8601Format() ?? "unknown"
        ]) { current, _ in current })
        refreshPermissions()
        startAccessibilityMonitor()
    }

    var expiredTokens: Set<UInt64> = []

    var isManaging: Bool { isRunning && !isSuspended }

    var focusedWindow: WindowRecord? { windows.first { $0.id == state.focusedWindowID } }
}
