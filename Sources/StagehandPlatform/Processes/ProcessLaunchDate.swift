import AppKit
import Darwin

public enum ProcessLaunchDate {
    public static func launchDate(for app: NSRunningApplication) -> Date? {
        app.launchDate ?? kernelStartDate(pid: app.resolvedProcessIdentifier)
    }

    public static func launchDate(pid: pid_t) -> Date? {
        if let app = NSRunningApplication(processIdentifier: pid) { return launchDate(for: app) }
        return kernelStartDate(pid: pid)
    }

    static func kernelStartDate(pid: pid_t) -> Date? {
        guard pid > 0 else { return nil }
        guard let (info, size) = KernelProcessInfo.record(pid: pid),
              size == MemoryLayout<kinfo_proc>.stride,
              info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_starttime
        guard start.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }
}
