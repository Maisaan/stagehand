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
    /// A freshly hung app costs about 1.5 s of waits before it is marked.
    private static let hangEpisodeLimitMilliseconds = 2_000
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
        func signalProbe(_ signal: Int32) { if !probe.isTerminated { kill(pid, signal) } }
        func hold() { signalProbe(SIGUSR1) }
        func release() { signalProbe(SIGUSR2) }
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
        var healthy = state.currentSpace.windowIDs.filter { $0 != neighborID }

        // The model's own watchdog runs only in the normal app, not in a diagnostic run.
        let stalls = StallCollector()
        let watchdog = MainThreadWatchdog { waited, activity, _ in stalls.add(waited, activity: activity) }
        watchdog.setEnabled(true)
        defer { watchdog.setEnabled(false) }
        func mark() -> (String, ContinuousClock.Instant) { (Self.acceptanceTimestamp(), .now) }
        func events(since mark: (String, ContinuousClock.Instant), focusRejectionExpected: Bool = false) -> HangLogEvents {
            var events = hangLogEvents(since: mark.0)
            if focusRejectionExpected { events.problems.removeAll { $0.hasSuffix("focus rejected") } }
            events.stalls = stalls.since(mark.1)
            events.longestStallActivity = stalls.longestActivity(since: mark.1)
            return events
        }
        let hungIDs: Set<String> = [neighborID, parkedID]
        func inLayout(_ id: String) -> Bool { state.spaces.contains { $0.windowIDs.contains(id) } }
        func waitUntil(_ timeout: Duration, _ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
            return condition()
        }
        var blockedTexts = 0
        func typeWhereNoKeyBelongs() async {
            blockedTexts += 1
            await type(Self.probeText(5_000 + blockedTexts).uppercased())
        }

        // 1. The incident's path: a switch onto a window whose app has only just stopped answering.
        if let last = healthy.last { await hangFocus(last) }
        var predicted = state
        guard predicted.apply(.focusNext), predicted.focusedWindowID == neighborID else {
            report.record("First switch onto a freshly hung window",
                          failures: ["setup: the next window after \(titles[state.focusedWindowID ?? ""] ?? "?") is not h-0"],
                          detail: "space 1: \(state.currentSpace.windowIDs.map { titles[$0] ?? $0 })")
            return report
        }
        hold()
        var from = mark()
        navigate(.focusNext)
        await typeWhereNoKeyBelongs()
        await waitUntilIdle(timeout: .seconds(8))
        var measured = events(since: from, focusRejectionExpected: true)
        var failures = measured.problems + measured.episodeFailures(Self.hangEpisodeLimitMilliseconds)
        if !isRunning { failures.append("Stagehand paused") }
        else if hungIDs.contains(where: inLayout) { failures.append("the hung app's windows are still in the layout") }
        report.record("First switch onto a freshly hung window", failures: failures, detail: measured.stallSummary)

        // 2. Navigation between healthy windows while the app stays hung.
        if isRunning, let first = healthy.first {
            await hangFocus(first)
            from = mark()
            let healthyFailures = await hangNavigateHealthy(healthy, round: 0, typed: &typed)
            measured = events(since: from)
            report.record("Healthy navigation while hung",
                          failures: healthyFailures + measured.problems + measured.stallFailures(Self.hangStallLimitMilliseconds),
                          detail: measured.stallSummary)
        } else {
            report.record("Healthy navigation while hung", failures: ["not run: Stagehand is paused"], detail: "none")
        }

        // 3. Pause cannot put the hung windows back; Start must not wait for them.
        if !isRunning { start(); await waitUntilIdle() }
        from = mark()
        pause()
        let pendingHung = system.pendingRecoveryWindowIDs.intersection(hungIDs)
        start()
        await waitUntilIdle()
        measured = events(since: from)
        failures = measured.problems + measured.episodeFailures(Self.hangEpisodeLimitMilliseconds)
        if pendingHung.isEmpty { failures.append("pause restored the hung windows, so Start had nothing to wait for") }
        if !isRunning { failures.append("Start refused: \(warning ?? "no warning")") }
        else if hungIDs.contains(where: inLayout) { failures.append("the hung app's windows are in the layout while it is hung") }
        report.record("Pause and Start while hung", failures: failures,
                      detail: measured.stallSummary + ", \(pendingHung.count) hung windows left pending by pause")

        // 4. Release: both windows rejoin without moving focus.
        let modelFocusBefore = state.focusedWindowID
        let systemFocusBefore = windowSystem.focusedWindowID()
        from = mark()
        release()
        var rejoinFailures: [String] = []
        if !(await waitUntil(.seconds(10)) { isRunning && hungIDs.allSatisfy(inLayout) }) {
            rejoinFailures.append(isRunning ? "the hung app's windows are not all back 10 s after it answered"
                                            : "still paused 10 s after the app answered")
            if !isRunning { start(); await waitUntilIdle() }
        } else {
            await waitUntilIdle()
            if state.focusedWindowID != modelFocusBefore || windowSystem.focusedWindowID() != systemFocusBefore {
                rejoinFailures.append("rejoining moved focus to \(titles[windowSystem.focusedWindowID() ?? ""] ?? "nothing")")
            }
        }
        if isRunning, inLayout(neighborID) {
            await hangFocus(neighborID)
            if state.focusedWindowID == neighborID {
                let text = Self.probeText(5_101)
                await type(text)
                typed.append(TypedProbe(text: text, expectedWindowID: neighborID, duringTransition: false,
                                        moment: "after the hung app answered"))
            } else {
                rejoinFailures.append("could not focus h-0 after it answered")
            }
        }
        measured = events(since: from)
        report.record("Rejoin after answering", failures: rejoinFailures + measured.problems, detail: measured.stallSummary)

        // 5. While running: the app is set aside and returns to the spaces it was in.
        if isRunning, await hangArrange(neighborID: neighborID, parkedID: parkedID),
           case let ordered = state.currentSpace.windowIDs.filter({ !hungIDs.contains($0) }), let first = ordered.first {
            healthy = ordered
            hold()
            from = mark()
            var round = 2
            while hungIDs.contains(where: inLayout), round < 6 {
                _ = await hangNavigateHealthy(healthy, round: round, typed: &typed)
                round += 1
            }
            var memberFailures: [String] = []
            if hungIDs.contains(where: inLayout) { memberFailures.append("not set aside while Stagehand kept running") }
            let focusBefore = state.focusedWindowID
            release()
            if !(await waitUntil(.seconds(10)) { hungIDs.allSatisfy(inLayout) }) {
                memberFailures.append("the hung app's windows are not all back 10 s after it answered")
            } else {
                await waitUntilIdle()
                if !(state.spaces.first?.windowIDs.contains(neighborID) ?? false) { memberFailures.append("h-0 did not return to space 1") }
                if !(state.spaces.dropFirst().first?.windowIDs.contains(parkedID) ?? false) { memberFailures.append("h-1 did not return to space 2") }
                if state.focusedWindowID != focusBefore { memberFailures.append("rejoining moved focus") }
            }
            await hangFocus(first)
            measured = events(since: from)
            report.record("Set aside and rejoin while running", failures: memberFailures + measured.problems,
                          detail: measured.stallSummary)
        } else {
            report.record("Set aside and rejoin while running",
                          failures: ["not run: \(isRunning ? "could not arrange the hang probe's windows" : "Stagehand is paused")"],
                          detail: "none")
        }

        // 6. The user is in the hung app and switches to its other window: keys must land nowhere.
        if isRunning, await hangPlaceSiblings(neighborID: neighborID, parkedID: parkedID) {
            let toSibling: NavigationAction = {
                var next = state
                return next.apply(.focusNext) && next.focusedWindowID == parkedID ? .focusNext : .focusPrevious
            }()
            hold()
            try? await Task.sleep(for: .milliseconds(300))
            from = mark()
            navigate(toSibling)
            await typeWhereNoKeyBelongs()
            await waitUntilIdle(timeout: .seconds(8))
            measured = events(since: from, focusRejectionExpected: true)
            failures = measured.problems + measured.episodeFailures(Self.hangEpisodeLimitMilliseconds)
            if !isRunning { failures.append("Stagehand paused") }
            else if hungIDs.contains(where: inLayout) { failures.append("the hung app's windows are still in the layout") }
            release()
            _ = await waitUntil(.seconds(10)) { !isRunning || hungIDs.allSatisfy(inLayout) }
            if !isRunning { start(); await waitUntilIdle() }
            report.record("Switch to the hung app's other window", failures: failures, detail: measured.stallSummary)
        } else {
            report.record("Switch to the hung app's other window",
                          failures: ["not run: \(isRunning ? "could not put h-0 and h-1 side by side" : "Stagehand is paused")"],
                          detail: "none")
        }

        // 7. An app that answers and stops in turn, as Terminal did, during healthy navigation.
        if isRunning, await hangArrange(neighborID: neighborID, parkedID: parkedID),
           case let ordered = state.currentSpace.windowIDs.filter({ !hungIDs.contains($0) }), let first = ordered.first {
            healthy = ordered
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

        // 8. Pause restores the hung app's windows to where they were before Stagehand started.
        // After flapping the app may still be marked: pause leaves its windows to recovery,
        // which puts them back once it answers steadily.
        pause()
        try? await Task.sleep(for: .milliseconds(300))
        let recovered = await waitUntil(.seconds(10)) { system.pendingRecoveryWindowIDs.isDisjoint(with: hungIDs) }
        var frameFailures: [String] = recovered ? [] : ["recovery had not put the hung app's windows back 10 s after pause"]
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
        // Only keys typed where none belong are uppercase, so any uppercase letter, even one, is a leak.
        let reached = titles.values.filter { title in
            ((try? String(contentsOf: reports.appendingPathComponent("\(title).txt"), encoding: .utf8)) ?? "")
                .contains { $0.isUppercase }
        }
        let leaks = reached.isEmpty ? [] : ["keys typed where none belong landed in \(reached.sorted())"]
        report.record("Typing during the hang stage", failures: typingFailures + leaks,
                      detail: "\(typed.count) typed checks, \(blockedTexts) that must land nowhere")
        return report
    }

    /// Moves h-1 to space 2 and h-0 to the end of space 1, then focuses space 1's first window.
    private func hangArrange(neighborID: String, parkedID: String) async -> Bool {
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
    private func hangPlaceSiblings(neighborID: String, parkedID: String) async -> Bool {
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
        diagnostics.flush()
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
