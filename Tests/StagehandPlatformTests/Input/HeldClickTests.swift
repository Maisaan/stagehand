import AppKit
import Carbon
import os
import StagehandCore
import Testing
@testable import StagehandPlatform
import StagehandTestSupport

@Test func aHeldClickIsLeftOutSoTheOtherFingersCanSwipe() {
    var state = enabledCallbackState()
    var frame: Int32 = 1
    func feed(_ contacts: [GestureContact], at time: Double, buttonDown: Bool) {
        _ = state.process(contacts: contacts, touches: touches(contacts, frame: frame), rawCount: Int32(contacts.count),
                          flags: [], timestamp: time, now: time, buttonDown: buttonDown)
        frame += 1
    }
    let held = GestureContact(id: 9, x: 0.5, y: 0.1)
    func swipe(from start: Double) -> [GestureNavigationEvent] {
        feed([held] + contacts(), at: start, buttonDown: true)
        feed([held] + contacts(dx: -0.05), at: start + 0.05, buttonDown: true)
        feed([held] + contacts(dx: -0.12), at: start + 0.1, buttonDown: true)
        feed([held], at: start + 0.15, buttonDown: true)
        return state.pendingEvents.drain().map(\.event)
    }
    feed([held], at: 1, buttonDown: false)
    feed([held], at: 1.01, buttonDown: true)
    #expect(state.heldClickContactIDs == [9])

    let first = swipe(from: 1.1)
    #expect(first.contains { if case .began(.horizontal, _, .plain) = $0 { true } else { false } })
    #expect(first.contains { if case .ended(_, _, .focusNext?, .plain) = $0 { true } else { false } })
    let second = swipe(from: 2)
    #expect(second.contains { if case .ended(_, _, .focusNext?, .plain) = $0 { true } else { false } })
    feed([held] + contacts(), at: 3, buttonDown: false)
    #expect(state.heldClickContactIDs == [9])
    feed([], at: 3.1, buttonDown: false)
    #expect(state.heldClickContactIDs.isEmpty)
}

@Test func aHeldClickCarryingADropSwipesWithTwoFingers() {
    var state = enabledCallbackState()
    var frame: Int32 = 1
    func feed(_ contacts: [GestureContact], at time: Double, buttonDown: Bool = true) {
        _ = state.process(contacts: contacts, touches: touches(contacts, frame: frame), rawCount: Int32(contacts.count),
                          flags: [], timestamp: time, now: time, buttonDown: buttonDown)
        frame += 1
    }
    let held = GestureContact(id: 9, x: 0.5, y: 0.1)
    func swipe(_ count: Int, from start: Double) -> [GestureNavigationEvent] {
        feed([held] + contacts(count: count), at: start)
        feed([held] + contacts(count: count, dx: -0.05), at: start + 0.05)
        feed([held] + contacts(count: count, dx: -0.12), at: start + 0.1)
        feed([held], at: start + 0.15)
        return state.pendingEvents.drain().map(\.event)
    }
    func switched(_ events: [GestureNavigationEvent]) -> Bool {
        events.contains { if case .ended(_, _, .focusNext?, .plain) = $0 { true } else { false } }
    }
    feed([held], at: 1, buttonDown: false)
    feed([held], at: 1.01)
    state.setHeldClickCarriesDrop(true)

    #expect(switched(swipe(2, from: 1.1)))
    #expect(!switched(swipe(3, from: 2)))
    #expect(switched(swipe(2, from: 3)))
    feed([held], at: 4, buttonDown: false)
    #expect(!state.heldClickCarriesDrop)
    feed([], at: 4.1, buttonDown: false)
    feed([held], at: 5, buttonDown: false)
    feed([held], at: 5.01)
    #expect(!switched(swipe(2, from: 5.1)))
    #expect(switched(swipe(3, from: 6)))
}

@Test func twoFingersBesideACarriedDropAreOwned() {
    var state = enabledCallbackState()
    let held = GestureContact(id: 9, x: 0.5, y: 0.1)
    let two = Array(contacts().prefix(2))
    _ = state.process(contacts: [held], touches: touches([held], frame: 1), rawCount: 1,
                      flags: [], timestamp: 1, now: 1, buttonDown: false)
    _ = state.process(contacts: [held], touches: touches([held], frame: 2), rawCount: 1,
                      flags: [], timestamp: 1.01, now: 1.01, buttonDown: true)
    state.setHeldClickCarriesDrop(true)
    _ = state.process(contacts: [held] + two, touches: touches([held] + two, frame: 3), rawCount: 3,
                      flags: [], timestamp: 1.02, now: 1.02, buttonDown: true)
    #expect(suppressed(&state.ownership, .liveBegan, now: 1.021))
}

