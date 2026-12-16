import ApplicationServices
import Foundation
import os

/// Remembers which apps stopped answering Accessibility, so the main thread stops
/// paying the messaging timeout on every call to them. An app is marked after
/// repeated timeouts over `silenceToMark`, longer than a busy app's activation. A
/// beach-balling app answers between spins (Terminal, 2026-11-18), so a single answer
/// neither clears its timeouts nor unmarks it; answers must last a while.
public final class ApplicationResponsiveness: @unchecked Sendable {
    public enum Change: String, Sendable {
        case notAnswering = "application_not_answering"
        case answeringAgain = "application_answering_again"
    }

    public enum Access: Sendable { case read, write }

    struct Thresholds: Sendable {
        var timeoutsToMark = 3
        var silenceToMark: Duration = .milliseconds(1_500)
        var answersToUnmark = 3
        var spanToUnmark: Duration = .seconds(1)
        /// Answers that clear timeouts before an app is marked. Longer than one
        /// answering stretch of an app that freezes and answers in turn.
        var answersToForgive = 2
        var spanToForgive: Duration = .milliseconds(500)
        var probeInterval: Duration = .milliseconds(300)
        /// A `.cannotComplete` returned sooner did not wait for the app.
        var timedOutAfter: Duration = .milliseconds(80)
    }

    private struct State {
        var timeouts = 0
        var firstTimeout: ContinuousClock.Instant?
        var marked = false
        var markedAt: ContinuousClock.Instant?
        var answers = 0
        var firstAnswer: ContinuousClock.Instant?
        var probing = false
    }

    /// Called off the main thread, outside the lock.
    public var onChange: (@Sendable (pid_t, Change, Duration) -> Void)?

    private let thresholds: Thresholds
    private let now: @Sendable () -> ContinuousClock.Instant
    private let isMainThread: @Sendable () -> Bool
    private let probesInBackground: Bool
    private let states = OSAllocatedUnfairLock(initialState: [pid_t: State]())
    private struct LayoutScope {
        var depth = 0
        var timedOut: Set<pid_t> = []
    }
    private let layoutScope = OSAllocatedUnfairLock(initialState: LayoutScope())
    private let afterMainThreadTurn: @Sendable (@escaping @Sendable () -> Void) -> Void

    public convenience init() {
        self.init(thresholds: Thresholds(), now: { .now }, isMainThread: { Thread.isMainThread },
                  probesInBackground: true)
    }

    init(thresholds: Thresholds, now: @escaping @Sendable () -> ContinuousClock.Instant,
         isMainThread: @escaping @Sendable () -> Bool, probesInBackground: Bool,
         afterMainThreadTurn: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = {
             DispatchQueue.main.async(execute: $0)
         }) {
        self.thresholds = thresholds
        self.now = now
        self.isMainThread = isMainThread
        self.probesInBackground = probesInBackground
        self.afterMainThreadTurn = afterMainThreadTurn
    }

    public func isNotAnswering(_ pid: pid_t) -> Bool {
        states.withLock { $0[pid]?.marked == true }
    }

    /// Makes an Accessibility call to `pid` and learns from how it ended. To a marked
    /// app, main-thread calls and all writes are not sent: they would wait the full
    /// timeout, and a write would queue in the app and land whenever it wakes.
    /// Background reads still go out and act as probes.
    @discardableResult
    public func call(pid: pid_t, _ access: Access, _ body: () -> AXError) -> AXError {
        guard pid > 0 else { return body() }
        let onMain = isMainThread()
        if isNotAnswering(pid), access == .write || onMain { return .cannotComplete }
        if onMain, layoutScope.withLock({ $0.timedOut.contains(pid) }) { return .cannotComplete }
        let began = now()
        let result = body()
        let elapsed = began.duration(to: now())
        record(pid: pid, result: result, elapsed: elapsed)
        if onMain, timedOut(result, after: elapsed) {
            let firstInTurn = layoutScope.withLock { scope -> Bool in
                guard scope.depth > 0 else { return false }
                defer { scope.timedOut.insert(pid) }
                return scope.timedOut.isEmpty
            }
            if firstInTurn {
                afterMainThreadTurn { [weak self] in self?.layoutScope.withLock { $0.timedOut.removeAll() } }
            }
        }
        return result
    }

