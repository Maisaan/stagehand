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

private func tracker(clock: TestClock, onMain: Bool = true) -> (ApplicationResponsiveness, Changes) {
    let tracker = ApplicationResponsiveness(thresholds: .init(), now: { clock.now }, isMainThread: { onMain },
                                            probesInBackground: false)
    let changes = Changes()
    tracker.onChange = { _, change, _ in changes.append(change) }
    return (tracker, changes)
}

private let timeout = Duration.milliseconds(100)
private let pid: pid_t = 4242

/// The benchmark's busy probe spins 150 ms on activation; Terminal at 11:37Z confirmed
/// focus after 1,324 ms. Neither is an app that stopped answering.
@Test func aBusyAppThatAnswersAgainIsNeverMarked() {
    let clock = TestClock()
    let (responsiveness, changes) = tracker(clock: clock)
    for _ in 0..<5 {
        responsiveness.record(pid: pid, result: .cannotComplete, elapsed: timeout)
        clock.advance(.milliseconds(250))
    }
    responsiveness.record(pid: pid, result: .success, elapsed: .milliseconds(2))
    clock.advance(.milliseconds(400))
    responsiveness.record(pid: pid, result: .cannotComplete, elapsed: timeout)
    clock.advance(.milliseconds(1_000))
    responsiveness.record(pid: pid, result: .cannotComplete, elapsed: timeout)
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
    #expect(WindowSystem.batchedStatus(status: .success, values: [timedOut!, timedOut!], count: 2) == .cannotComplete)
    #expect(WindowSystem.batchedStatus(status: .success, values: [timedOut!, fine], count: 2) == .success)
    #expect(WindowSystem.batchedStatus(status: .cannotComplete, values: nil, count: 2) == .cannotComplete)
}
