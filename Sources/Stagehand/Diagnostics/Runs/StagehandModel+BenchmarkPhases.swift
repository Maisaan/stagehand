import AppKit
import QuartzCore
import SwiftUI
import StagehandCore
import StagehandPlatform

struct BenchmarkRun {
    let options: BenchmarkOptions
    let switches: Int
    let probes: [NSRunningApplication]
    let monitor: MainThreadLatencyMonitor
    let frameInterval: Double
    let stallKinds: BenchmarkRecord.StallKind.Thresholds
}

extension StagehandModel {
    func measureStartPhase(_ run: BenchmarkRun, record: inout BenchmarkRecord, lines: inout [String]) async {
        // Startup: Start through the first settled layout.
        let startRecorder = BenchmarkSwitchRecorder()
        diagnostics.eventObserver = { startRecorder.observe($0) }
        changeTraceSink = { startRecorder.observe($0) }
        run.monitor.start()
        let startCostBegan = BenchmarkRecord.ResourceMark.now()
        let startBegan = CACurrentMediaTime()
        start()
        let startReturned = CACurrentMediaTime()
        let startIdle = await benchmarkWaitUntilIdle()
        let startSettled = CACurrentMediaTime()
        let startWaitSamples = run.monitor.stop()
        let startCost = BenchmarkRecord.ResourceCost(from: startCostBegan, to: .now())
        diagnostics.eventObserver = nil
        changeTraceSink = nil
        let startWaits = startWaitSamples.map(\.milliseconds)
        let startStalls = Self.stalls(in: startWaitSamples, recorder: startRecorder, thresholds: run.stallKinds)
        record.phases.start = .init(callMs: (startReturned - startBegan) * 1_000,
                                    settledMs: (startSettled - startBegan) * 1_000,
                                    timedOut: !startIdle, mainThreadWaitsMs: startWaits, stalls: startStalls,
                                    resourceCost: startCost)
        lines.append(String(format: "Start: call %.0f ms, settled %.0f ms", (startReturned - startBegan) * 1_000,
                            (startSettled - startBegan) * 1_000) + (startIdle ? "" : " (timed out)"))
        lines.append("  main thread: " + Self.stallSummary(startWaits))
        lines += Self.stallAttributionLines(startStalls)
        lines.append("  cost: " + Self.costSummary(startCost))
        if !startIdle { record.failures.append("start: idle wait timed out") }
    }

    func arrangeBenchmarkTile() async -> String? {
        // The focused window shares a tile with a neighbor, so every switch between
        // tiles crosses or reveals a multi-pane tile: several windows written for one place.
        navigate(.arrangeTile(.sideBySide))
        guard await benchmarkWaitUntilIdle() else { return "arranging two probe windows did not settle." }
        guard state.currentSpace.tiles.contains(where: \.isMultiPane) else {
            return "could not arrange two probe windows side by side."
        }
        // Three tiles at the probes' own 640-point width fit a wide screen with a
        // negative gap (1640 of 1800 points at -140), so no switch would slide and
        // the run would measure no motion. Tiles this wide overflow the screen for
        // every allowed gap, so each switch between tiles scrolls.
        state = Self.widenedForTileBenchmark(state)
        enqueue(.refresh)
        guard await benchmarkWaitUntilIdle() else { return "widening the probe tiles did not settle." }
        guard let availableFrame,
              Self.everyTileSwitchScrolls(state, availableFrame: availableFrame, gap: gap, paneGap: paneGap) else {
            return "the probe tiles fit on screen, so switches would not slide."
        }
        return nil
    }

    func measureSequentialPhase(_ run: BenchmarkRun, record: inout BenchmarkRecord, lines: inout [String]) async {
        // Sequential switches: one at a time, settled between them.
        var forward = true
        let sequential = await measureSwitchPhase(count: run.switches, busy: run.options.busy, probes: run.probes,
                                                  measuresStacking: run.options.measuresStacking, monitor: run.monitor,
                                                  frameInterval: run.frameInterval, stallKinds: run.stallKinds) {
            var predicted = state
            if !predicted.apply(forward ? .focusNext : .focusPrevious) { forward.toggle() }
            return forward ? .focusNext : .focusPrevious
        }
        record.phases.sequential = sequential
        record.failures += BenchmarkRecord.switchFailures(sequential, name: "sequential")
        lines.append("Sequential switches:")
        lines += Self.switchPhaseLines(sequential, measuresStacking: run.options.measuresStacking, attributesStalls: true)
    }

