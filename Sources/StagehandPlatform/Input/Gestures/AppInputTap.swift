import AppKit
import os

let suppressibleEventTypeMask = eventTapMask(for: [
    CGEventType.scrollWheel.rawValue,
    UInt32(NSEvent.EventType.beginGesture.rawValue),
    UInt32(NSEvent.EventType.endGesture.rawValue),
    UInt32(NSEvent.EventType.gesture.rawValue),
    UInt32(NSEvent.EventType.swipe.rawValue),
    dockControlEventType,
    CGEventType.leftMouseDragged.rawValue
])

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

extension EventTapThread {
    static func startAppInputTap() -> EventTapThread? {
        let tapThread = sessionTap(named: "Stagehand input tap", eventsOfInterest: suppressibleEventTypeMask,
                                   callback: inputTapCallback)
        return tapThread.start(callbackTarget: tapThread) ? tapThread : nil
    }
}
