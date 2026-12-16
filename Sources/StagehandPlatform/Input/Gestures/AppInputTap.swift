import AppKit
import os

/// Event types the input tap filters: scroll wheel plus the gesture family AppKit turns
/// into `touches*WithEvent`, `swipe(with:)`, and begin/end gesture. Core Graphics has no
/// public names for the gesture types; the raw values are `NSEvent.EventType`'s.
let suppressibleEventTypeMask = eventTapMask(for: [
    CGEventType.scrollWheel.rawValue,
    UInt32(NSEvent.EventType.beginGesture.rawValue),
    UInt32(NSEvent.EventType.endGesture.rawValue),
    UInt32(NSEvent.EventType.gesture.rawValue),
    UInt32(NSEvent.EventType.swipe.rawValue),
    dockControlEventType,
    // Passed through untouched; seen only to tell real pointer drags from Stagehand's own.
    CGEventType.leftMouseDragged.rawValue
])

/// kCGSEventDockControl: the events WindowServer sends the Dock for its trackpad gestures,
/// including the swipe between Spaces (HID type 23, kIOHIDEventTypeDockSwipe). Private;
/// named in https://github.com/jurplel/InstantSpaceSwitcher/blob/main/Sources/ISS/ISS.c,
/// which intercepts them with a session event tap like this one.
let dockControlEventType: UInt32 = 30

private let inputTapCallback: CGEventTapCallBack = { _, type, event, context in
    if type.disablesTap {
        if let context { Unmanaged<EventTapThread>.fromOpaque(context).takeUnretainedValue().reenable() }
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
        if event.getIntegerValueField(.eventSourceUserData) != EventMarker.syntheticPointer {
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
extension EventTapThread {
    static func startAppInputTap() -> EventTapThread? {
        let tapThread = sessionTap(named: "Stagehand input tap", eventsOfInterest: suppressibleEventTypeMask,
                                   callback: inputTapCallback)
        return tapThread.start(callbackTarget: tapThread) ? tapThread : nil
    }
}