    func measureRapidPhase(_ run: BenchmarkRun, record: inout BenchmarkRecord, lines: inout [String]) async {
        // Rapid switches with reversals, as in acceptance.
        var rapidRejections = 0
        let rapidRecorder = BenchmarkSwitchRecorder()
        diagnostics.eventObserver = { event in
            rapidRecorder.observe(event)
            if event == "navigation_focus_rejected" { rapidRejections += 1 }
        }
        changeTraceSink = { rapidRecorder.observe($0) }
        run.monitor.start()
        let rapidCostBegan = BenchmarkRecord.ResourceMark.now()
        let rapidBegan = CACurrentMediaTime()
        var predicted = state
        for index in 0..<run.switches {
            let action: NavigationAction = index % 7 == 3 || index % 11 == 5 ? .focusPrevious : .focusNext
            if !predicted.apply(action) {
                let reverse: NavigationAction = action == .focusNext ? .focusPrevious : .focusNext
                predicted.apply(reverse)
                navigate(reverse)
            } else {
                navigate(action)
            }
            try? await Task.sleep(for: .milliseconds(index % 3 == 0 ? 0 : 40))
        }
        let rapidIdle = await benchmarkWaitUntilIdle()
        let rapidSettled = (CACurrentMediaTime() - rapidBegan) * 1_000
        let rapidWaitSamples = run.monitor.stop()
        let rapidCost = BenchmarkRecord.ResourceCost(from: rapidCostBegan, to: .now())
        diagnostics.eventObserver = nil
        changeTraceSink = nil
        let rapidWaits = rapidWaitSamples.map(\.milliseconds)
        let rapidStalls = Self.stalls(in: rapidWaitSamples, recorder: rapidRecorder, thresholds: run.stallKinds)
        // A busy probe spins 150 ms on activation, longer than the 100 ms Accessibility
        // timeout, so focus is read after the same pause the other phases leave.
        try? await Task.sleep(for: .milliseconds(run.options.busy ? 300 : 150))
        let rapidFocusMismatch = finalFocusMismatch()
        let rapidFocusMatches = rapidFocusMismatch == nil
        record.phases.rapid = .init(settledMs: rapidSettled, timedOut: !rapidIdle, mainThreadWaitsMs: rapidWaits,
                                    stalls: rapidStalls, finalFocusMatches: rapidFocusMatches, resourceCost: rapidCost)
        if !rapidIdle { record.failures.append("rapid: idle wait timed out") }
        if rapidRejections > 0 { record.failures.append("rapid: focus rejected \(rapidRejections) times") }
        if let rapidFocusMismatch { record.failures.append("rapid: final focus does not match the ribbon: \(rapidFocusMismatch)") }
        lines.append(String(format: "Rapid switches: settled %.0f ms after the first", rapidSettled)
            + (rapidIdle ? "" : " (timed out)"))
        lines.append("  main thread: " + Self.stallSummary(rapidWaits))
        lines += Self.stallAttributionLines(rapidStalls)
        lines.append("  cost: " + Self.costSummary(rapidCost))
        lines.append("Final focus matches the ribbon: \(rapidFocusMatches)" + (rapidFocusMismatch.map { " (\($0))" } ?? ""))
    }

    func measureGestures(_ run: BenchmarkRun, record: inout BenchmarkRecord, lines: inout [String]) async {
        let gestures = await measureGesturePhase(busy: run.options.busy, monitor: run.monitor, frameInterval: run.frameInterval,
                                                 stallKinds: run.stallKinds)
        record.phases.gestures = gestures
        record.failures += BenchmarkRecord.gestureFailures(gestures)
        lines.append("Gestures (model path: fixed displacement schedules through the gesture handler, "
            + "not trackpad recognition or delivery):")
        lines += Self.gesturePhaseLines(gestures)
    }

    func measurePanePhase(in tile: Tile, _ run: BenchmarkRun, record: inout BenchmarkRecord, lines: inout [String]) async {
        // Focus moving between the two panes of the tile: no slide, one focus each.
        focusWindow(tile.windowIDs[0])
        if await benchmarkWaitUntilIdle() {
            var paneIndex = 0
            let panes = await measureSwitchPhase(count: 16, busy: run.options.busy, probes: run.probes,
                                                 measuresStacking: false, monitor: run.monitor,
                                                 frameInterval: run.frameInterval, stallKinds: run.stallKinds) {
                defer { paneIndex += 1 }
                return paneIndex.isMultiple(of: 2) ? .focusNext : .focusPrevious
            }
            record.phases.panes = panes
            record.failures += BenchmarkRecord.switchFailures(panes, name: "panes")
            lines.append("Pane switches in the tile:")
            lines += Self.switchPhaseLines(panes, measuresStacking: false, attributesStalls: false)
        } else {
            record.failures.append("panes: focusing the tile's first pane did not settle")
        }
    }

