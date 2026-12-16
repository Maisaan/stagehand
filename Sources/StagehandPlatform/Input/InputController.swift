import AppKit
import Carbon
import StagehandCore

@MainActor
public final class InputController {
    public var onAction: ((NavigationAction) -> Void)?
    public var onGesture: ((GestureNavigationEvent) -> Void)?
    public var onStatusChange: (() -> Void)?
    /// Called when fingers land beside a held click. Answer with `setHeldClickCarriesDrop`.
    public var onDropCheckRequested: (() -> Void)?
    /// Answers whether the keyboard tap is consuming navigation chords right now. While it
    /// is, the tap dispatches those actions itself and Carbon must not dispatch them again.
    public var navigationChordsHandledByTap: (() -> Bool)?
    public var gesturesEnabled = false {
        didSet { if isRunning && oldValue != gesturesEnabled { updateGestures() } }
    }
    public var shortcutSwipesEnabled = false {
        didSet { if isRunning && oldValue != shortcutSwipesEnabled { updateGestures() } }
    }
    public var reverseShortcutSwipeDirection = true {
        didSet { if isRunning && oldValue != reverseShortcutSwipeDirection { updateGestures() } }
    }
    public private(set) var issues: [String] = []

    static let navigationGestureFingerCount = 3
    /// `defaults write com.example.Stagehand StagehandDisableTrackpadGestures -bool YES` keeps
    /// the private MultitouchSupport framework from loading, as a recovery switch after a
    /// macOS update.

    private var isRunning = false
    private var eventHandler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private var hotKeyActions = HotKeyActionTable()
    private var shortcutIssues: [String] = []
    /// Saved shortcuts that load turned off. Cleared once the user saves a new set.
    private var shortcutLoadIssues: [String]
    private var shortcutBindings: [ShortcutBinding]
    private var shortcutCaptureActive = false
    private let gestures = GestureMonitor()
    private var wakeObserver: NSObjectProtocol?

    public init(shortcutBindings: [ShortcutBinding], shortcutLoadIssues: [String] = []) {
        self.shortcutBindings = shortcutBindings
        self.shortcutLoadIssues = shortcutLoadIssues
        gestures.onFailure = { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.updateGestures()
        }
    }

