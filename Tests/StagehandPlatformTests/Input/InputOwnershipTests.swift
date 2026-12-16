import AppKit
import Carbon
import os
import StagehandCore
import Testing
@testable import StagehandPlatform
import StagehandTestSupport

@Test func inputOwnershipStartsOnLandingAndLastsUntilEveryFingerLifts() {
    var ownership = GestureInputOwnership()
    #expect(!suppressed(&ownership, .liveBegan, now: 1))
    ownership.observe(contactCount: 2, fingerCount: 3, eligible: true, now: 1)
    #expect(!suppressed(&ownership, .live, now: 1.001))
    #expect(!suppressed(&ownership, .gesture, now: 1.001))
    // The third finger lands: both event families are withheld before any movement.
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 1.01)
    #expect(suppressed(&ownership, .liveBegan, now: 1.011))
    #expect(suppressed(&ownership, .gesture, now: 1.011))
    // A finger lifting early (the recognizer would cancel) does not hand the rest of the
    // sequence to the app.
    ownership.observe(contactCount: 2, fingerCount: 3, eligible: true, now: 1.05)
    #expect(suppressed(&ownership, .live, now: 1.051))
    #expect(suppressed(&ownership, .gesture, now: 1.051))
    // Everything lifts. The sequence's terminal touch event, which may arrive after the
    // zero-contact frame, is still withheld; live scrolling resumes.
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 1.1)
    #expect(suppressed(&ownership, .gesture, now: 1.101))
    #expect(!suppressed(&ownership, .liveBegan, now: 1.102))
    #expect(!suppressed(&ownership, .live, now: 1.103))
    // New contacts end the tail: their touches reach the app.
    ownership.observe(contactCount: 2, fingerCount: 3, eligible: true, now: 1.12)
    #expect(!suppressed(&ownership, .gesture, now: 1.121))
}

/// WindowServer delivered a lifted sequence's last scroll and touch events up to 475 ms
/// after the zero-contact frame, and Chromium navigated on them (2026-11-03).
@Test func inputOwnershipWithholdsTheLiftedSequencesTrailingEventsUntilANewSequenceStarts() {
    var ownership = GestureInputOwnership()
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 1)
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 1.1)
    #expect(suppressed(&ownership, .gesture, now: 1.575))
    #expect(suppressed(&ownership, .live, now: 1.575))
    #expect(suppressed(&ownership, .scroll(phase: 4, momentumPhase: 0), now: 1.58))
    // A begin-gesture event starts a new sequence before its contact frame.
    #expect(!suppressed(&ownership, .gestureStart, now: 1.6))
    #expect(!suppressed(&ownership, .gesture, now: 1.61))
    #expect(!suppressed(&ownership, .live, now: 1.61))
    // Without a new sequence, the tail ends on its own.
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 2)
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 2.1)
    #expect(suppressed(&ownership, .gesture, now: 2.1 + liftTailInterval - 0.01))
    #expect(!suppressed(&ownership, .gesture, now: 2.1 + liftTailInterval + 0.01))
    #expect(!suppressed(&ownership, .live, now: 2.1 + liftTailInterval + 0.02))
    // While owned, a landing finger's touches are the sequence's like any other.
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 4)
    #expect(suppressed(&ownership, .gestureStart, now: 4.01))
}

@Test func inputOwnershipKeepsMomentumFromAnOwnedLiftUntilItEnds() {
    var ownership = GestureInputOwnership()
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 1)
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 1.1)
    #expect(suppressed(&ownership, .momentumBegan, now: 1.15))
    // A long momentum tail outlasts the window after the lift and is still withheld.
    var time = 1.15
    while time < 1.1 + momentumSuppressionWindow + 0.5 {
        time += 0.016
        #expect(suppressed(&ownership, .momentum, now: time))
    }
    #expect(suppressed(&ownership, .momentumEnded, now: time + 0.016))
    // After the end phase the next momentum stream is the app's.
    #expect(!suppressed(&ownership, .momentumBegan, now: time + 0.5))
    #expect(!suppressed(&ownership, .momentum, now: time + 0.52))
}

