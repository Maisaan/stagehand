import AppKit
import StagehandCore
import StagehandPlatform

/// `--acceptance-hang`: a third probe app whose main thread blocks on demand, like the
/// Terminal that stopped answering Accessibility on 2026-11-18. One of its windows sits
/// at the end of the home space's ribbon and the other in space 2, so ribbon motion
/// parks and moves them while the healthy probes are navigated.
extension StagehandModel {
    struct HangStageReport {
        var lines: [String] = []
        var failures = 0
        var outcomes: [String] = []

        var summary: String { outcomes.joined(separator: ", ") }

        mutating func record(_ check: String, failures found: [String], detail: String) {
            if found.isEmpty {
                lines.append("\(check): ok (\(detail))")
                outcomes.append("\(check.lowercased()) ok")
            } else {
                lines += found.map { "FAIL: \(check.lowercased()): \($0)" }
                lines.append("  \(check) measured: \(detail)")
                failures += found.count
                outcomes.append("\(check.lowercased()) FAIL")
            }
        }
    }

    static let hangStallLimitMilliseconds = 500
    /// A freshly hung app costs about 1.5 s of waits before it is marked.
    static let hangEpisodeLimitMilliseconds = 2_000
    static let hangFlapCycles = 6
    static let hangFlapMilliseconds = 400

    @MainActor final class HangStageRun {
        let probe: NSRunningApplication
        let pid: pid_t
        let stalls = StallCollector()
        var report = HangStageReport()
        var titles: [String: String] = [:]
        var neighborID = ""
        var parkedID = ""
        var hungIDs: Set<String> = []
        var originalFrames: [String: CGRect] = [:]
        var healthy: [String] = []
        var typed: [TypedProbe] = []
        var blockedTexts = 0

        init(probe: NSRunningApplication) {
            self.probe = probe
            pid = probe.processIdentifier
        }

        func signalProbe(_ signal: Int32) { if !probe.isTerminated { kill(pid, signal) } }
        func hold() { signalProbe(SIGUSR1) }
        func release() { signalProbe(SIGUSR2) }
        func mark() -> (String, ContinuousClock.Instant) { (StagehandModel.acceptanceTimestamp(), .now) }
    }

    func acceptanceHangStage(system: WindowSystem, probeURL: URL, reports: URL) async -> HangStageReport {
        var setupReport = HangStageReport()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--windows", "2", "--report", reports.path, "--label", "h", "--hangable"]
        guard let probe = try? await NSWorkspace.shared.openApplication(at: probeURL, configuration: configuration) else {
            setupReport.record("Hang setup", failures: ["could not launch the hang probe"], detail: "none")
            return setupReport
        }
        let run = HangStageRun(probe: probe)
        defer {
            run.release()
            probe.terminate()
        }
        guard await prepareHangStage(run, system: system) else { return run.report }
        // The model's own watchdog runs only in the normal app, not in a diagnostic run.
        let stalls = run.stalls
        let watchdog = MainThreadWatchdog { waited, activity, _ in stalls.add(waited, activity: activity) }
        watchdog.setEnabled(true)
        defer { watchdog.setEnabled(false) }
        guard await hangCheckFirstSwitch(run) else { return run.report }
        await hangCheckHealthyNavigation(run)
        await hangCheckPauseAndStart(run, system: system)
        await hangCheckRejoin(run)
        await hangCheckSetAside(run)
        await hangCheckSiblingSwitch(run)
        await hangCheckFlapping(run)
        await hangCheckFramesRestored(run, system: system)
        hangCheckTyping(run, reports: reports)
        return run.report
    }

