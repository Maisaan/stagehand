import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    /// An AX callback's window, labeled apart from the reads that follow it.
    func identifiedWindowID(_ element: AXUIElement) -> String? {
        MainThreadActivity.during("identify window") { identityMatcher().directWindowID(of: element) }
    }

    func identitySnapshot() -> WindowIdentitySnapshot {
        WindowIdentitySnapshot(
            windows: windows.map { id, tracked in
                .init(id: id, pid: tracked.record.pid, number: tracked.windowNumber,
                      element: tracked.element, admitted: tracked.isAdmitted)
            },
            owned: ownedWindows.map { ($0.element, $0.parentID) }
        )
    }

    func identityMatcher() -> WindowIdentityMatcher {
        WindowIdentityMatcher(accessibility: accessibility, snapshot: identitySnapshot())
    }
}