    /// Inside a layout, an app that timed out on main gets no more main-thread calls until the
    /// main thread next yields: one layout waited out up to 16 timeouts in a row (2026-11-21).
    /// Retries that wait between attempts, such as restoring the focus target, still reach it.
    public func beginLayout() {
        layoutScope.withLock { $0.depth += 1 }
    }

    public func endLayout() {
        layoutScope.withLock { scope in
            scope.depth = max(0, scope.depth - 1)
            if scope.depth == 0 { scope.timedOut.removeAll() }
        }
    }

    private func timedOut(_ result: AXError, after elapsed: Duration) -> Bool {
        result == .cannotComplete && elapsed >= thresholds.timedOutAfter
    }

    public func forget(_ pid: pid_t) {
        _ = states.withLock { $0.removeValue(forKey: pid) }
    }

    func record(pid: pid_t, result: AXError, elapsed: Duration) {
        let timedOut = timedOut(result, after: elapsed)
        guard timedOut || Self.answered(result) else { return }
        let instant = now()
        let (change, startProbe, markedFor): (Change?, Bool, Duration) = states.withLock { states in
            var state = states[pid] ?? State()
            var change: Change?
            var markedFor = Duration.zero
            if timedOut {
                state.answers = 0
                state.firstAnswer = nil
                state.timeouts += 1
                let first = state.firstTimeout ?? instant
                state.firstTimeout = first
                if !state.marked, state.timeouts >= thresholds.timeoutsToMark,
                   first.duration(to: instant) >= thresholds.silenceToMark {
                    state.marked = true
                    state.markedAt = instant
                    change = .notAnswering
                    markedFor = first.duration(to: instant)
                }
            } else if state.marked {
                state.answers += 1
                let first = state.firstAnswer ?? instant
                state.firstAnswer = first
                if state.answers >= thresholds.answersToUnmark, first.duration(to: instant) >= thresholds.spanToUnmark {
                    markedFor = state.markedAt.map { $0.duration(to: instant) } ?? .zero
                    state = State(probing: state.probing)
                    change = .answeringAgain
                }
            } else if state.timeouts > 0 {
                state.answers += 1
                let first = state.firstAnswer ?? instant
                state.firstAnswer = first
                if state.answers >= thresholds.answersToForgive, first.duration(to: instant) >= thresholds.spanToForgive {
                    state = State(probing: state.probing)
                }
            }
            let startProbe = !state.probing && (state.marked || state.timeouts > 0)
            if startProbe { state.probing = true }
            states[pid] = state
            return (change, startProbe, markedFor)
        }
        if let change { onChange?(pid, change, markedFor) }
        if startProbe, probesInBackground { probe(pid: pid) }
    }

    /// Answers that needed the app: anything but a timeout or a refusal made locally.
    static func answered(_ result: AXError) -> Bool {
        switch result {
        case .success, .noValue, .attributeUnsupported, .actionUnsupported,
             .parameterizedAttributeUnsupported, .invalidUIElement: true
        default: false
        }
    }

    /// A queue of its own: each probe of a hung app blocks its thread for the timeout.
    private let probeQueue = DispatchQueue(label: "app.stagehand.responsiveness-probe", qos: .utility)

    private func probe(pid: pid_t) {
        let interval = thresholds.probeInterval.components
        let delay = Double(interval.seconds) + Double(interval.attoseconds) / 1e18
        probeQueue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.probeOnce(pid: pid) }
    }

    private func probeOnce(pid: pid_t) {
        guard kill(pid, 0) == 0 || errno == EPERM else {
            forget(pid)
            return
        }
        let began = now()
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXRoleAttribute as CFString, &value)
        record(pid: pid, result: result, elapsed: began.duration(to: now()))
        let done = states.withLock { states -> Bool in
            guard var state = states[pid] else { return true }
            guard !state.marked, state.timeouts == 0 else { return false }
            state.probing = false
            states[pid] = state
            return true
        }
        if !done { probe(pid: pid) }
    }
}
