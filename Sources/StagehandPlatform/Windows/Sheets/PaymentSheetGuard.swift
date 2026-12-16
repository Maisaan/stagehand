import CoreGraphics
import Foundation

enum PaymentSheetGuard {
    static func isProtectedPaymentExecutablePath(_ path: String) -> Bool {
        path.hasSuffix("/com.apple.PassKit.PaymentAuthorizationUIExtension")
    }

    /// Read the process table once. The kernel stores a truncated executable name,
    /// so verify only matching candidates by path instead of opening every process.
    static func paymentExtensionPIDs() -> Set<pid_t>? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var bytes = 0
        guard sysctl(&mib, 4, nil, &bytes, nil, 0) == 0, bytes > 0 else { return nil }
        let stride = MemoryLayout<kinfo_proc>.stride
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: bytes / stride + 64)
        let status = processes.withUnsafeMutableBytes { buffer in
            bytes = buffer.count
            return sysctl(&mib, 4, buffer.baseAddress, &bytes, nil, 0)
        }
        guard status == 0, bytes >= stride else { return nil }
        var matches = Set<pid_t>()
        let executable = "com.apple.PassKit.PaymentAuthorizationUIExtension"
        for process in processes.prefix(bytes / stride) {
            let candidate = withUnsafeBytes(of: process.kp_proc.p_comm) { bytes in
                let name = bytes.prefix { $0 != 0 }
                return !name.isEmpty && executable.utf8.starts(with: name)
            }
            guard candidate else { continue }
            let pid = process.kp_proc.p_pid
            guard let path = ProcessIdentifierResolver.executablePath(pid: pid) else { return nil }
            if isProtectedPaymentExecutablePath(path) { matches.insert(pid) }
        }
        return matches
    }

    /// A hosted payment view may have no separate WindowServer entry. In that
    /// case, or when the lookup failed, do not draw on a possibly protected sheet.
    static func avoidsSheetOverlay(
        sheetPID: pid_t, frame: CGRect, paymentPIDs: Set<pid_t>?,
        windows: [(pid: pid_t, windowNumber: CGWindowID, frame: CGRect)]
    ) -> Bool {
        guard let paymentPIDs, sheetPID > 0 else { return true }
        return paymentPIDs.contains { pid in
            if pid == sheetPID { return true }
            let visible = windows.filter { $0.pid == pid && !$0.frame.isEmpty }
            return visible.isEmpty || visible.contains { $0.frame.intersects(frame) }
        }
    }
}