@Test func fingersBesideAHeldClickAskOnceAndALateAnswerStillCounts() {
    var state = enabledCallbackState()
    var asked = 0
    state.requestDropCheck = { }
    var frame: Int32 = 1
    func feed(_ contacts: [GestureContact], at time: Double, buttonDown: Bool = true) {
        _ = state.process(contacts: contacts, touches: touches(contacts, frame: frame), rawCount: Int32(contacts.count),
                          flags: [], timestamp: time, now: time, buttonDown: buttonDown)
        if state.takeDropCheck() != nil { asked += 1 }
        frame += 1
    }
    let held = GestureContact(id: 9, x: 0.5, y: 0.1)
    let two = Array(contacts().prefix(2))
    feed([held], at: 1, buttonDown: false)
    feed([held], at: 1.01)
    #expect(asked == 0)
    feed([held] + two, at: 1.02)
    feed([held] + two, at: 1.03)
    #expect(asked == 1)
    state.setHeldClickCarriesDrop(true)
    feed([held] + two, at: 1.04)
    feed([held] + two.map { GestureContact(id: $0.id, x: $0.x - 0.05, y: $0.y) }, at: 1.09)
    feed([held] + two.map { GestureContact(id: $0.id, x: $0.x - 0.12, y: $0.y) }, at: 1.14)
    feed([held], at: 1.19)
    #expect(state.pendingEvents.drain().map(\.event).contains { if case .ended(_, _, .focusNext?, _) = $0 { true } else { false } })
    #expect(asked == 1)
    feed([held], at: 2, buttonDown: false)
    state.setHeldClickCarriesDrop(true)
    #expect(!state.heldClickCarriesDrop)
}

@Test func onlyAFingerAlreadyTouchingBeforeThePressIsAHeldClick() {
    var state = enabledCallbackState()
    var frame: Int32 = 1
    func feed(_ contacts: [GestureContact], at time: Double, buttonDown: Bool) {
        _ = state.process(contacts: contacts, touches: touches(contacts, frame: frame), rawCount: Int32(contacts.count),
                          flags: [], timestamp: time, now: time, buttonDown: buttonDown)
        frame += 1
    }
    feed(contacts(), at: 1, buttonDown: false)
    feed(contacts(dx: -0.05), at: 1.05, buttonDown: false)
    feed(contacts(dx: -0.08), at: 1.08, buttonDown: true)
    #expect(state.heldClickContactIDs.isEmpty)
    feed([], at: 1.1, buttonDown: true)
    #expect(state.pendingEvents.drain().map(\.event).contains { if case .ended(_, _, .focusNext?, _) = $0 { true } else { false } })

    feed([], at: 1.9, buttonDown: false)
    feed(Array(contacts().prefix(1)), at: 2, buttonDown: true)
    feed(contacts(), at: 2.01, buttonDown: true)
    #expect(state.heldClickContactIDs.isEmpty)
    feed(contacts(dx: -0.12), at: 2.1, buttonDown: true)
    feed([], at: 2.15, buttonDown: true)
    #expect(state.pendingEvents.drain().map(\.event).contains { if case .ended(_, _, .focusNext?, _) = $0 { true } else { false } })
}

@Test func aHeldClickDoesNotMakeATwoFingerScrollStagehands() {
    var state = enabledCallbackState()
    let held = GestureContact(id: 9, x: 0.5, y: 0.1)
    let scroll = Array(contacts().prefix(2))
    _ = state.process(contacts: [held], touches: touches([held], frame: 1), rawCount: 1,
                      flags: [], timestamp: 1, now: 1, buttonDown: false)
    _ = state.process(contacts: [held], touches: touches([held], frame: 2), rawCount: 1,
                      flags: [], timestamp: 1.01, now: 1.01, buttonDown: true)
    _ = state.process(contacts: [held] + scroll, touches: touches([held] + scroll, frame: 3), rawCount: 3,
                      flags: [], timestamp: 1.02, now: 1.02, buttonDown: true)
    #expect(!suppressed(&state.ownership, .liveBegan, now: 1.021))
}

