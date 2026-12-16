import AppKit
import os

/// Event types the input tap filters: scroll wheel plus the gesture family AppKit turns
/// into `touches*WithEvent`, `swipe(with:)`, and begin/end gesture. Core Graphics has no
/// public names for the gesture types; the raw values are `NSEvent.EventType`'s.
let suppressibleEventTypeMask: CGEventMask = [
    CGEventType.scrollWheel.rawValue,
    UInt32(NSEvent.EventType.beginGesture.rawValue),
    UInt32(NSEvent.EventType.endGesture.rawValue),
    UInt32(NSEvent.EventType.gesture.rawValue),
    UInt32(NSEvent.EventType.swipe.rawValue),
    dockControlEventType,
    // Passed through untouched; seen only to tell real pointer drags from Stagehand's own.
    CGEventType.leftMouseDragged.rawValue
].reduce(0) { $0 | (CGEventMask(1) << CGEventMask($1)) }

/// kCGSEventDockControl: the events WindowServer sends the Dock for its trackpad gestures,
/// including the swipe between Spaces (HID type 23, kIOHIDEventTypeDockSwipe). Private;
/// named in https://github.com/jurplel/InstantSpaceSwitcher/blob/main/Sources/ISS/ISS.c,
/// which intercepts them with a session event tap like this one.
let dockControlEventType: UInt32 = 30

private let inputTapCallback: CGEventTapCallBack = { _, type, event, context in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let context { Unmanaged<InputTapThread>.fromOpaque(context).takeUnretainedValue().reenable() }
        return Unmanaged.passUnretained(event)
    }
    let kind: SuppressibleInputEvent = if type == .scrollWheel {
        .scroll(phase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
                momentumPhase: event.getIntegerValueField(.scrollWheelEventMomentumPhase))
    } else if type.rawValue == dockControlEventType {
        .dockControl
    } else if type.rawValue == UInt32(NSEvent.EventType.beginGesture.rawValue) {
        .gestureStart
    } else {
        .gesture
    }
    let now = ProcessInfo.processInfo.systemUptime
    if type == .leftMouseDragged {
        if event.getIntegerValueField(.eventSourceUserData) != syntheticPointerTag {
            gestureCallbackState.withLock {
                $0.lastRealPointerDrag = now
                $0.syntheticAnchorValid = false
            }
        }
        return Unmanaged.passUnretained(event)
    }
    let eventTime = eventUptime(event.timestamp, now: now)
    let suppress = gestureCallbackState.withLock { state in
        state.suppress(kind, now: now, rawType: type.rawValue, eventTime: eventTime)
    }
    return suppress ? nil : Unmanaged.passUnretained(event)
}

/// Hosts the input tap on its own run loop. The tap filters every scroll and gesture
/// event on the system, so it must not wait behind Accessibility calls on the main
/// thread. Its callback only reads `gestureCallbackState`, which is lock-protected.
final class InputTapThread: @unchecked Sendable {
    // Written on the tap thread before `ready` is signaled, then only read.
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private let ready = DispatchSemaphore(value: 0)

    func start() -> Bool {
        // The thread retains this object until its run loop exits after `stop()`.
        let thread = Thread { [self] in
            let context = Unmanaged.passUnretained(self).toOpaque()
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                              options: .defaultTap, eventsOfInterest: suppressibleEventTypeMask,
                                              callback: inputTapCallback, userInfo: context) else {
                ready.signal()
                return
            }
            self.tap = tap
            runLoop = CFRunLoopGetCurrent()
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            // Invalidating the tap from another thread does not wake this run loop, so
            // `stop()` also stops it. The validity check covers a stop that lands first.
            while CFMachPortIsValid(tap),
                  CFRunLoopRunInMode(.defaultMode, 1e10, false) != .stopped {}
        }
        thread.name = "Stagehand input tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return tap != nil
    }

    func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        if let runLoop { CFRunLoopStop(runLoop) }
    }
}
