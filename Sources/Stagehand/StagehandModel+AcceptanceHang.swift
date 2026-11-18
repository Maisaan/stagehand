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

    private static let hangStallLimitMilliseconds = 500
    private static let hangFlapCycles = 6
    private static let hangFlapMilliseconds = 400

    func acceptanceHangStage(system: WindowSystem, probeURL: URL, reports: URL) async -> HangStageReport {
        var report = HangStageReport()
        var typed: [TypedProbe] = []
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--windows", "2", "--report", reports.path, "--label", "h", "--hangable"]
        guard let probe = try? await NSWorkspace.shared.openApplication(at: probeURL, configuration: configuration) else {
            report.record("Hang setup", failures: ["could not launch the hang probe"], detail: "none")
            return report
        }
        let pid = probe.processIdentifier
        func hold() { kill(pid, SIGUSR1) }
        func release() { kill(pid, SIGUSR2) }
        defer {
            release()
            probe.terminate()
        }

        if isRunning { pause() }
        let discoveryDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        var hangRecords: [WindowRecord] = []
        while ContinuousClock.now < discoveryDeadline {
            hangRecords = system.scanWindows().filter { $0.pid == pid }
            if hangRecords.count == 2 { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard hangRecords.count == 2 else {
            report.record("Hang setup", failures: ["the hang probe's windows did not appear"], detail: "none")
            return report
        }
        let originalFrames = Dictionary(hangRecords.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
        start()
        await waitUntilIdle()
        guard isRunning else {
            report.record("Hang setup", failures: ["Stagehand did not start: \(warning ?? "no warning")"], detail: "none")
            return report
        }
        let titles = Dictionary(windows.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        guard let parkedID = hangRecords.first(where: { titles[$0.id] == "h-1" })?.id,
              let neighborID = hangRecords.first(where: { titles[$0.id] == "h-0" })?.id,
              await hangArrange(neighborID: neighborID, parkedID: parkedID) else {
            report.record("Hang setup", failures: ["could not place h-0 last in space 1 and h-1 in space 2"],
                          detail: "space 1: \(state.currentSpace.windowIDs.map { titles[$0] ?? $0 })")
            return report
        }
        let healthy = state.currentSpace.windowIDs.filter { $0 != neighborID }

        // The model's own watchdog runs only in the normal app, not in a diagnostic run.
        let stalls = StallCollector()
        let watchdog = MainThreadWatchdog { waited, _, _ in stalls.add(waited) }
        watchdog.setEnabled(true)
        defer { watchdog.setEnabled(false) }
        func mark() -> (String, ContinuousClock.Instant) { (Self.acceptanceTimestamp(), .now) }
        func events(since mark: (String, ContinuousClock.Instant)) -> HangLogEvents {
            var events = hangLogEvents(since: mark.0)
            events.stalls = stalls.since(mark.1)
            return events
        }
        var mustNotLand: [(text: String, moment: String)] = []

        // 1. Navigation between healthy windows while the hung app's windows move with the ribbon.
        hold()
        try? await Task.sleep(for: .milliseconds(200))
        var from = mark()
        let healthyFailures = await hangNavigateHealthy(healthy, round: 0, typed: &typed)
        var measured = events(since: from)
        report.record("Healthy navigation while hung",
                      failures: healthyFailures + measured.problems + measured.stallFailures(Self.hangStallLimitMilliseconds),
                      detail: measured.stallSummary)

        // 2. A switch onto the hung window, from its healthy neighbor. Keys typed at it must land nowhere.
        if let last = healthy.last { await hangFocus(last) }
        var predicted = state
        if predicted.apply(.focusNext), predicted.focusedWindowID == neighborID {
            from = mark()
            navigate(.focusNext)
            let blockedText = Self.probeText(5_000)
            await type(blockedText)
            mustNotLand.append((blockedText, "at the hung window"))
            await waitUntilIdle(timeout: .seconds(8))
            measured = events(since: from)
            var targetFailures = measured.problems + measured.stallFailures(Self.hangStallLimitMilliseconds)
            if !isRunning { targetFailures.append("Stagehand paused") }
            report.record("Switch onto the hung window", failures: targetFailures, detail: measured.stallSummary)
        } else {
            report.record("Switch onto the hung window",
                          failures: ["setup: the next window after \(titles[state.focusedWindowID ?? ""] ?? "?") is not h-0"],
                          detail: "space 1: \(state.currentSpace.windowIDs.map { titles[$0] ?? $0 })")
        }

        // 3. Pause while hung leaves the parked windows to recovery; Start must not wait for them.
        if !isRunning { start(); await waitUntilIdle() }
        from = mark()
        pause()
        let pendingHung = system.pendingRecoveryWindowIDs.intersection([neighborID, parkedID])
        start()
        await waitUntilIdle()
        measured = events(since: from)
        var startFailures = measured.stallFailures(Self.hangStallLimitMilliseconds)
        if !isRunning { startFailures.append("Start refused: \(warning ?? "no warning")") }
        if isRunning, state.spaces.contains(where: { !$0.windowIDs.filter([neighborID, parkedID].contains).isEmpty }) {
            startFailures.append("the hung app's windows are in the layout while it is hung")
        }
        report.record("Pause and Start while hung", failures: startFailures,
                      detail: measured.stallSummary + ", \(pendingHung.count) hung windows left pending by pause")

        // 4. Release: the app answers again and its windows rejoin without taking focus.
        let focusBeforeRejoin = state.focusedWindowID
        from = mark()
        release()
        let rejoinDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < rejoinDeadline,
              !(isRunning && state.spaces.contains(where: { $0.windowIDs.contains(neighborID) })) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        var rejoinFailures: [String] = []
        if !isRunning {
            rejoinFailures.append("still paused 10 s after the app answered")
            start()
            await waitUntilIdle()
        } else if !state.spaces.contains(where: { $0.windowIDs.contains(neighborID) }) {
            rejoinFailures.append("h-0 is not in the layout 10 s after the app answered")
        } else if state.focusedWindowID != focusBeforeRejoin {
            rejoinFailures.append("rejoining moved focus to \(titles[state.focusedWindowID ?? ""] ?? "nothing")")
        }
        if isRunning, state.spaces.contains(where: { $0.windowIDs.contains(neighborID) }) {
            await hangFocus(neighborID)
            if state.focusedWindowID == neighborID {
                let text = Self.probeText(5_001)
                await type(text)
                typed.append(TypedProbe(text: text, expectedWindowID: neighborID, duringTransition: false,
                                        moment: "after the hung app answered"))
            } else {
                rejoinFailures.append("could not focus h-0 after it answered")
            }
        }
        measured = events(since: from)
        report.record("Rejoin after answering", failures: rejoinFailures + measured.problems, detail: measured.stallSummary)

        // 5. An app that answers and stops in turn, as Terminal did, during healthy navigation.
        if isRunning, let first = healthy.first {
            await hangFocus(first)
            from = mark()
            let flapping = Task { @MainActor in
                for _ in 0..<Self.hangFlapCycles {
                    hold()
                    try? await Task.sleep(for: .milliseconds(Self.hangFlapMilliseconds))
                    release()
                    try? await Task.sleep(for: .milliseconds(Self.hangFlapMilliseconds))
                }
            }
            let flapFailures = await hangNavigateHealthy(healthy, round: 1, typed: &typed)
            await flapping.value
            release()
            await waitUntilIdle()
            measured = events(since: from)
            report.record("Healthy navigation while flapping",
                          failures: flapFailures + measured.problems + measured.stallFailures(Self.hangStallLimitMilliseconds),
                          detail: measured.stallSummary)
        } else {
            report.record("Healthy navigation while flapping", failures: ["not run: Stagehand is paused"], detail: "none")
        }

        // 6. Pause restores the hung app's windows to where they were before Stagehand started.
        pause()
        try? await Task.sleep(for: .milliseconds(300))
        var frameFailures: [String] = []
        for (id, original) in originalFrames.sorted(by: { $0.key < $1.key }) {
            let actual = system.observedFrame(windowID: id)
            if !(actual.map { framesMatch(observed: $0, target: original) } ?? false) {
                frameFailures.append("\(titles[id] ?? id) is at \(actual.map { "\($0)" } ?? "an unreadable frame"), not \(original)")
            }
        }
        report.record("Hung app's frames restored", failures: frameFailures, detail: "\(originalFrames.count) windows")

        let typingFailures = typed.compactMap { probe -> String? in
            let landed = titles.compactMap { id, title -> String? in
                let text = (try? String(contentsOf: reports.appendingPathComponent("\(title).txt"), encoding: .utf8)) ?? ""
                return text.contains(probe.text) ? title : nil
            }
            let expected = titles[probe.expectedWindowID] ?? probe.expectedWindowID
            return landed == [expected] ? nil : "typing \(probe.moment ?? "") -> \(expected) landed in \(landed)"
        }
        let landedWhereNoKeyBelongs = mustNotLand.compactMap { probe -> String? in
            let landed = titles.values.filter { title in
                ((try? String(contentsOf: reports.appendingPathComponent("\(title).txt"), encoding: .utf8)) ?? "")
                    .contains(probe.text)
            }
            return landed.isEmpty ? nil : "keys typed \(probe.moment) landed in \(landed.sorted())"
        }
        report.record("Typing during the hang stage", failures: typingFailures + landedWhereNoKeyBelongs,
                      detail: "\(typed.count) typed checks, \(mustNotLand.count) that must land nowhere")
        return report
    }

    /// Moves h-1 to space 2 and h-0 to the end of space 1, then focuses space 1's first window.
    private func hangArrange(neighborID: String, parkedID: String) async -> Bool {
        await hangFocus(parkedID)
        guard state.focusedWindowID == parkedID else { return false }
        navigate(.moveToSpace(index: 1, follow: false))
        await waitUntilIdle()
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

    /// Walks the current space's ribbon to `windowID`, one switch at a time.
    private func hangFocus(_ windowID: String) async {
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
    private func hangNavigateHealthy(_ healthy: [String], round: Int, typed: inout [TypedProbe]) async -> [String] {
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
        private var stalls: [(at: ContinuousClock.Instant, milliseconds: Int)] = []
        func add(_ milliseconds: Int) { stalls.append((.now, milliseconds)) }
        func since(_ instant: ContinuousClock.Instant) -> [Int] { stalls.filter { $0.at >= instant }.map(\.milliseconds) }
    }

    struct HangLogEvents {
        var stalls: [Int] = []
        var problems: [String] = []

        var stallSummary: String {
            "main-thread stalls n=\(stalls.count) max=\(stalls.max() ?? 0) ms total=\(stalls.reduce(0, +)) ms"
        }

        func stallFailures(_ limit: Int) -> [String] {
            stalls.filter { $0 >= limit }.map { "main thread stalled \($0) ms" }
        }
    }

    private func hangLogEvents(since start: String) -> HangLogEvents {
        var events = HangLogEvents()
        guard let text = try? String(contentsOf: diagnostics.logURL, encoding: .utf8) else {
            events.problems.append("diagnostic log unavailable")
            return events
        }
        for line in text.split(separator: "\n") {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let timestamp = entry["timestamp"] as? String, timestamp >= start,
                  let event = entry["event"] as? String else { continue }
            let details = entry["details"] as? [String: String] ?? [:]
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
