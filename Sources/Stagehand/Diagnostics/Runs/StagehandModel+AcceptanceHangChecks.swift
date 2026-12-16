import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    private func stillHungFailures(_ measured: HangLogEvents, _ run: HangStageRun) -> [String] {
        var failures = measured.problems + measured.episodeFailures(Self.hangEpisodeLimitMilliseconds)
        if !isRunning { failures.append("Stagehand paused") }
        else if run.hungIDs.contains(where: isInLayout) { failures.append("the hung app's windows are still in the layout") }
        return failures
    }

    // 1. The incident's path: a switch onto a window whose app has only just stopped answering.
    func hangCheckFirstSwitch(_ run: HangStageRun) async -> Bool {
        if let last = run.healthy.last { await hangFocus(last) }
        var predicted = state
        guard predicted.apply(.focusNext), predicted.focusedWindowID == run.neighborID else {
            run.report.record("First switch onto a freshly hung window",
                              failures: ["setup: the next window after \(run.titles[state.focusedWindowID ?? ""] ?? "?") is not h-0"],
                              detail: "space 1: \(state.currentSpace.windowIDs.map { run.titles[$0] ?? $0 })")
            return false
        }
        run.hold()
        let from = run.mark()
        navigate(.focusNext)
        await typeWhereNoKeyBelongs(run)
        await waitUntilIdle(timeout: .seconds(8))
        let measured = hangEvents(since: from, run, focusRejectionExpected: true)
        run.report.record("First switch onto a freshly hung window", failures: stillHungFailures(measured, run),
                          detail: measured.stallSummary)
        return true
    }

    // 2. Navigation between healthy windows while the app stays hung.
    func hangCheckHealthyNavigation(_ run: HangStageRun) async {
        guard isRunning, let first = run.healthy.first else {
            run.report.record("Healthy navigation while hung", failures: ["not run: Stagehand is paused"], detail: "none")
            return
        }
        await hangFocus(first)
        let from = run.mark()
        var typed = run.typed
        let healthyFailures = await hangNavigateHealthy(run.healthy, round: 0, typed: &typed)
        run.typed = typed
        let measured = hangEvents(since: from, run)
        run.report.record("Healthy navigation while hung",
                          failures: healthyFailures + measured.problems + measured.stallFailures(Self.hangStallLimitMilliseconds),
                          detail: measured.stallSummary)
    }

    // 3. Pause cannot put the hung windows back; Start must not wait for them.
    func hangCheckPauseAndStart(_ run: HangStageRun, system: WindowSystem) async {
        if !isRunning { start(); await waitUntilIdle() }
        let from = run.mark()
        pause()
        let pendingHung = system.pendingRecoveryWindowIDs.intersection(run.hungIDs)
        start()
        await waitUntilIdle()
        let measured = hangEvents(since: from, run)
        var failures = measured.problems + measured.episodeFailures(Self.hangEpisodeLimitMilliseconds)
        if pendingHung.isEmpty { failures.append("pause restored the hung windows, so Start had nothing to wait for") }
        if !isRunning { failures.append("Start refused: \(warning ?? "no warning")") }
        else if run.hungIDs.contains(where: isInLayout) { failures.append("the hung app's windows are in the layout while it is hung") }
        run.report.record("Pause and Start while hung", failures: failures,
                          detail: measured.stallSummary + ", \(pendingHung.count) hung windows left pending by pause")
    }

    // 4. Release: both windows rejoin without moving focus.
    func hangCheckRejoin(_ run: HangStageRun) async {
        let modelFocusBefore = state.focusedWindowID
        let systemFocusBefore = windowSystem.focusedWindowID()
        let from = run.mark()
        run.release()
        var rejoinFailures: [String] = []
        if !(await hangWaitUntil(.seconds(10)) { isRunning && run.hungIDs.allSatisfy(isInLayout) }) {
            rejoinFailures.append(isRunning ? "the hung app's windows are not all back 10 s after it answered"
                                            : "still paused 10 s after the app answered")
            if !isRunning { start(); await waitUntilIdle() }
        } else {
            await waitUntilIdle()
            if state.focusedWindowID != modelFocusBefore || windowSystem.focusedWindowID() != systemFocusBefore {
                rejoinFailures.append("rejoining moved focus to \(run.titles[windowSystem.focusedWindowID() ?? ""] ?? "nothing")")
            }
        }
        if isRunning, isInLayout(run.neighborID) {
            await hangFocus(run.neighborID)
            if state.focusedWindowID == run.neighborID {
                let text = Self.probeText(5_101)
                await type(text)
                run.typed.append(TypedProbe(text: text, expectedWindowID: run.neighborID, duringTransition: false,
                                            moment: "after the hung app answered"))
            } else {
                rejoinFailures.append("could not focus h-0 after it answered")
            }
        }
        let measured = hangEvents(since: from, run)
        run.report.record("Rejoin after answering", failures: rejoinFailures + measured.problems,
                          detail: measured.stallSummary)
    }

    private func arrangeHealthyAroundHungApp(_ run: HangStageRun) async -> String? {
        guard isRunning, await hangArrange(neighborID: run.neighborID, parkedID: run.parkedID),
              case let ordered = state.currentSpace.windowIDs.filter({ !run.hungIDs.contains($0) }),
              let first = ordered.first else { return nil }
        run.healthy = ordered
        return first
    }

    // 5. While running: the app is set aside and returns to the spaces it was in.
    func hangCheckSetAside(_ run: HangStageRun) async {
        guard let first = await arrangeHealthyAroundHungApp(run) else {
            run.report.record("Set aside and rejoin while running",
                              failures: ["not run: \(isRunning ? "could not arrange the hang probe's windows" : "Stagehand is paused")"],
                              detail: "none")
            return
        }
        run.hold()
        let from = run.mark()
        var round = 2
        var typed = run.typed
        while run.hungIDs.contains(where: isInLayout), round < 6 {
            _ = await hangNavigateHealthy(run.healthy, round: round, typed: &typed)
            round += 1
        }
        run.typed = typed
        var memberFailures: [String] = []
        if run.hungIDs.contains(where: isInLayout) { memberFailures.append("not set aside while Stagehand kept running") }
        let focusBefore = state.focusedWindowID
        run.release()
        if !(await hangWaitUntil(.seconds(10)) { run.hungIDs.allSatisfy(isInLayout) }) {
            memberFailures.append("the hung app's windows are not all back 10 s after it answered")
        } else {
            await waitUntilIdle()
            if !(state.spaces.first?.windowIDs.contains(run.neighborID) ?? false) { memberFailures.append("h-0 did not return to space 1") }
            if !(state.spaces.dropFirst().first?.windowIDs.contains(run.parkedID) ?? false) { memberFailures.append("h-1 did not return to space 2") }
            if state.focusedWindowID != focusBefore { memberFailures.append("rejoining moved focus") }
        }
        await hangFocus(first)
        let measured = hangEvents(since: from, run)
        run.report.record("Set aside and rejoin while running", failures: memberFailures + measured.problems,
                          detail: measured.stallSummary)
    }

    // 6. The user is in the hung app and switches to its other window: keys must land nowhere.
    func hangCheckSiblingSwitch(_ run: HangStageRun) async {
        guard isRunning, await hangPlaceSiblings(neighborID: run.neighborID, parkedID: run.parkedID) else {
            run.report.record("Switch to the hung app's other window",
                              failures: ["not run: \(isRunning ? "could not put h-0 and h-1 side by side" : "Stagehand is paused")"],
                              detail: "none")
            return
        }
        let toSibling: NavigationAction = {
            var next = state
            return next.apply(.focusNext) && next.focusedWindowID == run.parkedID ? .focusNext : .focusPrevious
        }()
        run.hold()
        try? await Task.sleep(for: .milliseconds(300))
        let from = run.mark()
        navigate(toSibling)
        await typeWhereNoKeyBelongs(run)
        await waitUntilIdle(timeout: .seconds(8))
        let measured = hangEvents(since: from, run, focusRejectionExpected: true)
        let failures = stillHungFailures(measured, run)
        run.release()
        _ = await hangWaitUntil(.seconds(10)) { !isRunning || run.hungIDs.allSatisfy(isInLayout) }
        if !isRunning { start(); await waitUntilIdle() }
        run.report.record("Switch to the hung app's other window", failures: failures, detail: measured.stallSummary)
    }

    // 7. An app that answers and stops in turn, as Terminal did, during healthy navigation.
    func hangCheckFlapping(_ run: HangStageRun) async {
        guard let first = await arrangeHealthyAroundHungApp(run) else {
            run.report.record("Healthy navigation while flapping", failures: ["not run: Stagehand is paused"], detail: "none")
            return
        }
        await hangFocus(first)
        let from = run.mark()
        let flapping = Task { @MainActor in
            for _ in 0..<Self.hangFlapCycles {
                run.hold()
                try? await Task.sleep(for: .milliseconds(Self.hangFlapMilliseconds))
                run.release()
                try? await Task.sleep(for: .milliseconds(Self.hangFlapMilliseconds))
            }
        }
        var typed = run.typed
        let flapFailures = await hangNavigateHealthy(run.healthy, round: 1, typed: &typed)
        run.typed = typed
        await flapping.value
        run.release()
        await waitUntilIdle()
        let measured = hangEvents(since: from, run)
        run.report.record("Healthy navigation while flapping",
                          failures: flapFailures + measured.problems + measured.stallFailures(Self.hangStallLimitMilliseconds),
                          detail: measured.stallSummary)
    }

    // 8. Pause restores the hung app's windows to where they were before Stagehand started.
    // After flapping the app may still be marked: pause leaves its windows to recovery,
    // which puts them back once it answers steadily.
    func hangCheckFramesRestored(_ run: HangStageRun, system: WindowSystem) async {
        pause()
        try? await Task.sleep(for: .milliseconds(300))
        let recovered = await hangWaitUntil(.seconds(10)) { system.pendingRecoveryWindowIDs.isDisjoint(with: run.hungIDs) }
        var frameFailures: [String] = recovered ? [] : ["recovery had not put the hung app's windows back 10 s after pause"]
        for (id, original) in run.originalFrames.sorted(by: { $0.key < $1.key }) {
            let actual = system.observedFrame(windowID: id)
            if !(actual.map { framesMatch(observed: $0, target: original) } ?? false) {
                frameFailures.append("\(run.titles[id] ?? id) is at \(actual.map { "\($0)" } ?? "an unreadable frame"), not \(original)")
            }
        }
        run.report.record("Hung app's frames restored", failures: frameFailures, detail: "\(run.originalFrames.count) windows")
    }

    func hangCheckTyping(_ run: HangStageRun, reports: URL) {
        let titles = run.titles
        let typingFailures = run.typed.compactMap { probe -> String? in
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
        run.report.record("Typing during the hang stage", failures: typingFailures + leaks,
                          detail: "\(run.typed.count) typed checks, \(run.blockedTexts) that must land nowhere")
    }
}