@Test func theDockSwipeIsWithheldOnlyBesideAHeldClick() {
    var state = enabledCallbackState()
    var frame: Int32 = 1
    func feed(_ contacts: [GestureContact], at time: Double, buttonDown: Bool) {
        _ = state.process(contacts: contacts, touches: touches(contacts, frame: frame), rawCount: Int32(contacts.count),
                          flags: [], timestamp: time, now: time, buttonDown: buttonDown)
        frame += 1
    }
    func withheld(_ kind: SuppressibleInputEvent, at time: Double) -> Bool { state.suppress(kind, now: time) }
    let held = GestureContact(id: 9, x: 0.5, y: 0.1)
    feed([held], at: 1, buttonDown: false)
    feed([held], at: 1.01, buttonDown: true)
    #expect(!withheld(.dockControl, at: 1.011))
    feed([held] + contacts(), at: 1.02, buttonDown: true)
    feed([held] + contacts(dx: -0.05), at: 1.07, buttonDown: true)
    #expect(withheld(.dockControl, at: 1.071))
    feed([held], at: 1.12, buttonDown: true)
    #expect(withheld(.dockControl, at: 1.121))
    #expect(withheld(.dockControl, at: 1.3))
    #expect(!withheld(.dockControl, at: 1.12 + liftTailInterval + 0.01))
    #expect(state.withheldDockControlEvents == 3)
    feed([], at: 2.2, buttonDown: false)

    let four = contacts(count: 4)
    feed(four, at: 3, buttonDown: false)
    feed(contacts(count: 4, dx: -0.05), at: 3.05, buttonDown: false)
    #expect(!withheld(.dockControl, at: 3.051))
    #expect(withheld(.liveBegan, at: 3.051))
}

@Test func aHeldClickFingersTravelIsMeasured() {
    var state = enabledCallbackState()
    var frame: Int32 = 1
    func feed(_ contacts: [GestureContact], at time: Double, buttonDown: Bool) {
        _ = state.process(contacts: contacts, touches: touches(contacts, frame: frame), rawCount: Int32(contacts.count),
                          flags: [], timestamp: time, now: time, buttonDown: buttonDown)
        frame += 1
    }
    feed([GestureContact(id: 9, x: 0.5, y: 0.1)], at: 1, buttonDown: false)
    feed([GestureContact(id: 9, x: 0.5, y: 0.1)], at: 1.01, buttonDown: true)
    feed([GestureContact(id: 9, x: 0.53, y: 0.14)], at: 1.02, buttonDown: true)
    #expect(abs(state.heldClickTravel - 0.05) < 0.0001)
    feed([GestureContact(id: 9, x: 0.53, y: 0.14)] + contacts(dx: 0.2), at: 1.03, buttonDown: true)
    #expect(abs(state.heldClickTravel - 0.05) < 0.0001)
}

@Test func aLockedHeldClickMovesThePointerOnlyWhileMacOSDoesNot() {
    var state = enabledCallbackState()
    state.heldDragPointsPerPadWidth = 1_000
    var frame: Int32 = 1
    func feed(_ contacts: [GestureContact], at time: Double, buttonDown: Bool = true) -> HeldClickPointerMove? {
        _ = state.process(contacts: contacts, touches: touches(contacts, frame: frame), rawCount: Int32(contacts.count),
                          flags: [], timestamp: time, now: time, buttonDown: buttonDown)
        frame += 1
        return state.takeHeldClickPointerMove(now: time, buttonDown: buttonDown)
    }
    func held(_ x: Double, _ y: Double) -> GestureContact { GestureContact(id: 9, x: x, y: y) }
    _ = feed([held(0.5, 0.2)], at: 1, buttonDown: false)
    _ = feed([held(0.5, 0.2)], at: 1.01)
    #expect(feed([held(0.51, 0.2)], at: 1.02) == nil)
    _ = feed([held(0.51, 0.2)] + contacts(), at: 1.03)
    _ = state.suppress(.dockControl, now: 1.031)
    #expect(state.pointerLockedBesideHeldClick)
    #expect(feed([held(0.52, 0.2)] + contacts(dx: -0.05), at: 1.05) == nil)
    _ = feed([held(0.52, 0.2)], at: 1.1)
    let move = feed([held(0.53, 0.21)], at: 1.11)
    #expect(move.map { abs($0.dx - 10) < 0.001 && abs($0.dy + 10 * trackpadAspect) < 0.001 } == true)
    #expect(move?.reanchor == true)
    #expect(feed([held(0.54, 0.21)], at: 1.12)?.reanchor == false)
    #expect(feed([held(0.54, 0.21)], at: 1.13) == nil)
    _ = feed([held(0.55, 0.21)], at: 1.14)
    #expect(feed([held(0.55, 0.21)], at: 1.135) == nil)
    state.lastRealPointerDrag = 1.15
    state.syntheticAnchorValid = false
    #expect(feed([held(0.56, 0.21)], at: 1.16) == nil)
    #expect(feed([held(0.57, 0.21)], at: 1.25)?.reanchor == true)
    #expect(state.syntheticStats.reanchors == 2)
    #expect(feed([held(0.58, 0.21)], at: 1.3, buttonDown: false) == nil)
    #expect(!state.pointerLockedBesideHeldClick)
    #expect(!state.syntheticAnchorValid)
}
