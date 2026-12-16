import CoreFoundation
import Darwin
import Foundation
import QuartzCore
import StagehandPlatform

final class MainThreadWatchdog: @unchecked Sendable {
    static let interval: TimeInterval = 0.05
    static let thresholdMilliseconds = 50
    static let sampleInterval: TimeInterval = 0.01
    static let defaultIdleParkDelay: TimeInterval = 0.5

    private final class State: @unchecked Sendable {
        let condition = NSCondition()
        var enabled = false
        var stopped = false
        var mainRunLoopAwake = true
        var lastActivity = CACurrentMediaTime()
        var parked = false
        var pingCount = 0
        var samples: [String: Int] = [:]
        let idleParkDelay: TimeInterval
        let report: @MainActor (_ waitedMilliseconds: Int, _ activity: String, _ details: [String: String]) -> Void
        let mainThreadPort: thread_act_t

        init(
            idleParkDelay: TimeInterval,
            mainThreadPort: thread_act_t,
            report: @escaping @MainActor (_ waitedMilliseconds: Int, _ activity: String, _ details: [String: String]) -> Void
        ) {
            self.idleParkDelay = idleParkDelay
            self.mainThreadPort = mainThreadPort
            self.report = report
        }

        func setEnabled(_ value: Bool) {
            condition.lock()
            enabled = value
            if value {
                lastActivity = CACurrentMediaTime()
                parked = false
                condition.signal()
            }
            condition.unlock()
        }

        func runLoopActivityChanged(_ activity: CFRunLoopActivity) {
            let now = CACurrentMediaTime()
            condition.lock()
            if activity == .beforeWaiting {
                mainRunLoopAwake = false
                lastActivity = now
            } else if activity == .afterWaiting {
                mainRunLoopAwake = true
                lastActivity = now
                if parked && enabled {
                    parked = false
                    condition.signal()
                }
            }
            condition.unlock()
        }

        func stop() {
            condition.lock()
            stopped = true
            parked = false
            condition.broadcast()
            condition.unlock()
        }

        func run() {
            while true {
                condition.lock()
                while !stopped {
                    if !enabled {
                        parked = true
                        condition.wait()
                        continue
                    }
                    if !mainRunLoopAwake {
                        let remaining = idleParkDelay - (CACurrentMediaTime() - lastActivity)
                        if remaining <= 0 {
                            parked = true
                            condition.wait()
                            continue
                        }
                        condition.wait(until: Date(timeIntervalSinceNow: min(MainThreadWatchdog.interval, remaining)))
                        continue
                    }
                    break
                }
                if stopped {
                    condition.unlock()
                    return
                }
                samples.removeAll()
                pingCount += 1
                condition.unlock()

                let posted = CACurrentMediaTime()
                let cpuBefore = MainThreadSampling.cpuMicroseconds(mainThreadPort)
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { [weak self] in
                    let waited = Int((CACurrentMediaTime() - posted) * 1_000)
                    if let self, waited >= MainThreadWatchdog.thresholdMilliseconds {
                        let activity = MainThreadWatchdog.summary(self.takeSamples())
                        var details = ["postedUptimeMs": ChangeTrace.milliseconds(posted)]
                        if let cpuBefore, let cpuAfter = MainThreadSampling.cpuMicroseconds(self.mainThreadPort) {
                            details["mainThreadCPUMilliseconds"] = String((cpuAfter - cpuBefore) / 1_000)
                        }
                        if let load = MainThreadSampling.oneMinuteLoadAverage() {
                            details["loadAverage"] = String(format: "%.1f", load)
                        }
                        MainActor.assumeIsolated { self.report(waited, activity, details) }
                    }
                    answered.signal()
                }
                while answered.wait(timeout: .now() + MainThreadWatchdog.sampleInterval) == .timedOut {
                    let label = MainThreadActivity.current ?? "unlabeled"
                    condition.lock()
                    samples[label, default: 0] += 1
                    condition.unlock()
                }
                condition.lock()
                if !stopped && enabled {
                    condition.wait(until: Date(timeIntervalSinceNow: MainThreadWatchdog.interval))
                }
                condition.unlock()
            }
        }

        private func takeSamples() -> [String: Int] {
            condition.lock()
            defer { condition.unlock() }
            return samples
        }
    }

    private let state: State
    private let observer: CFRunLoopObserver?

    init(
        idleParkDelay: TimeInterval = MainThreadWatchdog.defaultIdleParkDelay,
        observesMainRunLoop: Bool = true,
        report: @escaping @MainActor (_ waitedMilliseconds: Int, _ activity: String, _ details: [String: String]) -> Void
    ) {
        let port: thread_act_t = Thread.isMainThread ? pthread_mach_thread_np(pthread_self()) : 0
        let state = State(idleParkDelay: idleParkDelay, mainThreadPort: port, report: report)
        self.state = state
        if observesMainRunLoop {
            let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
            let observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, activities, true, 0) { [weak state] _, activity in
                state?.runLoopActivityChanged(activity)
            }
            self.observer = observer
            if let observer {
                CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            }
        } else {
            self.observer = nil
        }
        Thread.detachNewThread {
            Thread.current.name = "app.stagehand.main-thread-watchdog"
            state.run()
        }
    }

    deinit {
        if let observer { CFRunLoopObserverInvalidate(observer) }
        state.stop()
    }

    func setEnabled(_ value: Bool) {
        state.setEnabled(value)
        MainThreadActivity.setEnabled(value)
    }

    var isParked: Bool {
        state.condition.lock()
        defer { state.condition.unlock() }
        return state.parked
    }

    var pingCount: Int {
        state.condition.lock()
        defer { state.condition.unlock() }
        return state.pingCount
    }

    func noteRunLoopActivity(_ activity: CFRunLoopActivity) {
        state.runLoopActivityChanged(activity)
    }

    static func summary(_ samples: [String: Int]) -> String {
        guard !samples.isEmpty else { return "none" }
        return samples.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(3).map { "\($0.key) x\($0.value)" }.joined(separator: ", ")
    }
}
