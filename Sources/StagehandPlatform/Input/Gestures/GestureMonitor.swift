import AppKit
import Darwin
import os
import StagehandCore

@MainActor
final class GestureMonitor {
    static let disablePreferenceKey = "StagehandDisableTrackpadGestures"
    private static let heldDragPointsPerPadWidthPreferenceKey = "StagehandHeldDragPointsPerPadWidth"
    private static let defaultHeldDragDisplayWidths = 1.25

    var onGesture: ((GestureNavigationEvent) -> Void)?
    var onDropCheckRequested: (() -> Void)?
    var onFailure: ((String) -> Void)?
    private(set) var isRunning = false
    private var dataFailure: String?
    private var framework: UnsafeMutableRawPointer?
    private var device: UnsafeMutableRawPointer?
    private var unregister: (@convention(c) (UnsafeMutableRawPointer, ContactCallback) -> Void)?
    private var stopDevice: (@convention(c) (UnsafeMutableRawPointer) -> Void)?
    private var scrollTap: EventTapThread?
    private var generation: UInt64 = 0

    func start(fingerCount: Int, unmodifiedEnabled: Bool, shortcutEnabled: Bool,
               shortcutBindings: [ShortcutBinding], reverseShortcutDirection: Bool) -> String? {
        guard !isRunning else { return nil }
        if UserDefaults.standard.bool(forKey: Self.disablePreferenceKey) {
            return "Trackpad gestures are turned off by the \(Self.disablePreferenceKey) setting. Keyboard shortcuts still work."
        }
        if let dataFailure { return dataFailure }
        guard AXIsProcessTrusted() else { return "Allow Stagehand in Accessibility settings to use gestures." }
        guard rawContactLayoutMatches() else {
            return "This version of macOS does not expose trackpad data Stagehand can use. Keyboard shortcuts still work."
        }
        guard installScrollTap() else { return "Gesture navigation couldn't start. Re-enable Accessibility for Stagehand, then try again." }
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
        let heldDragPointsPerPadWidth = Self.heldDragPointsPerPadWidth()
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
                    self?.deliverPendingEvents(generation: activeGeneration)
                }
            }
        }
        register(device, contactCallback)
        isRunning = true
        startDevice(device, 0)
        return nil
    }

    private static func heldDragPointsPerPadWidth() -> Double {
        (UserDefaults.standard.object(forKey: heldDragPointsPerPadWidthPreferenceKey) as? Double)
            ?? defaultHeldDragDisplayWidths * Double(CGDisplayBounds(CGMainDisplayID()).width)
    }

    private func deliverPendingEvents(generation activeGeneration: UInt64) {
        guard isRunning, generation == activeGeneration else { return }
        let (events, failure) = gestureCallbackState.withLock { state in
            state.deliveryScheduled = false
            return (state.pendingEvents.drain(), state.failure)
        }
        for (event, arrival) in events {
            guard isRunning, generation == activeGeneration else { return }
            InputArrival.delivering(arrival) { onGesture?(event) }
            if case .ended = event {
                gestureCallbackState.withLock { $0.pendingEvents.completionDelivered() }
            }
        }
        if let failure, isRunning, generation == activeGeneration {
            dataFailure = failure
            stop()
            onFailure?(failure)
        }
    }

    func stop() {
        if traceGestures, isRunning { NSLog("[DEBUG-gesture] monitor stopped") }
        gestureCallbackState.withLock { $0 = GestureCallbackState() }
        generation &+= 1
        let wasRunning = isRunning
        isRunning = false
        if wasRunning { onGesture?(.cancelled) }
        if let device, wasRunning {
            unregister?(device, contactCallback)
            stopDevice?(device)
        }
        removeScrollTap()
    }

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

    nonisolated static func hasPendingGestureCompletion() -> Bool {
        gestureCallbackState.withLock { $0.enabled && $0.pendingEvents.hasCompletion }
    }

    nonisolated static func setHeldClickCarriesDrop(_ carries: Bool) {
        gestureCallbackState.withLock { $0.setHeldClickCarriesDrop(carries) }
    }

    nonisolated static func withheldDockControlEventCount() -> Int {
        gestureCallbackState.withLock { $0.withheldDockControlEvents }
    }

    nonisolated static func appInputLeakSummary() -> String {
        gestureCallbackState.withLock { $0.appInputLeaks.summary }
    }

    nonisolated static func heldClickTravel() -> Double {
        gestureCallbackState.withLock { $0.heldClickTravel }
    }

    nonisolated static func syntheticPointerEventCount() -> Int {
        gestureCallbackState.withLock { $0.syntheticStats.posts }
    }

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
        guard let scrollTap = EventTapThread.startAppInputTap() else { return false }
        self.scrollTap = scrollTap
        return true
    }

    private func removeScrollTap() {
        scrollTap?.stop()
        scrollTap = nil
    }
}
