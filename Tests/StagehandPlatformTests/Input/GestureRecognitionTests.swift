import AppKit
import Carbon
import os
import StagehandCore
import Testing
@testable import StagehandPlatform
import StagehandTestSupport

@Test func configuredGestureRecognizesSlowMovementAndResets() {
    var recognizer = NavigationGestureRecognizer(fingerCount: 3)
    _ = recognizer.update(contacts: contacts(), timestamp: 0)
    var began = false
    for frame in 1 ... 120 {
        let displacement = Double(frame) / 1_200
        if case .began = recognizer.update(
            contacts: contacts(dx: -displacement),
            timestamp: Double(frame) / 60
        ) {
            began = true
        }
    }
    #expect(began)
    guard case .ended(_, _, let action, _) = recognizer.update(contacts: [], timestamp: 2.1) else {
        Issue.record("Slow gesture did not complete")
        return
    }
    #expect(action == .focusNext)
    #expect(!recognizer.hasContactSequence)
}

@Test func inputTapMaskCoversScrollAndTheGestureFamily() {
    // Left-mouse drags are seen only to tell macOS's from Stagehand's, and always passed.
    for type: UInt32 in [CGEventType.scrollWheel.rawValue, 19, 20, 29, 30, 31,
                         CGEventType.leftMouseDragged.rawValue] {
        #expect(suppressibleEventTypeMask & (CGEventMask(1) << CGEventMask(type)) != 0, "type \(type)")
    }
    for type: UInt32 in [CGEventType.keyDown.rawValue, CGEventType.leftMouseDown.rawValue,
                         CGEventType.leftMouseUp.rawValue, CGEventType.mouseMoved.rawValue] {
        #expect(suppressibleEventTypeMask & (CGEventMask(1) << CGEventMask(type)) == 0, "type \(type)")
    }
}

@Test func gestureRejectsIncoherentMovementBeforeAxisLock() {
    var recognizer = NavigationGestureRecognizer(fingerCount: 3)
    _ = recognizer.update(contacts: contacts(), timestamp: 0)
    var moved = contacts(dx: -0.12)
    moved[0].x += 0.16
    moved[2].x -= 0.16
    #expect(recognizer.update(contacts: moved, timestamp: 0.3) == nil)
    #expect(recognizer.cancellationReason == "incoherent-movement")
    #expect(recognizer.update(contacts: [], timestamp: 0.31) == nil)
}

@Test func gestureReversalDoesNotCommitAStaleFlick() {
    var recognizer = NavigationGestureRecognizer(fingerCount: 3)
    _ = recognizer.update(contacts: contacts(), timestamp: 0)
    _ = recognizer.update(contacts: contacts(dx: -0.1), timestamp: 0.1)
    _ = recognizer.update(contacts: contacts(dx: -0.06), timestamp: 0.2)
    _ = recognizer.update(contacts: contacts(dx: -0.02), timestamp: 0.22)
    guard case .ended(let displacement, let velocity, let action, _) = recognizer.update(
        contacts: [], timestamp: 0.23
    ) else {
        Issue.record("Reversed gesture did not complete")
        return
    }
    #expect(abs(displacement + 0.02) < 0.001)
    #expect(velocity > 0)
    #expect(action == nil)
}

@Test func malformedPartialLiftCancelsInsteadOfNavigating() {
    var recognizer = NavigationGestureRecognizer(fingerCount: 3)
    _ = recognizer.update(contacts: contacts(), timestamp: 0)
    _ = recognizer.update(contacts: contacts(dx: -0.1), timestamp: 0.1)
    var remaining = contacts(count: 2, dx: -0.1)
    remaining[0].id = remaining[1].id
    #expect(recognizer.update(contacts: remaining, timestamp: 0.11) == .cancelled)
}