    private func prepareHangStage(_ run: HangStageRun, system: WindowSystem) async -> Bool {
        if isRunning { pause() }
        let discoveryDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        var hangRecords: [WindowRecord] = []
        while ContinuousClock.now < discoveryDeadline {
            hangRecords = system.scanWindows().filter { $0.pid == run.pid }
            if hangRecords.count == 2 { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard hangRecords.count == 2 else {
            run.report.record("Hang setup", failures: ["the hang probe's windows did not appear"], detail: "none")
            return false
        }
        run.originalFrames = Dictionary(hangRecords.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
        start()
        await waitUntilIdle()
        guard isRunning else {
            run.report.record("Hang setup", failures: ["Stagehand did not start: \(warning ?? "no warning")"], detail: "none")
            return false
        }
        let titles = Dictionary(windows.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        run.titles = titles
        guard let parkedID = hangRecords.first(where: { titles[$0.id] == "h-1" })?.id,
              let neighborID = hangRecords.first(where: { titles[$0.id] == "h-0" })?.id,
              await hangArrange(neighborID: neighborID, parkedID: parkedID) else {
            run.report.record("Hang setup", failures: ["could not place h-0 last in space 1 and h-1 in space 2"],
                              detail: "space 1: \(state.currentSpace.windowIDs.map { titles[$0] ?? $0 })")
            return false
        }
        run.neighborID = neighborID
        run.parkedID = parkedID
        run.hungIDs = [neighborID, parkedID]
        run.healthy = state.currentSpace.windowIDs.filter { $0 != neighborID }
        return true
    }

    func hangEvents(since mark: (String, ContinuousClock.Instant), _ run: HangStageRun,
                            focusRejectionExpected: Bool = false) -> HangLogEvents {
        var events = hangLogEvents(since: mark.0)
        if focusRejectionExpected { events.problems.removeAll { $0.hasSuffix("focus rejected") } }
        events.stalls = run.stalls.since(mark.1)
        events.longestStallActivity = run.stalls.longestActivity(since: mark.1)
        return events
    }

    func isInLayout(_ id: String) -> Bool { state.spaces.contains { $0.windowIDs.contains(id) } }

    func hangWaitUntil(_ timeout: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        return condition()
    }

    func typeWhereNoKeyBelongs(_ run: HangStageRun) async {
        run.blockedTexts += 1
        await type(Self.probeText(5_000 + run.blockedTexts).uppercased())
    }

    /// Moves h-1 to space 2 and h-0 to the end of space 1, then focuses space 1's first window.
    func hangArrange(neighborID: String, parkedID: String) async -> Bool {
        if !(state.spaces.dropFirst().first?.windowIDs.contains(parkedID) ?? false) {
            await hangFocus(parkedID)
            guard state.focusedWindowID == parkedID else { return false }
            navigate(.moveToSpace(index: 1, follow: false))
            await waitUntilIdle()
        }
        await hangFocus(neighborID)
        guard state.focusedWindowID == neighborID else { return false }
        for _ in 0..<8 {
            var predicted = state
            guard predicted.apply(.reorderNext) else { break }
            navigate(.reorderNext)
            await waitUntilIdle()
        }
        guard state.currentSpace.windowIDs.last == neighborID,
              state.spaces.indices.contains(1), state.spaces[1].windowIDs.contains(parkedID),
              let first = state.currentSpace.windowIDs.first else { return false }
        await hangFocus(first)
        return state.focusedWindowID == first
    }

    /// Brings h-1 from space 2 into space 1 and focuses h-0, with h-1 next to it.
    func hangPlaceSiblings(neighborID: String, parkedID: String) async -> Bool {
        if !(state.spaces.first?.windowIDs.contains(parkedID) ?? false) {
            await hangFocus(parkedID)
            guard state.focusedWindowID == parkedID else { return false }
            navigate(.moveToSpace(index: 0, follow: true))
            await waitUntilIdle()
        }
        // Moving a window into a space puts it next to that space's focused window.
        await hangFocus(parkedID)
        for _ in 0..<8 {
            let order = state.currentSpace.windowIDs
            guard state.focusedWindowID == parkedID, let a = order.firstIndex(of: neighborID),
                  let b = order.firstIndex(of: parkedID), abs(a - b) > 1 else { break }
            navigate(b < a ? .reorderNext : .reorderPrevious)
            await waitUntilIdle()
        }
        await hangFocus(neighborID)
        let order = state.currentSpace.windowIDs
        guard state.focusedWindowID == neighborID, let a = order.firstIndex(of: neighborID),
              let b = order.firstIndex(of: parkedID) else { return false }
        return abs(a - b) == 1
    }

    /// Walks the current space's ribbon to `windowID`, one switch at a time.
    func hangFocus(_ windowID: String) async {
        if let space = state.spaces.firstIndex(where: { $0.windowIDs.contains(windowID) }),
           space != state.activeSpaceIndex {
            navigate(.goToSpace(index: space))
            await waitUntilIdle()
        }
        for _ in 0..<8 {
            let order = state.currentSpace.windowIDs
            guard let focused = state.focusedWindowID, focused != windowID,
                  let target = order.firstIndex(of: windowID),
                  let current = order.firstIndex(of: focused) else { return }
            navigate(target > current ? .focusNext : .focusPrevious)
            await waitUntilIdle()
        }
    }

    /// Next, next, previous, previous over the first three windows of space 1, typing
    /// during every other switch and after each pair. Never lands on the hung window.
    func hangNavigateHealthy(_ healthy: [String], round: Int, typed: inout [TypedProbe]) async -> [String] {
        guard healthy.count >= 3, state.focusedWindowID == healthy.first else {
            return ["the healthy windows are not first in space 1 with the first one focused"]
        }
        var failures: [String] = []
        let actions: [NavigationAction] = [.focusNext, .focusNext, .focusPrevious, .focusPrevious]
        for (index, action) in (actions + actions).enumerated() {
            var predicted = state
            guard predicted.apply(action), let destination = predicted.focusedWindowID else {
                failures.append("switch \(index) did not apply")
                break
            }
            navigate(action)
            let serial = 5_100 + round * 100 + index
            if index.isMultiple(of: 2) {
                let text = Self.probeText(serial)
                await type(text)
                typed.append(TypedProbe(text: text, expectedWindowID: destination, duringTransition: true,
                                        moment: "during a healthy switch, round \(round)"))
            }
            await waitUntilIdle()
            if state.focusedWindowID != destination {
                failures.append("switch \(index) ended on \(state.focusedWindowID ?? "nothing")")
            }
        }
        return failures
    }

    @MainActor final class StallCollector {
        private var stalls: [(at: ContinuousClock.Instant, milliseconds: Int, activity: String)] = []
        func add(_ milliseconds: Int, activity: String) { stalls.append((.now, milliseconds, activity)) }
        func since(_ instant: ContinuousClock.Instant) -> [Int] { stalls.filter { $0.at >= instant }.map(\.milliseconds) }
        func longestActivity(since instant: ContinuousClock.Instant) -> String? {
            stalls.filter { $0.at >= instant }.max { $0.milliseconds < $1.milliseconds }?.activity
        }
    }

    struct HangLogEvents {
        var stalls: [Int] = []
        var longestStallActivity: String?
        var problems: [String] = []

        var stallSummary: String {
            "main-thread stalls n=\(stalls.count) max=\(stalls.max() ?? 0) ms total=\(stalls.reduce(0, +)) ms"
                + (longestStallActivity.map { " (longest: \($0))" } ?? "")
        }

        func episodeFailures(_ limit: Int) -> [String] {
            let total = stalls.reduce(0, +)
            return total > limit ? ["main thread stalled \(total) ms in total"] : []
        }

        func stallFailures(_ limit: Int) -> [String] {
            stalls.filter { $0 >= limit }.map { "main thread stalled \($0) ms" }
        }
    }

    private func hangLogEvents(since start: String) -> HangLogEvents {
        var events = HangLogEvents()
        guard let entries = diagnostics.entries(since: start) else {
            events.problems.append("diagnostic log unavailable")
            return events
        }
        for entry in entries {
            let timestamp = entry.timestamp
            let event = entry.event
            let details = entry.details
            switch event {
            case "automatic_pause", "layout_failed", "start_failed":
                events.problems.append("\(timestamp) \(event) \(details["reason"] ?? "")")
            case "navigation_focus_confirmed" where details["focusConfirmed"] == "false":
                events.problems.append("\(timestamp) focus rejected")
            default: break
            }
        }
        return events
    }

    static func acceptanceTimestamp() -> String {
        Date().ISO8601Format(.init(includingFractionalSeconds: true))
    }
}
