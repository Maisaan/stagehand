@preconcurrency import ApplicationServices
import Foundation

public struct MotionWriteSummary: Equatable, Sendable {
    public var requested = 0
    public var sent = 0
    public var acknowledged = 0
    public var unacknowledged = 0
    public var failed = 0
    public var firstAcknowledgedUptime: [String: TimeInterval] = [:]

    public init() {}

    mutating func record(_ result: AXError, windowID: String, finished: TimeInterval) {
        switch result {
        case .success:
            acknowledged += 1
            if firstAcknowledgedUptime[windowID] == nil { firstAcknowledgedUptime[windowID] = finished }
        case .cannotComplete:
            unacknowledged += 1
        default:
            failed += 1
        }
    }
}

final class MotionPositionWriter: @unchecked Sendable {
    private struct Pending {
        let windowID: String
        let element: AXUIElement
        let position: CGPoint
        let generation: UInt64
    }

    private let enhancedUserInterface: EnhancedUserInterfaceSuspension
    private let responsiveness: ApplicationResponsiveness
    private let lock = NSLock()
    private var pending: [pid_t: [String: Pending]] = [:]
    private var draining: Set<pid_t> = []
    private var queues: [pid_t: DispatchQueue] = [:]
    private var summary = MotionWriteSummary()
    private var generation: UInt64 = 0
    private var slowestWrite: Double = 0
    private var lastSent: [String: Double] = [:]
    private var largestGap: [String: Double] = [:]
    private var enhancedUserInterfacePIDs: Set<pid_t> = []

    init(enhancedUserInterface: EnhancedUserInterfaceSuspension, responsiveness: ApplicationResponsiveness) {
        self.enhancedUserInterface = enhancedUserInterface
        self.responsiveness = responsiveness
    }

    func resetStatistics() {
        lock.withLock {
            generation &+= 1
            summary = MotionWriteSummary()
            slowestWrite = 0
            lastSent = [:]
            largestGap = [:]
            enhancedUserInterfacePIDs = []
        }
    }

    struct Statistics {
        let summary: MotionWriteSummary
        let slowestMilliseconds: Int
        let largestGapMilliseconds: [String: Int]
        let enhancedUserInterfacePIDs: Set<pid_t>
    }

    var statistics: Statistics {
        lock.withLock {
            Statistics(summary: summary, slowestMilliseconds: Int(slowestWrite * 1_000),
                       largestGapMilliseconds: largestGap.mapValues { Int($0 * 1_000) },
                       enhancedUserInterfacePIDs: enhancedUserInterfacePIDs)
        }
    }

    func write(windowID: String, pid: pid_t, element: AXUIElement, position: CGPoint) {
        let queue: DispatchQueue? = lock.withLock {
            summary.requested += 1
            pending[pid, default: [:]][windowID] = Pending(windowID: windowID, element: element, position: position,
                                                           generation: generation)
            guard draining.insert(pid).inserted else { return nil }
            return queueLocked(pid: pid)
        }
        queue?.async { self.drain(pid: pid) }
    }

    func raise(pid: pid_t, element: AXUIElement) {
        let queue = lock.withLock { queueLocked(pid: pid) }
        queue.async { [responsiveness] in
            responsiveness.call(pid: pid, .write) { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
        }
    }

    func settle(pid: pid_t) {
        let queue: DispatchQueue? = lock.withLock {
            pending[pid] = nil
            return queues[pid]
        }
        guard let queue else { return }
        MainThreadActivity.during("settle motion writes pid=\(pid)") { queue.sync {} }
    }

    func flush() async {
        let queues: [DispatchQueue] = lock.withLock { Array(self.queues.values) }
        for queue in queues {
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume() }
            }
        }
    }

    func forget(pid: pid_t) {
        settle(pid: pid)
        lock.withLock { _ = queues.removeValue(forKey: pid) }
    }

    private func queueLocked(pid: pid_t) -> DispatchQueue {
        if let queue = queues[pid] { return queue }
        let queue = DispatchQueue(label: "app.stagehand.motion-writes.\(pid)", qos: .userInteractive)
        queues[pid] = queue
        return queue
    }

    private func drain(pid: pid_t) {
        while true {
            let batch: [Pending]? = lock.withLock {
                guard let windows = pending.removeValue(forKey: pid), !windows.isEmpty else {
                    draining.remove(pid)
                    return nil
                }
                return Array(windows.values)
            }
            guard let batch else { return }
            if enhancedUserInterface.prepareForFrameWrite(pid: pid) {
                lock.withLock {
                    if batch[0].generation == generation { enhancedUserInterfacePIDs.insert(pid) }
                }
            }
            for item in batch {
                var position = item.position
                guard let value = AXValueCreate(.cgPoint, &position) else { continue }
                let began = ProcessInfo.processInfo.systemUptime
                var sent = false
                let result = responsiveness.call(pid: pid, .write) {
                    sent = true
                    return AXUIElementSetAttributeValue(item.element, kAXPositionAttribute as CFString, value)
                }
                guard sent else { continue }
                let finished = ProcessInfo.processInfo.systemUptime
                lock.withLock {
                    guard item.generation == generation else { return }
                    summary.sent += 1
                    summary.record(result, windowID: item.windowID, finished: finished)
                    slowestWrite = max(slowestWrite, finished - began)
                    if let previous = lastSent[item.windowID] {
                        largestGap[item.windowID] = max(largestGap[item.windowID] ?? 0, finished - previous)
                    }
                    lastSent[item.windowID] = finished
                }
            }
        }
    }
}