    func measureSpacePhase(_ run: BenchmarkRun, record: inout BenchmarkRecord, lines: inout [String]) async {
        // Space switches: no slide; the outgoing space is parked as a whole.
        navigate(.moveToSpace(index: 1, follow: false))
        let spaceSetupIdle = await benchmarkWaitUntilIdle()
        if spaceSetupIdle, state.spaces[1].windowIDs.count == 1 {
            var spaceIndex = 0
            let spaces = await measureSwitchPhase(count: 16, busy: run.options.busy, probes: run.probes,
                                                  measuresStacking: run.options.measuresStacking, monitor: run.monitor,
                                                  frameInterval: run.frameInterval, stallKinds: run.stallKinds) {
                defer { spaceIndex += 1 }
                return spaceIndex.isMultiple(of: 2) ? .nextSpace : .previousSpace
            }
            record.phases.spaces = spaces
            record.failures += BenchmarkRecord.switchFailures(spaces, name: "spaces")
            lines.append("Space switches:")
            lines += Self.switchPhaseLines(spaces, measuresStacking: run.options.measuresStacking, attributesStalls: false)
        } else {
            record.failures.append("spaces: setup failed")
            lines.append("Space switches: setup failed")
        }
    }

    func measureInterfacePhase(record: inout BenchmarkRecord, lines: inout [String]) async {
        // Interface load times.
        let interfaceCostBegan = BenchmarkRecord.ResourceMark.now()
        var appBar: [Double] = []
        for _ in 0..<5 {
            let began = CACurrentMediaTime()
            overlays.showNavigation(state: state, windows: windows)
            appBar.append((CACurrentMediaTime() - began) * 1_000)
            try? await Task.sleep(for: .milliseconds(50))
        }
        lines.append("App bar show: " + appBar.map { String(format: "%.1f", $0) }.joined(separator: ", ") + " ms")
        var settingsTimes: [Double] = []
        for _ in 0..<2 {
            let began = CACurrentMediaTime()
            let settings = SettingsWindow.make(model: self, showOnboarding: {})
            settings.orderFront(nil)
            settings.displayIfNeeded()
            settingsTimes.append((CACurrentMediaTime() - began) * 1_000)
            settings.close()
            try? await Task.sleep(for: .milliseconds(100))
        }
        lines.append("Settings open (create, order front, first draw): "
            + settingsTimes.map { String(format: "%.0f", $0) }.joined(separator: ", ") + " ms")
        var quickTimes: [Double] = []
        for _ in 0..<2 {
            let began = CACurrentMediaTime()
            let panel = QuickControlsPanel(contentView: NSHostingView(rootView: QuickControlsView(
                model: self, openSettings: {}, quit: {}, requestAccessibility: {}
            )))
            panel.present(at: CGPoint(x: 400, y: 400))
            panel.displayIfNeeded()
            quickTimes.append((CACurrentMediaTime() - began) * 1_000)
            panel.orderOut(nil)
            try? await Task.sleep(for: .milliseconds(100))
        }
        lines.append("Quick controls open: " + quickTimes.map { String(format: "%.0f", $0) }.joined(separator: ", ") + " ms")
        let interfaceCost = BenchmarkRecord.ResourceCost(from: interfaceCostBegan, to: .now())
        record.phases.interface = .init(appBarShowMs: appBar, settingsOpenMs: settingsTimes,
                                        quickControlsOpenMs: quickTimes, resourceCost: interfaceCost)
        lines.append("Interface cost: " + Self.costSummary(interfaceCost))
    }

    func measureIdlePhase(record: inout BenchmarkRecord, lines: inout [String]) async {
        // Idle: nothing driven and no latency monitor, so the cost is Stagehand's own.
        _ = await benchmarkWaitUntilIdle()
        try? await Task.sleep(for: Self.idleSettleDelay)
        let idleBegan = BenchmarkRecord.ResourceMark.now()
        try? await Task.sleep(for: Self.idleDuration)
        let idleCost = BenchmarkRecord.ResourceCost(from: idleBegan, to: .now())
        record.phases.idle = .init(seconds: idleCost.durationMs / 1_000, resourceCost: idleCost)
        lines.append(String(format: "Idle %.0f s, latency monitor stopped: ", idleCost.durationMs / 1_000)
            + Self.costSummary(idleCost))
    }

    func measurePausePhase(record: inout BenchmarkRecord, lines: inout [String]) {
        // The restore runs inside the call, so the call's duration is the main-thread stall.
        let pauseCostBegan = BenchmarkRecord.ResourceMark.now()
        let pauseBegan = CACurrentMediaTime()
        pause()
        let pauseMilliseconds = (CACurrentMediaTime() - pauseBegan) * 1_000
        let pauseCost = BenchmarkRecord.ResourceCost(from: pauseCostBegan, to: .now())
        record.phases.pause = .init(callMs: pauseMilliseconds, resourceCost: pauseCost)
        lines.append(String(format: "Pause and restore frames: %.0f ms", pauseMilliseconds))
        lines.append("  cost: " + Self.costSummary(pauseCost))
    }
}
