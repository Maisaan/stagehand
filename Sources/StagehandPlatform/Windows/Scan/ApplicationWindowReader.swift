import AppKit
@preconcurrency import ApplicationServices
import os

struct ApplicationWindowReader: Sendable {
    let pids: [pid_t]
    let identities: WindowIdentityMatcher

    private var accessibility: AccessibilityClient { identities.accessibility }

    /// Apps are read in parallel: each slow app waits out the messaging timeout, and read
    /// one after another those waits added up (three at once made a 330 ms scan, 2026-11-21).
    func readAll() -> [pid_t: ApplicationWindowRead] {
        // A pid listed twice must not trap mid-scan with windows parked: it is read once.
        let pids = Array(Set(self.pids))
        let reads = OSAllocatedUnfairLock(initialState: [pid_t: ApplicationWindowRead]())
        DispatchQueue.concurrentPerform(iterations: pids.count) { index in
            let application = read(pid: pids[index])
            reads.withLock { $0[pids[index]] = application }
        }
        return reads.withLock { $0 }
    }

    private func read(pid: pid_t) -> ApplicationWindowRead {
        // Read like a busy app's list, so its windows keep their places; the probe asks it instead.
        guard !accessibility.responsiveness.isNotAnswering(pid) else { return ApplicationWindowRead(windowsStatus: .cannotComplete, candidates: nil) }
        let appElement = AXUIElementCreateApplication(pid)
        let windowList = accessibility.copyAttribute(appElement, kAXWindowsAttribute)
        guard let elements = windowList.value as? [AXUIElement] else {
            return ApplicationWindowRead(windowsStatus: windowList.error, candidates: nil)
        }
        let basics = elements.map { (element: $0, windowNumber: accessibility.windowNumber($0), metadata: WindowScanMetadata.read($0, accessibility: accessibility)) }
        let appMain = accessibility.elementAttribute(appElement, kAXMainWindowAttribute)
        let owners = basics.map { candidate -> AXUIElement? in
            guard let owner = accessibility.explicitOwner(of: candidate.element, candidates: candidate.metadata.ownerCandidates,
                                            application: appElement) ?? (candidate.metadata.modal ? appMain : nil),
                  !accessibility.sameWindow(candidate.element, owner) else { return nil }
            return owner
        }
        let childFlags = basics.indices.map { index in
            owners[index].map { owner in
                basics.indices.contains { other in
                    other != index &&
                    basics[other].metadata.subrole == kAXStandardWindowSubrole &&
                    accessibility.sameWindow(basics[other].element, owner)
                } || identities.directWindowID(of: owner) != nil
            } ?? false
        }
        let candidates = basics.indices.map { index -> ApplicationWindowRead.Candidate in
            let candidate = basics[index]
            let owner = owners[index]
            let isChild = childFlags[index]
            let hostsTrackedChild = !isChild &&
                basics.indices.contains { other in
                    childFlags[other] && owners[other].map { accessibility.sameWindow(candidate.element, $0) } == true
                } && identities.directWindowID(of: candidate.element) != nil
            var ownerPID: pid_t = 0
            let hasOwnerPID = owner.map { AXUIElementGetPid($0, &ownerPID) == .success } ?? false
            let metadata = candidate.metadata
            let isUnattachedDialog = !isChild && owner == nil && metadata.subrole == kAXDialogSubrole
            let eligible = !isChild &&
                (metadata.subrole == kAXStandardWindowSubrole || hostsTrackedChild || isUnattachedDialog) &&
                metadata.minimized == false && metadata.fullscreen.error != .cannotComplete &&
                metadata.fullscreen.value as? Bool != true &&
                (metadata.frame.map { $0.width > 1 && $0.height > 1 } ?? false)
            func settable(_ name: String) -> (status: AXError, value: Bool) {
                var value: DarwinBoolean = false
                let status = accessibility.responsiveness.call(pid: pid, .read) {
                    AXUIElementIsAttributeSettable(candidate.element, name as CFString, &value)
                }
                return (status, value.boolValue)
            }
            let movable = eligible ? settable(kAXPositionAttribute) : nil
            return ApplicationWindowRead.Candidate(
                element: candidate.element,
                windowNumber: candidate.windowNumber,
                metadata: metadata,
                owner: owner,
                ownerPID: hasOwnerPID ? ownerPID : nil,
                ownerNumber: isChild ? owner.flatMap { accessibility.windowNumber($0) } : nil,
                isChild: isChild,
                hostsTrackedChild: hostsTrackedChild,
                isUnattachedDialog: isUnattachedDialog,
                movable: movable,
                resizable: movable?.value == true ? settable(kAXSizeAttribute) : nil
            )
        }
        return ApplicationWindowRead(windowsStatus: windowList.error, candidates: candidates)
    }
}
