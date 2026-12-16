import ApplicationServices
import Foundation
import os
import Testing
@testable import StagehandPlatform

private final class TestClock: @unchecked Sendable {
    private let instant = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(_ duration: Duration) { instant.withLock { $0 = $0.advanced(by: duration) } }
}

private final class Changes: @unchecked Sendable {
    private let list = OSAllocatedUnfairLock(initialState: [ApplicationResponsiveness.Change]())
    var all: [ApplicationResponsiveness.Change] { list.withLock { $0 } }
    func append(_ change: ApplicationResponsiveness.Change) { list.withLock { $0.append(change) } }
}

/// Work queued for when the main thread next yields, run only when a test says so.
private final class MainThreadTurns: @unchecked Sendable {
    private let pending = OSAllocatedUnfairLock(initialState: [@Sendable () -> Void]())
    func enqueue(_ work: @escaping @Sendable () -> Void) { pending.withLock { $0.append(work) } }
    func yield() { for work in pending.withLock({ list in defer { list.removeAll() }; return list }) { work() } }
}

private func tracker(clock: TestClock, onMain: Bool = true,
                     turns: MainThreadTurns = MainThreadTurns()) -> (ApplicationResponsiveness, Changes) {
    let tracker = ApplicationResponsiveness(thresholds: .init(), now: { clock.now }, isMainThread: { onMain },
                                            probesInBackground: false, afterMainThreadTurn: { turns.enqueue($0) })
    let changes = Changes()
    tracker.onChange = { _, change, _ in changes.append(change) }
    return (tracker, changes)
}

private let timeout = Duration.milliseconds(100)
private let pid: pid_t = 4242

/// The benchmark's busy probe spins 150 ms on each activation, about once a second, and
/// answers in between; the background probe asks it every 300 ms after a timeout.
@Test func aBusyAppThatAnswersBetweenActivationsIsNeverMarked() {
    let clock = TestClock()
    let (responsiveness, changes) = tracker(clock: clock)
    for _ in 0..<8 {
        responsiveness.record(pid: pid, result: .cannotComplete, elapsed: timeout)
        for _ in 0..<3 {
            clock.advance(.milliseconds(300))
            responsiveness.record(pid: pid, result: .success, elapsed: .milliseconds(2))
        }
        clock.advance(.milliseconds(100))
    }
    #expect(!responsiveness.isNotAnswering(pid))
    #expect(changes.all.isEmpty)
}

@Test func repeatedTimeoutsOverTheBusyAllowanceMarkTheApp() {
    let clock = TestClock()
    let (responsiveness, changes) = tracker(clock: clock)
    for _ in 0..<3 {
        responsiveness.record(pid: pid, result: .cannotComplete, elapsed: timeout)
        clock.advance(.milliseconds(700))
    }
    responsiveness.record(pid: pid, result: .cannotComplete, elapsed: timeout)
    #expect(responsiveness.isNotAnswering(pid))
    #expect(changes.all == [.notAnswering])
}

/// A refusal made without asking the app is not evidence that it stopped answering.
@Test func anInstantCannotCompleteDoesNotCount() {
    let clock = TestClock()
    let (responsiveness, _) = tracker(clock: clock)
    for _ in 0..<6 {
        responsiveness.record(pid: pid, result: .cannotComplete, elapsed: .milliseconds(3))
        clock.advance(.milliseconds(500))
    }
    #expect(!responsiveness.isNotAnswering(pid))
}

private func mark(_ responsiveness: ApplicationResponsiveness, clock: TestClock) {
    for _ in 0..<4 {
        responsiveness.record(pid: pid, result: .cannotComplete, elapsed: timeout)
        clock.advance(.milliseconds(600))
    }
}

@Test func callsToAMarkedAppAreNotSentFromTheMainThreadAndWritesNeverAre() {
    let clock = TestClock()
    let (main, _) = tracker(clock: clock, onMain: true)
    mark(main, clock: clock)
    var sent = 0
    #expect(main.call(pid: pid, .read) { sent += 1; return .success } == .cannotComplete)
    #expect(main.call(pid: pid, .write) { sent += 1; return .success } == .cannotComplete)
    #expect(sent == 0)
    // Not sent, so not an answer either: the app stays marked.
    #expect(main.isNotAnswering(pid))

    let (background, _) = tracker(clock: clock, onMain: false)
    mark(background, clock: clock)
    #expect(background.call(pid: pid, .read) { sent += 1; return .success } == .success)
    #expect(background.call(pid: pid, .write) { sent += 1; return .success } == .cannotComplete)
    #expect(sent == 1)
    #expect(main.call(pid: pid + 1, .write) { sent += 1; return .success } == .success)
    #expect(sent == 2)
}

