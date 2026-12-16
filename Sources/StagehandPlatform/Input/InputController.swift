import AppKit
import Carbon
import StagehandCore

@MainActor
public final class InputController {
    public var onAction: ((NavigationAction) -> Void)?
    public var onGesture: ((GestureNavigationEvent) -> Void)?
    public var onStatusChange: (() -> Void)?
    public var onDropCheckRequested: (() -> Void)?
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

    private var isRunning = false
    private var eventHandler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private var hotKeyActions = HotKeyActionTable()
    private var shortcutIssues: [String] = []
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
            guard result == noErr, identifier.signature == EventMarker.hotKeySignature else { return OSStatus(eventNotHandledErr) }
            let controller = Unmanaged<InputController>.fromOpaque(context).takeUnretainedValue()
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
            let result = RegisterEventHotKey(binding.key, binding.modifiers, EventHotKeyID(signature: EventMarker.hotKeySignature, id: id), GetApplicationEventTarget(), 0, &ref)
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

    public func takePendingGestureCompletion() -> GestureNavigationCompletion? {
        gestures.takePendingGestureCompletion()
    }

    nonisolated public static func setHeldClickCarriesDrop(_ carries: Bool) {
        GestureMonitor.setHeldClickCarriesDrop(carries)
    }

    nonisolated public static func withheldDockControlEventCount() -> Int {
        GestureMonitor.withheldDockControlEventCount()
    }

    nonisolated public static func appInputLeakSummary() -> String {
        GestureMonitor.appInputLeakSummary()
    }

    nonisolated public static func heldClickTravel() -> Double {
        GestureMonitor.heldClickTravel()
    }

    nonisolated public static func syntheticPointerEventCount() -> Int {
        GestureMonitor.syntheticPointerEventCount()
    }

    nonisolated public static func syntheticPointerStats(reset: Bool) -> SyntheticPointerStats {
        GestureMonitor.syntheticPointerStats(reset: reset)
    }

    nonisolated public static var syntheticPointerTag: Int64 { EventMarker.syntheticPointer }

    nonisolated public static func hasPendingGestureCompletion() -> Bool {
        GestureMonitor.hasPendingGestureCompletion()
    }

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
}
