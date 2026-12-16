import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    /// Runs one focus attempt's Accessibility calls on a background queue. A busy
    /// target app answers each call only when its run loop is free; waiting on the
    /// main thread would stall ribbon motion, gestures, and the keyboard tap.
    /// AppKit activation stays on the main actor, in the original order.
    @MainActor
    final class FocusDriver: WindowFocusDriving {
        private struct Context: @unchecked Sendable {
            let system: WindowSystem
            let target: AXUIElement
            let targetID: String
            let targetPID: pid_t
            let appElement: AXUIElement
            let systemElement: AXUIElement
            let identities: IdentitySnapshot
        }

        private struct Step: Sendable {
            let name: String
            let status: Int32?
            var accepted: Bool? = nil
        }

        private static let windowTargetOperations: Set<String> = ["raise", "setMain", "setFocused"]

        let targetPID: Int32
        private let context: Context
        private let app: NSRunningApplication
        private let start = ContinuousClock.now
        private let recordsDiagnostics: Bool
        private var canSetFocusedWindow = false
        private var focusBelongsToOwnedWindow = false
        private var targetDestroyed = false
        private(set) var targetUnresponsive = false
        var targetNotAnswering: Bool { context.system.responsiveness.isNotAnswering(targetPID) }
        var targetUnavailable: Bool {
            targetDestroyed || !ProcessLiveness.isLive(app) || context.system.windows[context.targetID] == nil
        }

        init(system: WindowSystem, tracked: TrackedWindow, app: NSRunningApplication, recordsDiagnostics: Bool) {
            targetPID = tracked.record.pid
            context = Context(system: system, target: tracked.element, targetID: tracked.record.id,
                              targetPID: tracked.record.pid,
                              appElement: AXUIElementCreateApplication(tracked.record.pid),
                              systemElement: system.systemElement, identities: system.identitySnapshot())
            self.app = app
            self.recordsDiagnostics = recordsDiagnostics
        }

        var elapsedMilliseconds: Int {
            start.duration(to: .now).wholeMilliseconds
        }

        func prepare() async -> [WindowFocusReport.Operation] {
            guard !Task.isCancelled, !targetUnavailable else { return [] }
            let context = self.context
            let (owned, settable) = await Self.accessibility { () -> (Bool, Step?) in
                // Focus already inside the target's sheet or dialog needs only activation.
                if let focused = context.system.accessibility.elementAttribute(context.appElement, kAXFocusedWindowAttribute) {
                    let isSheet = context.system.accessibility.attribute(focused, kAXRoleAttribute) as? String == kAXSheetRole
                    let owned = context.system.trackedWindowID(matching: focused, in: context.identities) == context.targetID
                        && (isSheet || context.system.directTrackedWindowID(matching: focused, in: context.identities) == nil)
                    if owned { return (true, nil) }
                }
                var writable: DarwinBoolean = false
                let status = AXUIElementIsAttributeSettable(context.appElement, kAXFocusedWindowAttribute as CFString, &writable)
                return (false, Step(name: "isFocusedWindowSettable", status: status.rawValue, accepted: writable.boolValue))
            }
            focusBelongsToOwnedWindow = owned
            canSetFocusedWindow = settable?.accepted == true
            var operations = record(settable.map { [$0] } ?? [])
            guard !Task.isCancelled, !targetUnavailable else { return operations }
            if app.isHidden { operations += record([Step(name: "unhide", status: nil, accepted: app.unhide())]) }
            if !owned { operations += await activationOperations(resync: false) }
            guard !Task.isCancelled, !targetUnavailable else { return operations }
            let activated = MainThreadActivity.during("activate pid=\(targetPID)") { app.activate(options: []) }
            operations += record([Step(name: "activate", status: nil, accepted: activated)])
            return operations
        }

        /// An owned sheet keeps its keyboard focus. During recovery the app itself
        /// still needs to be brought forward after Stagehand took focus.
        private func activationOperations(resync: Bool) async -> [WindowFocusReport.Operation] {
            let context = self.context
            let owned = focusBelongsToOwnedWindow
            let canSetFocusedWindow = self.canSetFocusedWindow
            return record(await Self.accessibility {
                guard ProcessLiveness.isAlive(context.targetPID) else { return [] }
                var steps: [Step] = []
                if !owned {
                    let raiseStatus = AXUIElementPerformAction(context.target, kAXRaiseAction as CFString).rawValue
                    steps.append(Step(name: "raise", status: raiseStatus))
                    if raiseStatus == AXError.invalidUIElement.rawValue || !ProcessLiveness.isAlive(context.targetPID) {
                        return steps
                    }
                    let mainStatus = AXUIElementSetAttributeValue(
                        context.target, kAXMainAttribute as CFString, kCFBooleanTrue).rawValue
                    steps.append(Step(name: "setMain", status: mainStatus))
                    if mainStatus == AXError.invalidUIElement.rawValue || !ProcessLiveness.isAlive(context.targetPID) {
                        return steps
                    }
                    if canSetFocusedWindow {
                        steps.append(Step(name: "setFocusedWindow", status: AXUIElementSetAttributeValue(
                            context.appElement, kAXFocusedWindowAttribute as CFString, context.target).rawValue))
                    }
                }
                guard ProcessLiveness.isAlive(context.targetPID) else { return steps }
                steps.append(Step(name: resync ? "resyncSetFrontmost" : "setFrontmost", status: AXUIElementSetAttributeValue(
                    context.appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue).rawValue))
                return steps
            })
        }

        func requestFocus(attempt: Int) async -> [WindowFocusReport.Operation] {
            guard !focusBelongsToOwnedWindow, !targetNotAnswering, !targetUnavailable else { return [] }
            let context = self.context
            let canSetFocusedWindow = self.canSetFocusedWindow
            return record(await Self.accessibility {
                guard ProcessLiveness.isAlive(context.targetPID) else { return [] }
                var steps: [Step] = []
                if attempt % 4 == 0 {
                    let raiseStatus = AXUIElementPerformAction(
                        context.target, kAXRaiseAction as CFString).rawValue
                    steps.append(Step(name: "raise", status: raiseStatus))
                    if raiseStatus == AXError.invalidUIElement.rawValue || !ProcessLiveness.isAlive(context.targetPID) {
                        return steps
                    }
                    if canSetFocusedWindow {
                        steps.append(Step(name: "setFocusedWindow", status: AXUIElementSetAttributeValue(
                            context.appElement, kAXFocusedWindowAttribute as CFString, context.target).rawValue))
                    }
                }
                guard ProcessLiveness.isAlive(context.targetPID) else { return steps }
                steps.append(Step(name: "setFocused", status: AXUIElementSetAttributeValue(
                    context.target, kAXFocusedAttribute as CFString, kCFBooleanTrue).rawValue))
                return steps
            })
        }

        func resyncStuckActivation(lastObservation: WindowFocusReport.Observation) async -> WindowFocusResync {
            guard !Task.isCancelled, !targetUnavailable, !app.isActive else {
                return WindowFocusResync(resynced: false, operations: [])
            }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            guard NSWorkspace.shared.frontmostApplication?.resolvedProcessIdentifier != ownPID else {
                return WindowFocusResync(resynced: false, operations: [])
            }
            let context = self.context
            let axFrontmost = await Self.accessibility { () -> (status: Int32, frontmost: Bool) in
                let result = context.system.accessibility.copyAttribute(context.appElement, kAXFrontmostAttribute)
                return (result.error.rawValue, (result.value as? Bool) == true)
            }
            var operations = record([Step(name: "axFrontmostCheck", status: axFrontmost.status,
                                          accepted: axFrontmost.frontmost)])
            guard !Task.isCancelled, !targetUnavailable, !app.isActive else {
                return WindowFocusResync(resynced: false, operations: operations)
            }
            let frontmost = NSWorkspace.shared.frontmostApplication
            let frontPID = frontmost?.resolvedProcessIdentifier
            let frontBundle = frontmost?.bundleIdentifier
            let frontmostHasWindow: Bool?
            if frontBundle == "com.apple.loginwindow", let frontPID {
                frontmostHasWindow = await Self.accessibility { ProcessLiveness.hasOnScreenWindow(pid: frontPID) }
            } else {
                frontmostHasWindow = nil
            }
            let decision = WindowFocusAttempt.recoveryDecision(
                targetReportsAXFrontmost: axFrontmost.frontmost,
                frontmostPID: frontPID,
                frontmostBundleIdentifier: frontBundle,
                frontmostHasOnScreenWindow: frontmostHasWindow,
                ownPID: ownPID
            )
            // Either background read may have outlived the frontmost app we observed.
            let unchanged = frontPID == lastObservation.frontmostPID &&
                NSWorkspace.shared.frontmostApplication?.resolvedProcessIdentifier == frontPID
            let responsive = !targetUnresponsive && !targetNotAnswering
            let allowed = unchanged && responsive && decision.shouldActivate
            if recordsDiagnostics {
                let reason = !unchanged ? "frontmostChanged" : !responsive ? "unresponsive" : decision.rawValue
                operations.append(.init("resyncDecision.\(reason)", accepted: allowed))
            }
            guard allowed, !Task.isCancelled, !targetUnavailable, !app.isActive else {
                return WindowFocusResync(resynced: false, operations: operations)
            }
            MainThreadActivity.during("resync ownActivate") { OwnApplication.activate() }
            let bounceDeadline = ContinuousClock.now.advanced(
                by: .milliseconds(WindowTuning.focusResyncBounceDeadlineMilliseconds)
            )
            while ContinuousClock.now < bounceDeadline {
                if Task.isCancelled || targetUnavailable {
                    return WindowFocusResync(resynced: false, operations: operations)
                }
                if NSApp?.isActive == true &&
                    NSWorkspace.shared.frontmostApplication?.resolvedProcessIdentifier == ownPID {
                    break
                }
                do { try await wait(milliseconds: 8) } catch {
                    return WindowFocusResync(resynced: false, operations: operations)
                }
            }
            let ownActivated = NSApp?.isActive == true
                || NSWorkspace.shared.frontmostApplication?.resolvedProcessIdentifier == ownPID
            operations += record([Step(name: "resyncOwnActivate", status: nil, accepted: ownActivated)])
            guard ownActivated, !Task.isCancelled, !targetUnavailable else {
                return WindowFocusResync(resynced: false, operations: operations)
            }
            operations += await activationOperations(resync: true)
            guard !Task.isCancelled, !targetUnavailable else {
                return WindowFocusResync(resynced: false, operations: operations)
            }
            let reactivated = MainThreadActivity.during("resync activate pid=\(targetPID)") { app.activate(options: []) }
            operations += record([Step(name: "resyncActivate", status: nil, accepted: reactivated)])
            return WindowFocusResync(resynced: true, operations: operations)
        }

        private func record(_ steps: [Step]) -> [WindowFocusReport.Operation] {
            if steps.contains(where: { $0.status == AXError.cannotComplete.rawValue }) { targetUnresponsive = true }
            if steps.contains(where: {
                $0.status == AXError.invalidUIElement.rawValue && Self.windowTargetOperations.contains($0.name)
            }) {
                targetDestroyed = true
            }
            guard recordsDiagnostics else { return [] }
            return steps.map { .init($0.name, accessibilityStatus: $0.status, accepted: $0.accepted) }
        }

        private struct AccessibilityFocus: Sendable {
            var focusedPID: pid_t?
            var applicationStatus: Int32
            var windowStatus: Int32?
            var matches = false
            var directStatus: Int32
            var directMatches = false
        }

        func observe() async -> WindowFocusReport.Observation {
            // Focus is confirmed only after AppKit reports the target active. Until
            // then AX reads cannot confirm it, and they wait while the app is busy.
            guard app.isActive else {
                return WindowFocusReport.Observation(
                    frontmostPID: NSWorkspace.shared.frontmostApplication?.resolvedProcessIdentifier,
                    focusedApplicationPID: nil,
                    focusedApplicationStatus: nil,
                    focusedWindowStatus: nil,
                    directFocusedWindowStatus: nil,
                    directTargetWindowMatches: false,
                    targetApplicationActive: false,
                    targetWindowMatches: false
                )
            }
            let context = self.context
            let targetFrontmost = NSWorkspace.shared.frontmostApplication?.resolvedProcessIdentifier == context.targetPID
            let focus = await Self.accessibility { () -> AccessibilityFocus in
                let system = context.system
                let ownPID = ProcessInfo.processInfo.processIdentifier
                let application = system.accessibility.copyAttribute(context.systemElement, kAXFocusedApplicationAttribute)
                var result = AccessibilityFocus(applicationStatus: application.error.rawValue,
                                                directStatus: AXError.attributeUnsupported.rawValue)
                if let value = application.value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                    let focusedApp = unsafeDowncast(value, to: AXUIElement.self)
                    var pid: pid_t = 0
                    if AXUIElementGetPid(focusedApp, &pid) == .success { result.focusedPID = pid }
                    // Stagehand's own windows are never the target of this driver.
                    if result.focusedPID != ownPID {
                        let window = system.accessibility.copyAttribute(focusedApp, kAXFocusedWindowAttribute)
                        result.windowStatus = window.error.rawValue
                        if let focusedWindow = window.value, CFGetTypeID(focusedWindow) == AXUIElementGetTypeID() {
                            result.matches = system.trackedWindowID(
                                matching: unsafeDowncast(focusedWindow, to: AXUIElement.self), in: context.identities
                            ) == context.targetID
                        }
                    }
                }
                // The direct read can confirm focus only while the target is frontmost.
                if targetFrontmost, WindowFocusReport.Observation.readsTargetDirectly(
                    focusedApplicationPID: result.focusedPID, focusedApplicationStatus: result.applicationStatus,
                    focusedWindowStatus: result.windowStatus, targetPID: context.targetPID
                ) {
                    let direct = system.accessibility.copyAttribute(context.appElement, kAXFocusedWindowAttribute)
                    result.directStatus = direct.error.rawValue
                    result.directMatches = direct.value.map {
                        CFGetTypeID($0) == AXUIElementGetTypeID() && system.trackedWindowID(
                            matching: unsafeDowncast($0, to: AXUIElement.self), in: context.identities
                        ) == context.targetID
                    } ?? false
                }
                return result
            }
            return WindowFocusReport.Observation(
                frontmostPID: NSWorkspace.shared.frontmostApplication?.resolvedProcessIdentifier,
                focusedApplicationPID: focus.focusedPID,
                focusedApplicationStatus: focus.applicationStatus,
                focusedWindowStatus: focus.windowStatus,
                directFocusedWindowStatus: focus.directStatus,
                directTargetWindowMatches: focus.directMatches,
                targetApplicationActive: app.isActive,
                targetWindowMatches: focus.matches
            )
        }

        func wait(milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

        private static var queue: DispatchQueue { WindowSystem.accessibilityQueue }

        private static func accessibility<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: work()) }
            }
        }
    }
}
