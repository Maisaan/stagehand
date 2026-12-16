import AppKit
import Carbon
import os
import StagehandCore
import Testing
@testable import StagehandPlatform
import StagehandTestSupport

/// Carrying a file: one finger holds a click while three others swipe. The held finger
/// made four contacts, more than a three-finger swipe, so the swipe never began.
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
    // The press carries on, and so does the next swipe; a drop does not cancel it.
    let second = swipe(from: 2)
    #expect(second.contains { if case .ended(_, _, .focusNext?, .plain) = $0 { true } else { false } })
    feed([held] + contacts(), at: 3, buttonDown: false)
    #expect(state.heldClickContactIDs == [9])
    feed([], at: 3.1, buttonDown: false)
    #expect(state.heldClickContactIDs.isEmpty)
}

/// Carrying a file: held finger plus three swiping were four contacts, which macOS took
/// for its own four-finger gesture and stopped moving the pointer. Beside a held click
/// that carries a drop, two fingers swipe; three do nothing.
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
    // The drop: the button comes up and the answer is forgotten.
    feed([held], at: 4, buttonDown: false)
    #expect(!state.heldClickCarriesDrop)
    feed([], at: 4.1, buttonDown: false)
    // A later press is not a drop until the main thread says so again: three fingers.
    feed([held], at: 5, buttonDown: false)
    feed([held], at: 5.01)
    #expect(!switched(swipe(2, from: 5.1)))
    #expect(switched(swipe(3, from: 6)))
}

/// Two fingers beside a carried drop are Stagehand's from landing, scroll included.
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

/// Fingers landing beside a held click ask the main thread once whether it carries a
/// drop. Its answer may arrive after they land, and still applies to that swipe.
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
    // An answer for a press that already ended is ignored.
    feed([held], at: 2, buttonDown: false)
    state.setHeldClickCarriesDrop(true)
    #expect(!state.heldClickCarriesDrop)
}

/// A swipe that presses the pad partway keeps its fingers, and fingers that land while
/// a mouse button is already held are not taken for a held click.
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

    // A mouse held with no fingers down sends no frames: the last frame had the button
    // up, and the first landing frame sees it down. Fingers land one at a time.
    feed([], at: 1.9, buttonDown: false)
    feed(Array(contacts().prefix(1)), at: 2, buttonDown: true)
    feed(contacts(), at: 2.01, buttonDown: true)
    #expect(state.heldClickContactIDs.isEmpty)
    feed(contacts(dx: -0.12), at: 2.1, buttonDown: true)
    feed([], at: 2.15, buttonDown: true)
    #expect(state.pendingEvents.drain().map(\.event).contains { if case .ended(_, _, .focusNext?, _) = $0 { true } else { false } })
}

/// A held click and a two-finger scroll are three contacts. Stagehand used to own them
/// as a three-finger sequence and withhold the scroll; the held click no longer counts.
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

/// A held click is still a finger to macOS: three fingers swiping beside it are four,
/// and macOS started its own four-finger swipe between Spaces, freezing the pointer and
/// the carried file. Its Dock events are withheld only beside a held click; four plain
/// fingers stay macOS's swipe.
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
    // The swipe fingers lift; the Dock's last event of that sequence is withheld too.
    feed([held], at: 1.12, buttonDown: true)
    #expect(withheld(.dockControl, at: 1.121))
    #expect(withheld(.dockControl, at: 1.3))
    #expect(!withheld(.dockControl, at: 1.12 + liftTailInterval + 0.01))
    #expect(state.withheldDockControlEvents == 3)
    feed([], at: 2.2, buttonDown: false)

    // Four fingers without a held click: macOS's swipe between Spaces.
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
    // Fingers that are not the held click do not count.
    feed([GestureContact(id: 9, x: 0.53, y: 0.14)] + contacts(dx: 0.2), at: 1.03, buttonDown: true)
    #expect(abs(state.heldClickTravel - 0.05) < 0.0001)
}

/// Once macOS takes the held click and the fingers beside it for its own four-finger
/// gesture, it stops moving the pointer until every finger lifts; the held finger lifts
/// only at the drop. Stagehand then moves the pointer from the held finger itself, only
/// while that finger is alone and macOS sends no real drags.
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
    // Not locked yet: macOS moves the pointer itself.
    #expect(feed([held(0.51, 0.2)], at: 1.02) == nil)
    _ = feed([held(0.51, 0.2)] + contacts(), at: 1.03)
    _ = state.suppress(.dockControl, now: 1.031)
    #expect(state.pointerLockedBesideHeldClick)
    // The swipe fingers are still down.
    #expect(feed([held(0.52, 0.2)] + contacts(dx: -0.05), at: 1.05) == nil)
    _ = feed([held(0.52, 0.2)], at: 1.1)
    // Alone and locked: right on the pad is right on screen, up on the pad is up on
    // screen. The first move of a burst reads the cursor; the next ones do not.
    let move = feed([held(0.53, 0.21)], at: 1.11)
    #expect(move.map { abs($0.dx - 10) < 0.001 && abs($0.dy + 10 * trackpadAspect) < 0.001 } == true)
    #expect(move?.reanchor == true)
    #expect(feed([held(0.54, 0.21)], at: 1.12)?.reanchor == false)
    #expect(feed([held(0.54, 0.21)], at: 1.13) == nil)
    // A frame the validator rejects (its timestamp goes back) posts nothing again.
    _ = feed([held(0.55, 0.21)], at: 1.14)
    #expect(feed([held(0.55, 0.21)], at: 1.135) == nil)
    // A real drag from macOS stops Stagehand's moves, and the next one reads the cursor.
    state.lastRealPointerDrag = 1.15
    state.syntheticAnchorValid = false
    #expect(feed([held(0.56, 0.21)], at: 1.16) == nil)
    #expect(feed([held(0.57, 0.21)], at: 1.25)?.reanchor == true)
    #expect(state.syntheticStats.reanchors == 2)
    // The drop ends the lock.
    #expect(feed([held(0.58, 0.21)], at: 1.3, buttonDown: false) == nil)
    #expect(!state.pointerLockedBesideHeldClick)
    #expect(!state.syntheticAnchorValid)
}
