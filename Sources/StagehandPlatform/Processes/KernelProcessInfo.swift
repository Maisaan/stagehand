import Darwin

enum KernelProcessInfo {
    /// The kernel process table's record for `pid`, with the size sysctl wrote,
    /// or nil when the read failed.
    static func record(pid: pid_t) -> (info: kinfo_proc, size: Int)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        return (info, size)
    }
}