    isolated deinit {
        onStatusChange = nil
        stop()
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        observeWake()
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let received = ProcessInfo.processInfo.systemUptime
            var identifier = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard result == noErr, identifier.signature == 0x53544748 else { return OSStatus(eventNotHandledErr) }
            let controller = Unmanaged<InputController>.fromOpaque(context).takeUnretainedValue()
            // Carbon delivers this handler on the application event loop.
            MainActor.assumeIsolated {
                guard let action = controller.hotKeyActions.action(for: identifier.id) else { return }
                let tapHandles = controller.navigationChordsHandledByTap?() ?? false
                guard InputController.shouldDispatchHotKey(action, tapHandlesNavigation: tapHandles) else { return }
                let arrival = InputArrival(source: .hotKeyCallback, eventUptime: nil, receivedUptime: received)
                InputArrival.delivering(arrival) { controller.onAction?(action) }
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard status == noErr else {
            shortcutIssues = ["Stagehand couldn't register its keyboard shortcuts. Error \(status)."]
            updateGestures()
            return
        }
        registerHotKeys()
    }

    /// Stagehand command chords always pass through the tap, so Carbon owns them. Every
    /// other chord is consumed by the tap whenever it is available, which is the only time
    /// the same press could reach both paths.
    static func shouldDispatchHotKey(_ action: NavigationAction, tapHandlesNavigation: Bool) -> Bool {
        if action.isStagehandCommand { return true }
        return !tapHandlesNavigation
    }

    public func setShortcutBindings(_ bindings: [ShortcutBinding]) {
        shortcutBindings = bindings
        shortcutLoadIssues = []
        if eventHandler != nil { registerHotKeys() }
    }

    public func setShortcutCaptureActive(_ active: Bool) {
        guard shortcutCaptureActive != active else { return }
        shortcutCaptureActive = active
        if eventHandler != nil { registerHotKeys() }
    }

    private func registerHotKeys() {
        for hotKey in hotKeys { UnregisterEventHotKey(hotKey) }
        hotKeys.removeAll()
        hotKeyActions.removeAll()
        shortcutIssues.removeAll()
        guard !shortcutCaptureActive else {
            updateGestures()
            return
        }
        for binding in shortcutBindings.filter(\.isEnabled) {
            let id = hotKeyActions.nextID()
            var ref: EventHotKeyRef?
            let result = RegisterEventHotKey(binding.key, binding.modifiers, EventHotKeyID(signature: 0x53544748, id: id), GetApplicationEventTarget(), 0, &ref)
            if result == noErr, let ref {
                hotKeys.append(ref)
                hotKeyActions.assign(binding.action, to: id)
            } else {
                shortcutIssues.append("\(binding.label) isn't available because another app may already use it. Error \(result).")
            }
        }
        updateGestures()
    }

    public func stop() {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        gestures.stop()
        for hotKey in hotKeys { UnregisterEventHotKey(hotKey) }
        hotKeys.removeAll()
        hotKeyActions.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        isRunning = false
        shortcutIssues = []
        issues = []
        onStatusChange?()
    }

    /// Gestures can stop arriving after sleep. Rebuild the monitor with a fresh device.
    private func observeWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.gestures.stop()
                self.gestures.invalidateDevice()
                self.updateGestures()
            }
        }
    }

    /// Call before routing a physical keyboard event. The caller must resolve the gesture
    /// and begin any focus transfer synchronously, leaving activation to queued work.
    public func takePendingGestureCompletion() -> GestureNavigationCompletion? {
        gestures.takePendingGestureCompletion()
    }

    /// Whether the held left button carries a drag-and-drop. Swipes beside a held click
    /// that does take fewer fingers. Safe from any thread.
    nonisolated public static func setHeldClickCarriesDrop(_ carries: Bool) {
        GestureMonitor.setHeldClickCarriesDrop(carries)
    }

    /// Dock gesture events withheld beside a held click since gestures last started.
    nonisolated public static func withheldDockControlEventCount() -> Int {
        GestureMonitor.withheldDockControlEventCount()
    }

    /// Scroll and gesture events passed to apps around owned sequences, for the log.
    nonisolated public static func appInputLeakSummary() -> String {
        GestureMonitor.appInputLeakSummary()
    }

    /// How far held-click fingers have moved since gestures last started, in trackpad widths.
    nonisolated public static func heldClickTravel() -> Double {
        GestureMonitor.heldClickTravel()
    }

    /// Pointer drags Stagehand posted for a held click since gestures last started.
    nonisolated public static func syntheticPointerEventCount() -> Int {
        GestureMonitor.syntheticPointerEventCount()
    }

    /// How Stagehand's pointer moves for a held click went; `reset` clears the maxima.
    nonisolated public static func syntheticPointerStats(reset: Bool) -> SyntheticPointerStats {
        GestureMonitor.syntheticPointerStats(reset: reset)
    }

    /// The source user data on pointer events Stagehand posts.
    nonisolated public static var syntheticPointerTag: Int64 { StagehandPlatform.syntheticPointerTag }


    /// Safe from any thread, for the keyboard tap's routing decision. Gesture state is
    /// process-wide, so this does not need the controller instance.
    nonisolated public static func hasPendingGestureCompletion() -> Bool {
        GestureMonitor.hasPendingGestureCompletion()
    }

    /// Cancel a preview without rearming its still-held contacts. The caller owns
    /// geometry cleanup; this only prevents a later release from navigating again.
    public func cancelGestureSequence() {
        gestures.cancelGestureSequence()
    }

    private func updateGestures() {
        gestures.stop()
        issues = shortcutLoadIssues + shortcutIssues
        if gesturesEnabled || shortcutSwipesEnabled {
            issues += Self.nativeGestureConflicts()
            gestures.onGesture = { [weak self] event in
                guard let self else { return }
                if let onGesture = self.onGesture { onGesture(event) }
                else if case .ended(_, _, let action?, _) = event { self.onAction?(action) }
            }
            gestures.onDropCheckRequested = { [weak self] in self?.onDropCheckRequested?() }
            if let issue = gestures.start(
                fingerCount: Self.navigationGestureFingerCount,
                unmodifiedEnabled: gesturesEnabled,
                shortcutEnabled: shortcutSwipesEnabled,
                shortcutBindings: shortcutBindings,
                reverseShortcutDirection: reverseShortcutSwipeDirection
            ) { issues.append(issue) }
        }
        onStatusChange?()
    }

    /// macOS does not publish an API for these bindings. These preferences are hints only;
    /// System Settings > Trackpad > More Gestures is authoritative. Nothing is written.
    public static func nativeGestureConflicts() -> [String] {
        let domains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
        let keys = [("TrackpadThreeFingerHorizSwipeGesture", "horizontal"), ("TrackpadThreeFingerVertSwipeGesture", "vertical")]
        var result: [String] = []
        for (key, direction) in keys {
            let values = domains.compactMap { domain -> Int? in
                (CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? NSNumber)?.intValue
            }
            // Horizontal: 1 is "Swipe between pages" with three fingers, 2 is "Swipe between
            // full-screen applications". Vertical: nonzero is Mission Control / App Expose.
            // These values are observed, not documented.
            if direction == "horizontal", values.contains(1) {
                result.append("macOS already uses a three-finger horizontal swipe to move between pages. Set Swipe between pages to two fingers or off in System Settings > Trackpad > More Gestures.")
            } else if values.contains(where: { $0 != 0 }) {
                result.append("macOS already uses a three-finger \(direction) gesture. Set it to four fingers in System Settings > Trackpad > More Gestures.")
            } else if values.isEmpty {
                result.append("Check System Settings > Trackpad > More Gestures for a three-finger \(direction) conflict. macOS did not report this setting.")
            }
        }
        return result
    }
}

struct HotKeyActionTable {
    private var lastID: UInt32 = 0
    private var actions: [UInt32: NavigationAction] = [:]

    mutating func nextID() -> UInt32 {
        lastID = lastID == .max ? 1 : lastID + 1
        return lastID
    }

    mutating func assign(_ action: NavigationAction, to id: UInt32) {
        actions[id] = action
    }

    mutating func removeAll() {
        actions.removeAll()
    }

    func action(for id: UInt32) -> NavigationAction? {
        actions[id]
    }
}
