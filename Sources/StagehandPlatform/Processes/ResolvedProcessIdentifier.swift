import AppKit
import Darwin

extension NSRunningApplication {
    public var resolvedProcessIdentifier: pid_t {
        let pid = processIdentifier
        return pid > 0 ? pid : ProcessIdentifierResolver.shared.pid(for: self)
    }
}

final class ProcessIdentifierResolver: @unchecked Sendable {
    static let shared = ProcessIdentifierResolver()

    private struct Key: Hashable {
        let path: String
        let launchDate: Date?
    }

    private let lock = NSLock()
    private var resolved: [Key: pid_t] = [:]
    private var failedAt: [Key: TimeInterval] = [:]
    private static let retrySeconds: TimeInterval = 2

    func pid(for app: NSRunningApplication) -> pid_t {
        guard let path = app.executableURL?.resolvingSymlinksInPath().path else { return -1 }
        let key = Key(path: path, launchDate: app.launchDate)
        let now = ProcessInfo.processInfo.systemUptime
        let cached: (pid: pid_t?, recentlyFailed: Bool) = lock.withLock {
            let pid = resolved[key]
            let recentlyFailed = failedAt[key].map { now - $0 < Self.retrySeconds } ?? false
            return (pid, recentlyFailed)
        }
        if let pid = cached.pid {
            switch Self.executablePath(pid: pid) {
            case nil, path?: return pid
            default:
                lock.withLock {
                    if resolved[key] == pid { resolved.removeValue(forKey: key) }
                }
            }
        }
        if cached.recentlyFailed { return -1 }
        guard let pid = Self.findProcess(path: path, launchDate: app.launchDate) else {
            lock.withLock { failedAt[key] = ProcessInfo.processInfo.systemUptime }
            return -1
        }
        lock.withLock {
            failedAt.removeValue(forKey: key)
            resolved[key] = pid
        }
        return pid
    }

    static func findProcess(path: String, launchDate: Date?) -> pid_t? {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(capacity) + 64)
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        guard count > 0 else { return nil }
        let targetName = URL(fileURLWithPath: path).lastPathComponent
        let suffix = "/" + targetName
        var buffer = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
        var matches: [pid_t] = []
        for pid in pids.prefix(Int(count)) where pid > 0 {
            guard let raw = rawExecutablePath(pid: pid, buffer: &buffer) else { continue }
            if raw == path {
                matches.append(pid)
            } else if raw.hasSuffix(suffix) || raw == targetName,
                      URL(fileURLWithPath: raw).resolvingSymlinksInPath().path == path {
                matches.append(pid)
            }
        }
        guard let launchDate, matches.count > 1 else { return matches.first }
        return matches.min { lhs, rhs in
            let lhsGap = ProcessLaunchDate.kernelStartDate(pid: lhs).map { abs($0.timeIntervalSince(launchDate)) } ?? .infinity
            let rhsGap = ProcessLaunchDate.kernelStartDate(pid: rhs).map { abs($0.timeIntervalSince(launchDate)) } ?? .infinity
            return lhsGap < rhsGap
        }
    }

    static func executablePath(pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
        guard let raw = rawExecutablePath(pid: pid, buffer: &buffer) else { return nil }
        return URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
    }

    private static func rawExecutablePath(pid: pid_t, buffer: inout [UInt8]) -> String? {
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }
}
