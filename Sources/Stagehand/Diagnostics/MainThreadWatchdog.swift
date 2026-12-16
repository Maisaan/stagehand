import Darwin
import Foundation
import QuartzCore
import StagehandPlatform

final class MainThreadWatchdog: @unchecked Sendable {
    static let interval: TimeInterval = 0.05
    static let thresholdMilliseconds = 50
    static let sampleInterval: TimeInterval = 0.01

    private let lock = NSLock()
    private var enabled = false
    private var samples: [String: Int] = [:]
    private let report: @MainActor (_ waitedMilliseconds: Int, _ activity: String, _ details: [String: String]) -> Void
    private let mainThreadPort: thread_act_t = Thread.isMainThread ? pthread_mach_thread_np(pthread_self()) : 0

    init(report: @escaping @MainActor (_ waitedMilliseconds: Int, _ activity: String, _ details: [String: String]) -> Void) {
        self.report = report
        Thread.detachNewThread { [weak self] in
            Thread.current.name = "app.stagehand.main-thread-watchdog"
            while let self {
                guard self.lock.withLock({ self.enabled }) else {
                    Thread.sleep(forTimeInterval: 1)
                    continue
                }
                let posted = CACurrentMediaTime()
                let cpuBefore = MainThreadSampling.cpuMicroseconds(self.mainThreadPort)
                let answered = DispatchSemaphore(value: 0)
                self.lock.withLock { self.samples.removeAll() }
                DispatchQueue.main.async {
                    let waited = Int((CACurrentMediaTime() - posted) * 1_000)
                    if waited >= Self.thresholdMilliseconds {
                        let activity = Self.summary(self.lock.withLock { self.samples })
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
                while answered.wait(timeout: .now() + Self.sampleInterval) == .timedOut {
                    let label = MainThreadActivity.current ?? "unlabeled"
                    self.lock.withLock { self.samples[label, default: 0] += 1 }
                }
                Thread.sleep(forTimeInterval: Self.interval)
            }
        }
    }

    func setEnabled(_ value: Bool) {
        lock.withLock { enabled = value }
        MainThreadActivity.setEnabled(value)
    }

    static func summary(_ samples: [String: Int]) -> String {
        guard !samples.isEmpty else { return "none" }
        return samples.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(3).map { "\($0.key) x\($0.value)" }.joined(separator: ", ")
    }
}
