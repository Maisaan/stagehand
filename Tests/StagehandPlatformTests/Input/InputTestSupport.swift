import AppKit
import Carbon
import os
import StagehandCore
import Testing
@testable import StagehandPlatform
import StagehandTestSupport

/// Scroll phases the input tap sees, named for the tests.
extension SuppressibleInputEvent {
    static let live = SuppressibleInputEvent.scroll(phase: 2, momentumPhase: 0)
    static let liveBegan = SuppressibleInputEvent.scroll(phase: 1, momentumPhase: 0)
    static let momentumBegan = SuppressibleInputEvent.scroll(phase: 0, momentumPhase: 1)
    static let momentum = SuppressibleInputEvent.scroll(phase: 0, momentumPhase: 2)
    static let momentumEnded = SuppressibleInputEvent.scroll(phase: 0, momentumPhase: 3)
}

func contacts(count: Int = 3, dx: Double = 0, dy: Double = 0) -> [GestureContact] {
    (0 ..< count).map {
        GestureContact(id: Int32($0), x: 0.3 + Double($0) * 0.08 + dx, y: 0.4 + dy)
    }
}

func suppressed(_ ownership: inout GestureInputOwnership, _ event: SuppressibleInputEvent,
                        now: TimeInterval) -> Bool {
    ownership.suppress(event, now: now)
}

func touches(_ contacts: [GestureContact], frame: Int32) -> [GestureFrameValidator.Touch] {
    contacts.map { .init(frame: frame, state: 4, x: Float($0.x), y: Float($0.y), isTouching: true) }
}

func enabledCallbackState(unmodified: Bool = true, shortcut: Bool = false) -> GestureCallbackState {
    var state = GestureCallbackState()
    state.enabled = true
    state.recognizer = NavigationGestureRecognizer(fingerCount: 3)
    state.unmodifiedEnabled = unmodified
    state.shortcutEnabled = shortcut
    state.shortcutBindings = ShortcutBinding.defaults
    return state
}

func withheld(_ state: inout GestureCallbackState, _ event: SuppressibleInputEvent,
                      now: TimeInterval) -> Bool {
    state.suppress(event, now: now)
}