@Test func inputOwnershipMomentumClaimEndsWithANewScrollOrSilence() {
    var ownership = GestureInputOwnership()
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 1)
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 1.1)
    #expect(suppressed(&ownership, .momentumBegan, now: 1.12))
    #expect(suppressed(&ownership, .momentum, now: 1.14))
    // A new two-finger scroll begins: its stream, momentum included, is the app's.
    #expect(!suppressed(&ownership, .liveBegan, now: 1.3))
    #expect(!suppressed(&ownership, .momentumBegan, now: 1.4))
    // Momentum that went silent for longer than the inactivity interval is a new stream.
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 2)
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 2.1)
    #expect(suppressed(&ownership, .momentumBegan, now: 2.12))
    #expect(!suppressed(&ownership, .momentum, now: 2.12 + GestureInputOwnership.momentumInactivityInterval + 0.01))
    // A lift with no momentum within the window claims nothing later.
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 3)
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 3.1)
    #expect(!suppressed(&ownership, .momentumBegan, now: 3.1 + momentumSuppressionWindow + 0.01))
}

@Test func inputOwnershipLeavesARapidFollowingFlickItsMomentum() {
    // A flick's stream starts with began, after a may-begin when the fingers rest first.
    for beginPhases: [Int64] in [[1], [128, 1]] {
        var ownership = GestureInputOwnership()
        ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 10)
        ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 10.1)
        #expect(suppressed(&ownership, .momentumBegan, now: 10.11))
        // Two fingers land and flick within the window after the owned lift.
        ownership.observe(contactCount: 2, fingerCount: 3, eligible: true, now: 10.12)
        for phase in beginPhases {
            #expect(!suppressed(&ownership, .scroll(phase: phase, momentumPhase: 0), now: 10.13))
        }
        #expect(!suppressed(&ownership, .live, now: 10.15))
        ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 10.2)
        #expect(!suppressed(&ownership, .momentumBegan, now: 10.21), "phases \(beginPhases)")
        #expect(!suppressed(&ownership, .momentum, now: 10.4), "phases \(beginPhases)")
    }
}

@Test func inputOwnershipSkipsSequencesHandedToTheAppAndStaleFrames() {
    var ownership = GestureInputOwnership()
    // A shortcut swipe landing without its modifiers belongs to the app for the whole sequence.
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: false, now: 1)
    #expect(!suppressed(&ownership, .liveBegan, now: 1.001))
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: false, now: 1.02)
    #expect(!suppressed(&ownership, .gesture, now: 1.021))
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: false, now: 1.04)
    #expect(!suppressed(&ownership, .gesture, now: 1.041))
    #expect(!suppressed(&ownership, .momentumBegan, now: 1.05))
    // Four fingers are at least three: macOS owns the swipe, and the app gets no scroll.
    ownership.observe(contactCount: 4, fingerCount: 3, eligible: true, now: 2)
    #expect(suppressed(&ownership, .live, now: 2.001))
    // If frames stop arriving, the app's input recovers after the stale interval.
    #expect(suppressed(&ownership, .live, now: 2 + inputSuppressionStaleInterval - 0.01))
    #expect(!suppressed(&ownership, .live, now: 2 + inputSuppressionStaleInterval + 0.01))
    #expect(!suppressed(&ownership, .gesture, now: 2 + inputSuppressionStaleInterval + 0.01))
}

