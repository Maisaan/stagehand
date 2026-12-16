import AppKit
import Carbon
import os
import StagehandCore
import Testing
@testable import StagehandPlatform
import StagehandTestSupport

@Test func appInputLeakStatsCountWhatPassedAroundAnOwnedSequence() {
    var state = GestureCallbackState()
    state.enabled = true
    state.recognizer = NavigationGestureRecognizer(fingerCount: 3)
    // Two fingers land first: their events pass and count once the third lands.
    state.observeOwnership(contactCount: 2, eligible: true, now: 1)
    #expect(!withheld(&state, .liveBegan, now: 1.001))
    #expect(!withheld(&state, .gesture, now: 1.002))
    state.observeOwnership(contactCount: 3, eligible: true, now: 1.03)
    #expect(withheld(&state, .live, now: 1.031))
    // Frames stop arriving: the stale stretch passes.
    #expect(!withheld(&state, .live, now: 1.2))
    state.observeOwnership(contactCount: 3, eligible: true, now: 1.25)
    state.observeOwnership(contactCount: 0, eligible: true, now: 1.3)
    #expect(withheld(&state, .live, now: 1.35))
    #expect(withheld(&state, .gesture, now: 1.7))
    // A mouse wheel is not the lifted sequence's, and a new stream ends the tail.
    #expect(!withheld(&state, .scroll(phase: 0, momentumPhase: 0), now: 1.75))
    #expect(!withheld(&state, .liveBegan, now: 1.8))
    // A two-finger scroll that never becomes owned does not count.
    state.observeOwnership(contactCount: 2, eligible: true, now: 2)
    #expect(!withheld(&state, .liveBegan, now: 2.01))
    state.observeOwnership(contactCount: 0, eligible: true, now: 2.1)
    let summary = state.appInputLeaks.summary
    for field in ["owned=1 ", "before=1s/1g ", "stale=1s/0g ", "afterLift=2s/0g ", "afterLiftMs=500 ",
                  "momentumAfterLift=0 ", "tail=1s/1g ", "tailMs=400 ", "landingMs=30 ", "frameGapMs=220 ",
                  "afterLiftKinds=s0:1,s1:1 ", "tailKinds=s2:1,g?:1 ", "tailEnds=scrollBegan:1 "] {
        #expect(summary.contains(field), "\(field) in \(summary)")
    }
}

/// What ends a lift tail, and whether a passed event was made before its lift, are counted
/// so a leak can be traced to its cause.
@Test func appInputLeakStatsRecordTailEndsAndLateEvents() {
    var state = GestureCallbackState()
    state.enabled = true
    state.recognizer = NavigationGestureRecognizer(fingerCount: 3)
    let gestureType = UInt32(NSEvent.EventType.gesture.rawValue)
    // Contacts end the first tail.
    state.observeOwnership(contactCount: 3, eligible: true, now: 1)
    state.observeOwnership(contactCount: 0, eligible: true, now: 1.1)
    #expect(withheld(&state, .gesture, now: 1.2))
    state.observeOwnership(contactCount: 3, eligible: true, now: 1.3)
    state.observeOwnership(contactCount: 0, eligible: true, now: 1.4)
    // A may-begin ends the second; a touch event made before the lift then passes late.
    let mayBegin = state.suppress(.scroll(phase: 128, momentumPhase: 0), now: 1.5)
    #expect(!mayBegin)
    let late = state.suppress(.gesture, now: 1.6, rawType: gestureType, eventTime: 1.35)
    #expect(!late)
    // The third tail runs out with events still arriving.
    state.observeOwnership(contactCount: 3, eligible: true, now: 2)
    state.observeOwnership(contactCount: 0, eligible: true, now: 2.1)
    let afterCap = state.suppress(.gesture, now: 2.1 + liftTailInterval + 0.1, rawType: gestureType, eventTime: 3.15)
    #expect(!afterCap)
    let summary = state.appInputLeaks.summary
    for field in ["tailEnds=contacts:1,mayBegin:1,cap:1 ", "afterLiftKinds=s128:1,g29:2 ",
                  "madeBeforeLift=1 ", "lagMs=250"] {
        #expect(summary.contains(field), "\(field) in \(summary)")
    }
}
