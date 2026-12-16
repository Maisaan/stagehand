import AppKit
import Darwin
import os
import StagehandCore

@MainActor
final class GestureMonitor {
    /// Hidden preference that keeps the private framework from being loaded at all.
    static let disablePreferenceKey = "StagehandDisableTrackpadGestures"

    var onGesture: ((GestureNavigationEvent) -> Void)?
    /// Called on main when fingers land beside a held click: check whether it carries a
    /// drag-and-drop and answer with `setHeldClickCarriesDrop`.
    var onDropCheckRequested: (() -> Void)?
    /// Called on main after corrupt frames turned gestures off. `start()` keeps returning
    /// the message for the rest of the process.
    var onFailure: ((String) -> Void)?
    private(set) var isRunning = false
    private var dataFailure: String?
    private var framework: UnsafeMutableRawPointer?
    private var device: UnsafeMutableRawPointer?
    private var unregister: (@convention(c) (UnsafeMutableRawPointer, ContactCallback) -> Void)?
    private var stopDevice: (@convention(c) (UnsafeMutableRawPointer) -> Void)?
    private var scrollTap: InputTapThread?
    private var generation: UInt64 = 0

    func start(fingerCount: Int = 4, unmodifiedEnabled: Bool, shortcutEnabled: Bool,
               shortcutBindings: [ShortcutBinding], reverseShortcutDirection: Bool) -> String? {
        guard !isRunning else { return nil }
        if UserDefaults.standard.bool(forKey: Self.disablePreferenceKey) {
            return "Trackpad gestures are turned off by the \(Self.disablePreferenceKey) setting. Keyboard shortcuts still work."
        }
        if let dataFailure { return dataFailure }
        guard AXIsProcessTrusted() else { return "Allow Stagehand in Accessibility settings to use gestures." }
        guard MemoryLayout<RawContact>.stride == rawContactStride,
              MemoryLayout<RawContact>.offset(of: \.normalized) == rawContactNormalizedOffset,
              MemoryLayout<RawContact>.offset(of: \.absolute) == rawContactAbsoluteOffset else {
            return "This version of macOS does not expose trackpad data Stagehand can use. Keyboard shortcuts still work."
        }
        guard installScrollTap() else { return "Gesture navigation couldn't start. Re-enable Accessibility for Stagehand, then try again." }
        // Keep the framework loaded for process lifetime: a late framework callback must never
        // jump into unloaded code. Only one built-in trackpad is in scope for the MVP.
        if framework == nil { framework = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW | RTLD_LOCAL) }
        guard let framework,
              let createSymbol = dlsym(framework, "MTDeviceCreateDefault"),
              let registerSymbol = dlsym(framework, "MTRegisterContactFrameCallback"),
              let unregisterSymbol = dlsym(framework, "MTUnregisterContactFrameCallback"),
              let startSymbol = dlsym(framework, "MTDeviceStart"),
              let stopSymbol = dlsym(framework, "MTDeviceStop") else {
            removeScrollTap()
            return "Gesture navigation isn't available on this version of macOS. Keyboard shortcuts still work."
        }
        let create = unsafeBitCast(createSymbol, to: (@convention(c) () -> UnsafeMutableRawPointer?).self)
        let register = unsafeBitCast(registerSymbol, to: (@convention(c) (UnsafeMutableRawPointer, ContactCallback) -> Void).self)
        let startDevice = unsafeBitCast(startSymbol, to: (@convention(c) (UnsafeMutableRawPointer, Int32) -> Void).self)
        unregister = unsafeBitCast(unregisterSymbol, to: (@convention(c) (UnsafeMutableRawPointer, ContactCallback) -> Void).self)
        stopDevice = unsafeBitCast(stopSymbol, to: (@convention(c) (UnsafeMutableRawPointer) -> Void).self)
        guard let device = self.device ?? create() else {
            removeScrollTap()
            return "Stagehand couldn't find a built-in trackpad. Keyboard shortcuts still work."
        }
        self.device = device
        // Pointer distance for one trackpad width when Stagehand moves the pointer for a
        // held click. Hidden preference StagehandHeldDragPointsPerPadWidth, else 1.25
        // widths of the main display.
        let heldDragPointsPerPadWidth = (UserDefaults.standard.object(forKey: "StagehandHeldDragPointsPerPadWidth") as? Double)
            ?? 1.25 * Double(CGDisplayBounds(CGMainDisplayID()).width)
        let activeGeneration = generation
        gestureCallbackState.withLock { state in
            state = GestureCallbackState()
            state.recognizer = NavigationGestureRecognizer(fingerCount: fingerCount)
            state.enabled = true
            state.unmodifiedEnabled = unmodifiedEnabled
            state.shortcutEnabled = shortcutEnabled
            state.shortcutBindings = shortcutBindings
            state.reverseShortcutDirection = reverseShortcutDirection
            state.heldDragPointsPerPadWidth = heldDragPointsPerPadWidth
            state.requestDropCheck = { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRunning, self.generation == activeGeneration else { return }
                    self.onDropCheckRequested?()
                }
            }
            state.scheduleDelivery = { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRunning, self.generation == activeGeneration else { return }
                    let (events, failure) = gestureCallbackState.withLock { state in
                        state.deliveryScheduled = false
                        return (state.pendingEvents.drainWithArrivals(), state.failure)
                    }
                    for (event, arrival) in events {
                        guard self.isRunning, self.generation == activeGeneration else { return }
                        InputArrival.delivering(arrival) { self.onGesture?(event) }
                        // The handoff ran synchronously and began its transfer if it navigated.
                        // Only now may the keyboard tap stop treating this release as pending.
                        if case .ended = event {
                            gestureCallbackState.withLock { $0.pendingEvents.completionDelivered() }
                        }
                    }
                    if let failure, self.isRunning, self.generation == activeGeneration {
                        self.dataFailure = failure
                        self.stop()
                        self.onFailure?(failure)
                    }
                }
            }
        }
        register(device, contactCallback)
        isRunning = true
        startDevice(device, 0)
        return nil
    }

    func stop() {
        if traceGestures, isRunning { NSLog("[DEBUG-gesture] monitor stopped") }
        gestureCallbackState.withLock { $0 = GestureCallbackState() }
        generation &+= 1
        let wasRunning = isRunning
        isRunning = false
        // Deliver cancellation synchronously before changing settings or dropping queued phases.
        if wasRunning { onGesture?(.cancelled) }
        if let device, wasRunning {
            unregister?(device, contactCallback)
            stopDevice?(device)
        }
        // Keep one default-device reference for process lifetime. Releasing a device while
        // its private dequeue thread exits can race the framework's own final release.
        // Reuse this handle on restart instead of allocating/leaking one per preference edit.
        removeScrollTap()
    }

    /// After sleep the framework's device handle may stop delivering frames. Forget it so
    /// the next start creates a fresh one. The old handle is intentionally not released
    /// (see `stop()`); one leaked reference per wake is the price of not racing the
    /// framework's dequeue thread.
    func invalidateDevice() {
        guard !isRunning else { return }
        device = nil
    }

    func takePendingGestureCompletion() -> GestureNavigationCompletion? {
        guard isRunning else { return nil }
        return gestureCallbackState.withLock { state in
            guard state.enabled else { return nil }
            return state.pendingEvents.takeCompletion()
        }
    }

    /// Safe from any thread. The keyboard tap uses it to hold typing that follows a release
    /// whose main-queue delivery has not run yet.
    nonisolated static func hasPendingGestureCompletion() -> Bool {
        gestureCallbackState.withLock { $0.enabled && $0.pendingEvents.hasCompletion }
    }

    /// Whether the held left button carries a drag-and-drop. Safe from any thread.
    nonisolated static func setHeldClickCarriesDrop(_ carries: Bool) {
        gestureCallbackState.withLock { $0.setHeldClickCarriesDrop(carries) }
    }

    /// Dock gesture events withheld beside a held click since gestures last started.
    nonisolated static func withheldDockControlEventCount() -> Int {
        gestureCallbackState.withLock { $0.withheldDockControlEvents }
    }

    /// What the input tap passed to apps around owned sequences since gestures last started.
    nonisolated static func appInputLeakSummary() -> String {
        gestureCallbackState.withLock { $0.appInputLeaks.summary }
    }

    /// How far held-click fingers have moved since gestures last started, in trackpad widths.
    nonisolated static func heldClickTravel() -> Double {
        gestureCallbackState.withLock { $0.heldClickTravel }
    }

    /// Pointer drags Stagehand posted for a held click since gestures last started.
    nonisolated static func syntheticPointerEventCount() -> Int {
        gestureCallbackState.withLock { $0.syntheticStats.posts }
    }

    /// How Stagehand's pointer moves went; `reset` clears the maxima for the next press.
    nonisolated static func syntheticPointerStats(reset: Bool) -> SyntheticPointerStats {
        gestureCallbackState.withLock { state in
            let stats = state.syntheticStats
            if reset {
                state.syntheticStats.longestFrameGapMilliseconds = 0
                state.syntheticStats.slowestPostMicroseconds = 0
            }
            return stats
        }
    }

    func cancelGestureSequence() {
        if traceGestures { NSLog("[DEBUG-gesture] sequence interrupted by app") }
        gestureCallbackState.withLock { state in
            state.recognizer.cancelUntilLift()
            state.pendingEvents.removeAll()
        }
    }

    private func installScrollTap() -> Bool {
        let scrollTap = InputTapThread()
        guard scrollTap.start() else { return false }
        self.scrollTap = scrollTap
        return true
    }

    private func removeScrollTap() {
        scrollTap?.stop()
        scrollTap = nil
    }
}