@Test func contactFrameProcessingOwnsInputOnLandingAndReleasesOnLift() {
    var state = enabledCallbackState()
    var frame: Int32 = 1
    func feed(_ contacts: [GestureContact], at time: Double) {
        _ = state.process(contacts: contacts, touches: touches(contacts, frame: frame), rawCount: Int32(contacts.count),
                          flags: [], timestamp: time, now: time)
        frame += 1
    }
    feed(contacts(count: 2), at: 1)
    #expect(!suppressed(&state.ownership, .liveBegan, now: 1.001))
    feed(contacts(), at: 1.01)
    #expect(suppressed(&state.ownership, .liveBegan, now: 1.011))
    #expect(!state.recognizer.isDragging)
    // Movement that the recognizer rejects as incoherent keeps the sequence owned.
    var moved = contacts(dx: -0.12)
    moved[0].x += 0.16
    moved[2].x -= 0.16
    feed(moved, at: 1.3)
    #expect(state.recognizer.cancellationReason == "incoherent-movement")
    #expect(suppressed(&state.ownership, .live, now: 1.301))
    #expect(suppressed(&state.ownership, .gesture, now: 1.301))
    // A corrupt frame (timestamp going backwards) is dropped without releasing ownership.
    feed(contacts(dx: -0.13), at: 1.2)
    #expect(suppressed(&state.ownership, .live, now: 1.302))
    feed([], at: 1.4)
    #expect(suppressed(&state.ownership, .live, now: 1.401))
    #expect(suppressed(&state.ownership, .gesture, now: 1.401))
    #expect(suppressed(&state.ownership, .momentumBegan, now: 1.42))
}

@Test func contactFrameProcessingLeavesShortcutSwipesWithoutModifiersToTheApp() {
    var state = enabledCallbackState(unmodified: false, shortcut: true)
    let landed = contacts()
    _ = state.process(contacts: landed, touches: touches(landed, frame: 1), rawCount: 3,
                      flags: [], timestamp: 1, now: 1)
    #expect(state.ignoredUntilLift)
    #expect(!suppressed(&state.ownership, .liveBegan, now: 1.001))
    #expect(!suppressed(&state.ownership, .gesture, now: 1.001))
    let moved = contacts(dx: -0.1)
    _ = state.process(contacts: moved, touches: touches(moved, frame: 2), rawCount: 3,
                      flags: [], timestamp: 1.1, now: 1.1)
    #expect(!suppressed(&state.ownership, .live, now: 1.101))
    _ = state.process(contacts: [], touches: [], rawCount: 0, flags: [], timestamp: 1.2, now: 1.2)
    #expect(!state.ignoredUntilLift)
    #expect(!suppressed(&state.ownership, .momentumBegan, now: 1.21))
    // With the bound modifiers held, the same landing is owned.
    _ = state.process(contacts: landed, touches: touches(landed, frame: 3), rawCount: 3,
                      flags: [.maskControl, .maskAlternate], timestamp: 2, now: 2)
    #expect(suppressed(&state.ownership, .liveBegan, now: 2.001))
}

/// macOS keeps sending a swipe's momentum after the next fingers touch, which sends a
/// may-begin (and a began once they move). Recorded 2026-11-03: the claim used to end
/// there, and the rest of the momentum reached T3 Code, which navigated on it.
@Test func inputOwnershipKeepsAClaimedMomentumStreamThroughTheNextTouch() {
    var ownership = GestureInputOwnership()
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 1)
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 1.1)
    #expect(suppressed(&ownership, .momentumBegan, now: 1.11))
    #expect(!suppressed(&ownership, .scroll(phase: 128, momentumPhase: 0), now: 1.2))
    #expect(suppressed(&ownership, .momentum, now: 1.21))
    #expect(!suppressed(&ownership, .liveBegan, now: 1.25))
    #expect(suppressed(&ownership, .momentum, now: 1.26))
    #expect(suppressed(&ownership, .momentumEnded, now: 1.3))
    // The flick that began at 1.25 has momentum of its own: the app's.
    #expect(!suppressed(&ownership, .momentumBegan, now: 1.4))
    #expect(!suppressed(&ownership, .momentum, now: 1.41))
}

/// A may-begin just before the swipe's momentum begins does not hand that momentum over.
@Test func inputOwnershipClaimsMomentumThatBeginsRightAfterAMayBegin() {
    var ownership = GestureInputOwnership()
    ownership.observe(contactCount: 3, fingerCount: 3, eligible: true, now: 1)
    ownership.observe(contactCount: 0, fingerCount: 3, eligible: true, now: 1.1)
    #expect(!suppressed(&ownership, .scroll(phase: 128, momentumPhase: 0), now: 1.103))
    #expect(suppressed(&ownership, .momentumBegan, now: 1.104))
    #expect(suppressed(&ownership, .momentum, now: 1.12))
}
