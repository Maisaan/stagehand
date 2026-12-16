import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    func applicationResponsivenessChanged(pid: pid_t, change: ApplicationResponsiveness.Change, after duration: Duration) {
        diagnostics.record(change.rawValue, details: [
            "pid": String(pid),
            "bundleIdentifier": NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "",
            "milliseconds": String(duration.wholeMilliseconds),
            "running": String(isRunning)
        ])
        switch change {
        case .notAnswering:
            guard isManaging, windows.contains(where: { $0.pid == pid }) else { return }
            setApplicationAside(pid: pid, detectedBy: "responsiveness")
        case .answeringAgain:
            if isRunning {
                rejoinApplication(pid: pid)
                scheduleRefresh(immediately: true)
            } else if windowSystem.hasPendingRecovery {
                retryRecovery(trigger: "application_answering")
            }
        }
    }

    var pidOfWindowUserIsIn: pid_t? {
        let id = windowSystem.lastObservedFocusedWindowID ?? state.focusedWindowID
        return windows.first { $0.id == id }?.pid
    }

    @discardableResult
    func setApplicationAside(pid: pid_t, detectedBy source: String, evenIfUserIsInIt: Bool = false) -> Bool {
        guard evenIfUserIsInIt || pidOfWindowUserIsIn != pid else { return false }
        let removed = removeFromRibbon(forgetFocus: false, event: "application_set_aside", remove: {
            removeApplicationWindows(
                pid: pid, windows: &windows, state: &state,
                restoration: &workspaceRestoration, trackedWindowIDs: windowSystem.trackedWindowIDs
            )
        }, details: { ["pid": String(pid), "detectedBy": source, "windowCount": String($0.count)] })
        guard removed else { return false }
        setAsidePIDs.insert(pid)
        updateSetAsideNotice()
        return true
    }

    func updateSetAsideNotice() {
        let names = Self.applicationNames(setAsidePIDs)
        let notice = names.isEmpty ? nil : names.count == 1
            ? "\(names[0]) isn't responding. Stagehand set its windows aside and will bring them back when it responds."
            : "\(names.joined(separator: ", ")) aren't responding. Stagehand set their windows aside and will bring them back when they respond."
        if notice != nil || (warning != nil && warning == setAsideNotice) { warning = notice }
        setAsideNotice = notice
    }

    func setAsideApplicationsLeftBehind() {
        let focusedPID = focusedWindow?.pid
        let left = Set(windows.map(\.pid)).filter { $0 != focusedPID && windowSystem.isApplicationNotAnswering(pid: $0) }
        for pid in left.sorted() { setApplicationAside(pid: pid, detectedBy: "navigation", evenIfUserIsInIt: true) }
    }

    func rejoinApplication(pid: pid_t) {
        guard setAsidePIDs.remove(pid) != nil else { return }
        diagnostics.record("application_rejoined", details: ["pid": String(pid)])
        updateSetAsideNotice()
        scheduleRefresh(immediately: true)
    }
}