@Test func gestureBufferKeepsBoundariesAndOnlyTheLatestDragFrame() {
    var pending = GestureEventBuffer()
    pending.append(.began(axis: .horizontal, displacement: 0.02, mode: .plain))
    for index in 0 ..< 100 {
        pending.append(.changed(displacement: Double(index) / 1_000, velocity: 1))
    }
    pending.append(.ended(displacement: 0.099, velocity: 1, action: .focusPrevious, mode: .plain))
    #expect(pending.drain().map(\.event) == [
        .began(axis: .horizontal, displacement: 0.02, mode: .plain),
        .changed(displacement: 0.099, velocity: 1),
        .ended(displacement: 0.099, velocity: 1, action: .focusPrevious, mode: .plain),
    ])
}

@Test func corruptContactFramesAreRejectedAndEventuallyDisableGestures() {
    var validator = GestureFrameValidator()
    func touch(frame: Int32 = 1, state: UInt32 = 4, x: Float = 0.5, y: Float = 0.5) -> GestureFrameValidator.Touch {
        .init(frame: frame, state: state, x: x, y: y, isTouching: state == 3 || state == 4)
    }
    func accept(_ timestamp: Double, _ touches: [GestureFrameValidator.Touch]) -> Bool {
        validator.accept(timestamp: timestamp, touches: touches)
    }
    #expect(accept(1, [touch()]))
    #expect(!accept(1.01, [touch(state: 9)]))
    #expect(!accept(1.02, [touch(x: 1.5)]))
    #expect(!accept(1.03, [touch(y: -0.5)]))
    #expect(!accept(1.04, [touch(x: .nan)]))
    #expect(!accept(.infinity, [touch()]))
    // A hover state may carry any position; only touching contacts are range checked.
    #expect(accept(1.05, [touch(state: 2, x: 7)]))
    #expect(validator.badFrames == 0)
    // Time running backwards counts once, then the new baseline is accepted.
    #expect(!accept(0.5, [touch()]))
    #expect(accept(0.6, [touch()]))
    #expect(!accept(0.7, [touch(frame: 0)]))
    #expect(accept(0.8, [touch(frame: 2)]))
    for index in 0 ..< GestureFrameValidator.maximumBadFrames {
        #expect(!validator.isExhausted)
        #expect(!accept(1 + Double(index), [touch(state: 200)]))
    }
    #expect(validator.isExhausted)
}

@Test func drainedReleasesStayPendingUntilTheirHandoffReturns() {
    var pending = GestureEventBuffer()
    pending.append(.began(axis: .horizontal, displacement: -0.02, mode: .plain))
    pending.append(.ended(displacement: -0.1, velocity: -1, action: .focusNext, mode: .plain))
    #expect(pending.hasCompletion)
    #expect(pending.drain().map(\.event).count == 2)
    // The .began may do slow preview work on main before the .ended begins its transfer.
    #expect(pending.hasCompletion)
    #expect(pending.completionsInFlight == 1)
    pending.completionDelivered()
    #expect(!pending.hasCompletion)
    // Dropping a sequence does not count its release as work in flight.
    pending.append(.began(axis: .horizontal, displacement: -0.02, mode: .plain))
    pending.append(.ended(displacement: -0.1, velocity: -1, action: .focusNext, mode: .plain))
    pending.removeAll()
    #expect(!pending.hasCompletion)
}

@Test func eventUptimeReadsNanosecondsOrMachTicks() {
    let now = ProcessInfo.processInfo.systemUptime
    let nanoseconds = CGEventTimestamp((now - 0.05) * 1e9)
    #expect(abs((eventUptime(nanoseconds, now: now) ?? 0) - (now - 0.05)) < 0.001)
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let ticks = CGEventTimestamp((now - 0.05) * 1e9 * Double(info.denom) / Double(info.numer))
    #expect(abs((eventUptime(ticks, now: now) ?? 0) - (now - 0.05)) < 0.001)
    #expect(eventUptime(0, now: now) == nil)
}