/// Terminal answered a restore between spins on 2026-11-18; one answer must not reopen it.
@Test func aMarkedAppIsUnmarkedOnlyAfterAnsweringRepeatedly() {
    let clock = TestClock()
    let (responsiveness, changes) = tracker(clock: clock)
    mark(responsiveness, clock: clock)
    responsiveness.record(pid: pid, result: .success, elapsed: .milliseconds(2))
    clock.advance(.milliseconds(400))
    responsiveness.record(pid: pid, result: .success, elapsed: .milliseconds(2))
    clock.advance(.milliseconds(400))
    responsiveness.record(pid: pid, result: .cannotComplete, elapsed: timeout)
    #expect(responsiveness.isNotAnswering(pid))
    for _ in 0..<2 {
        responsiveness.record(pid: pid, result: .success, elapsed: .milliseconds(2))
        clock.advance(.milliseconds(600))
    }
    #expect(responsiveness.isNotAnswering(pid))
    responsiveness.record(pid: pid, result: .noValue, elapsed: .milliseconds(2))
    #expect(!responsiveness.isNotAnswering(pid))
    #expect(changes.all == [.notAnswering, .answeringAgain])
}

@Test func aBatchedReadWhoseEveryAttributeTimedOutIsATimeout() {
    let timedOut = AXValueCreate(.axError, [AXError.cannotComplete])
    let fine = NSNumber(value: 1)
    #expect(AccessibilityValues.batchedStatus(status: .success, values: [timedOut!, timedOut!], count: 2) == .cannotComplete)
    #expect(AccessibilityValues.batchedStatus(status: .success, values: [timedOut!, fine], count: 2) == .success)
    #expect(AccessibilityValues.batchedStatus(status: .cannotComplete, values: nil, count: 2) == .cannotComplete)
}

/// Frozen 400 ms, answering 400 ms: one answering stretch is too short to forgive the
/// timeouts, so the app is marked instead of costing every switch a stall.
@Test func anAppThatFreezesAndAnswersInTurnIsMarked() {
    let clock = TestClock()
    let (responsiveness, changes) = tracker(clock: clock)
    for _ in 0..<4 {
        responsiveness.record(pid: pid, result: .cannotComplete, elapsed: timeout)
        clock.advance(.milliseconds(400))
        responsiveness.record(pid: pid, result: .success, elapsed: .milliseconds(2))
        clock.advance(.milliseconds(300))
        responsiveness.record(pid: pid, result: .success, elapsed: .milliseconds(2))
        clock.advance(.milliseconds(100))
    }
    #expect(responsiveness.isNotAnswering(pid))
    #expect(changes.all == [.notAnswering])
}

/// System Settings flapping under load (2026-11-21): one layout wrote, read back and read
/// AXMinimized from it, each waiting out the timeout, before it could be marked.
@Test func insideALayoutAnAppThatTimedOutIsNotCalledAgainFromMain() {
    let clock = TestClock()
    let turns = MainThreadTurns()
    let (main, _) = tracker(clock: clock, turns: turns)
    var sent = 0
    let timingOut: () -> AXError = {
        sent += 1
        clock.advance(timeout)
        return .cannotComplete
    }
    main.beginLayout()
    #expect(main.call(pid: pid, .write, timingOut) == .cannotComplete)
    #expect(main.call(pid: pid, .read, timingOut) == .cannotComplete)
    #expect(main.call(pid: pid, .write, timingOut) == .cannotComplete)
    #expect(sent == 1)
    #expect(main.call(pid: pid + 1, .read) { sent += 1; return .success } == .success)
    #expect(sent == 2)
    main.endLayout()
    #expect(main.call(pid: pid, .read) { sent += 1; return .success } == .success)
    #expect(sent == 3)
    #expect(!main.isNotAnswering(pid))
    turns.yield()
}

/// Restoring the focus target retries every 40 ms for 1.5 s while its app is busy; each
/// retry follows a yield of the main thread, so the scope must not refuse it.
@Test func insideALayoutAnAppIsCalledAgainOnceTheMainThreadYields() {
    let clock = TestClock()
    let turns = MainThreadTurns()
    let (main, _) = tracker(clock: clock, turns: turns)
    var sent = 0
    main.beginLayout()
    _ = main.call(pid: pid, .write) {
        sent += 1
        clock.advance(timeout)
        return .cannotComplete
    }
    #expect(main.call(pid: pid, .write) { sent += 1; return .success } == .cannotComplete)
    turns.yield()
    #expect(main.call(pid: pid, .write) { sent += 1; return .success } == .success)
    #expect(sent == 2)
    main.endLayout()
}

@Test func outsideALayoutAndOffTheMainThreadTimedOutAppsAreStillCalled() {
    let clock = TestClock()
    let (main, _) = tracker(clock: clock)
    var sent = 0
    let timingOut: () -> AXError = {
        sent += 1
        clock.advance(timeout)
        return .cannotComplete
    }
    _ = main.call(pid: pid, .read, timingOut)
    _ = main.call(pid: pid, .read, timingOut)
    #expect(sent == 2)
    let (background, _) = tracker(clock: clock, onMain: false)
    background.beginLayout()
    _ = background.call(pid: pid, .read, timingOut)
    _ = background.call(pid: pid, .read, timingOut)
    background.endLayout()
    #expect(sent == 4)
}
