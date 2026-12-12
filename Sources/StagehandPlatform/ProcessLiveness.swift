import AppKit
import Darwin
import Foundation

/// Kernel process liveness and on-screen window checks used to close the gap between
/// `exit1()` / `WindowServer` process death and `NSRunningApplication.isTerminated`.
enum ProcessLiveness {
    /// True while the kernel still has a live, non-exiting process record for `pid`.
    /// Checks `P_WEXIT` and `SZOMB`, which are visible before `launchservicesd` delivers
    /// `NSWorkspace.didTerminateApplicationNotification` or sets `isTerminated`.
    nonisolated static func isAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let status = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard status == 0, size >= MemoryLayout<kinfo_proc>.size else { return false }
        return Int32(info.kp_proc.p_stat) != Int32(SZOMB) && (info.kp_proc.p_flag & P_WEXIT) == 0
    }

    /// True when AppKit still reports the process running and the kernel has not begun exiting it.
    @MainActor
    static func isLive(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && isAlive(app.resolvedProcessIdentifier)
    }

    /// Nil when the window list cannot establish that a system dialog is absent.
    nonisolated static func hasOnScreenWindow(pid: pid_t) -> Bool? {
        guard pid > 0, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]], !list.isEmpty else { return nil }
        for window in list {
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t else { return nil }
            if owner == pid { return true }
        }
        return false
    }
}
