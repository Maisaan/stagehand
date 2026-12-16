import AppKit
import Darwin
import Foundation

public enum ProcessLiveness {
    nonisolated static func isAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        guard let (info, size) = KernelProcessInfo.record(pid: pid),
              size >= MemoryLayout<kinfo_proc>.size else { return false }
        return Int32(info.kp_proc.p_stat) != Int32(SZOMB) && (info.kp_proc.p_flag & P_WEXIT) == 0
    }

    @MainActor
    public static func isLive(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && isAlive(app.resolvedProcessIdentifier)
    }

    nonisolated static func hasOnScreenWindow(pid: pid_t) -> Bool? {
        guard pid > 0 else { return nil }
        let windows = WindowServerWindows.onScreenFrontToBack()
        return windows.isEmpty ? nil : windows.contains { $0.ownerPID == pid }
    }
}
