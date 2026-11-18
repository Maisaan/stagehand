import ApplicationServices
import Foundation

/// An assistive client can turn on AXEnhancedUserInterface for an app (Chrome
/// keeps it on once any client asks). AppKit then animates every accessibility
/// move and resize while answering the write at once, so ribbon motion lands in
/// the app late and readbacks see the frame mid-animation. The attribute is off
/// while Stagehand writes an app's frames and comes back on once the app's
/// windows have been still for `quietPeriod`.
final class EnhancedUserInterfaceSuspension: @unchecked Sendable {
    private struct Burst {
        var suspended: Bool
        var lastWrite: TimeInterval
    }

    private static let attributeName = "AXEnhancedUserInterface"

    private let quietPeriod: TimeInterval
    private let responsiveness: ApplicationResponsiveness
    private let lock = NSLock()
    private var bursts: [pid_t: Burst] = [:]
    private let restoreQueue = DispatchQueue(label: "app.stagehand.enhanced-user-interface", qos: .utility)

    init(quietPeriod: TimeInterval = 1, responsiveness: ApplicationResponsiveness) {
        self.quietPeriod = quietPeriod
        self.responsiveness = responsiveness
    }

    /// Call before writing a frame to one of the app's windows. The first write
    /// of a burst reads the attribute once; later writes cost only the lock.
    /// Returns whether the app's attribute is held off.
    @discardableResult
    func prepareForFrameWrite(pid: pid_t) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let existing: Burst? = lock.withLock {
            if bursts[pid] != nil { bursts[pid]?.lastWrite = now }
            return bursts[pid]
        }
        if let existing { return existing.suspended }
        // The frame write that follows is not sent either.
        guard !responsiveness.isNotAnswering(pid) else { return false }
        lock.withLock { bursts[pid] = Burst(suspended: false, lastWrite: now) }
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        let enabled = responsiveness.call(pid: pid, .read) {
            AXUIElementCopyAttributeValue(app, Self.attributeName as CFString, &value)
        } == .success && (value as? Bool) == true
        let suspended = enabled && responsiveness.call(pid: pid, .write) {
            AXUIElementSetAttributeValue(app, Self.attributeName as CFString, kCFBooleanFalse)
        } == .success
        lock.withLock { bursts[pid]?.suspended = suspended }
        scheduleRestore(pid: pid, after: quietPeriod)
        return suspended
    }

    /// Turns the attribute back on for every app now; for Stop and quit. An app that
    /// is not answering keeps its obligation and is turned back on once it answers.
    func restoreAll() {
        let pids: [pid_t] = lock.withLock {
            let suspended = bursts.filter(\.value.suspended).map(\.key)
            bursts.removeAll()
            return suspended
        }
        for pid in pids { setEnabled(pid: pid) }
    }

    func forget(pid: pid_t) {
        lock.withLock { _ = bursts.removeValue(forKey: pid) }
    }

    private func scheduleRestore(pid: pid_t, after delay: TimeInterval) {
        restoreQueue.asyncAfter(deadline: .now() + delay) { [self] in
            let now = ProcessInfo.processInfo.systemUptime
            enum Next { case none, wait(TimeInterval), restore }
            let next: Next = lock.withLock {
                guard let burst = bursts[pid] else { return .none }
                let still = now - burst.lastWrite
                if still < quietPeriod { return .wait(quietPeriod - still) }
                bursts.removeValue(forKey: pid)
                return burst.suspended ? .restore : .none
            }
            switch next {
            case .none: break
            case .wait(let remaining): scheduleRestore(pid: pid, after: remaining)
            case .restore: setEnabled(pid: pid)
            }
        }
    }

    /// Keeps the obligation until the app answers the write, so a write not sent or
    /// timed out is tried again; it ends with the process (`forget`).
    private func setEnabled(pid: pid_t) {
        let result = responsiveness.call(pid: pid, .write) {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), Self.attributeName as CFString, kCFBooleanTrue)
        }
        guard result == .cannotComplete else { return }
        lock.withLock {
            if bursts[pid] == nil { bursts[pid] = Burst(suspended: true, lastWrite: ProcessInfo.processInfo.systemUptime) }
        }
        scheduleRestore(pid: pid, after: quietPeriod)
    }
}
