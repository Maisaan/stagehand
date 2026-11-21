import AppKit
import QuartzCore
import SwiftUI
import StagehandCore
import StagehandPlatform

/// Time from the kernel's process start to applicationDidFinishLaunching.
@MainActor var launchFinishedMilliseconds: Int?
/// Time to construct the model in applicationDidFinishLaunching.
@MainActor var modelInitMilliseconds: Int?

/// `--benchmark`: measures startup, navigation latency, ribbon frame cost, main-thread
/// stalls, and interface load times against the disposable acceptance probe windows.
extension StagehandModel {
    func runBenchmark(probeURL: URL, busy: Bool, switches: Int = 24, rawOutput: URL? = nil) async -> String {
        var record = BenchmarkRecord()
        record.build = .running
        var lines: [String] = []
        let ownerInput = OwnerInputMonitor()
        ownerInput.start()
        await performBenchmark(probeURL: probeURL, busy: busy, switches: switches, record: &record, lines: &lines)
        record.noteOwnerInput(ownerInput.stop())
        lines.append("Owner input during run: \(record.ownerInput ?? "unknown")")
        if let rawOutput {
            do {
                try record.jsonData().write(to: rawOutput)
            } catch {
                record.failures.append("raw samples not written to \(rawOutput.path): \(error.localizedDescription)")
            }
        }
        lines.append(record.resultLine)
        return lines.joined(separator: "\n")
    }

    private func performBenchmark(probeURL: URL, busy: Bool, switches: Int,
                                  record: inout BenchmarkRecord, lines: inout [String]) async {
        func fail(_ reason: String) {
            record.failures.append("setup: " + reason)
            lines.append("FAIL: " + reason)
        }
        guard Bundle(url: probeURL)?.bundleIdentifier == "dev.stagehand.AcceptanceProbe" else {
            return fail("expected dist/AcceptanceProbe.app.")
        }
        guard accessibilityGranted, let system = windowSystem as? WindowSystem else {
            return fail("Accessibility permission is missing for this build.")
        }
        guard let screen = builtInScreen else { return fail("no built-in display.") }
        let loggingWasEnabled = diagnostics.isEnabled
        let activityWasEnabled = MainThreadActivity.isEnabled
        MainThreadActivity.setEnabled(true)
        defer { MainThreadActivity.setEnabled(activityWasEnabled) }
        let logging = !ProcessInfo.processInfo.arguments.contains("--no-diagnostics")
        let measuresStacking = ProcessInfo.processInfo.arguments.contains("--stacking")
        let arrangesTile = ProcessInfo.processInfo.arguments.contains("--tiles")
        let drivesGestures = ProcessInfo.processInfo.arguments.contains("--gestures")
        let arguments = ProcessInfo.processInfo.arguments
        let requestedWindows = arguments.firstIndex(of: "--probe-windows")
            .flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil }
        guard let probeWindows = Self.probeWindows(total: requestedWindows ?? Self.defaultProbeWindowCount) else {
            return fail("--probe-windows needs a whole number of at least \(Self.probeLabels.count).")
        }
        let windowCount = probeWindows.reduce(0, +)
        let ribbonFramesPerSecond = Double(preferredRibbonFrameRate(maximum: screen.maximumFramesPerSecond))
        record.environment = .init(
            displayWidthPoints: screen.frame.width,
            displayHeightPoints: screen.frame.height,
            backingScale: screen.backingScaleFactor,
            maximumFramesPerSecond: screen.maximumFramesPerSecond,
            ribbonFramesPerSecond: ribbonFramesPerSecond,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        record.settings = .init(gap: gap, widthPresets: widthPresets, loggingEnabled: logging, busyProbes: busy,
                                measuresStacking: measuresStacking, tiles: arrangesTile, switches: switches,
                                gestures: drivesGestures, probeWindows: probeWindows)
        let stallKinds = BenchmarkRecord.StallKind.Thresholds()
        record.stallKindThresholds = stallKinds
        diagnostics.isEnabled = logging
        windowSystem.focusDiagnosticsEnabled = logging
        // Marks the probe-driven run so scripts/analyze-log.py can leave it out of real usage.
        diagnostics.record("diagnostic_run_began", details: ["kind": "benchmark"])
        let reports = FileManager.default.temporaryDirectory
            .appendingPathComponent("stagehand-benchmark-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        var probes: [NSRunningApplication] = []
        let previousApp = NSWorkspace.shared.frontmostApplication
        defer {
            diagnostics.record("diagnostic_run_ended", details: ["kind": "benchmark"])
            diagnostics.eventObserver = nil
            ribbonMotion.onFrameTiming = nil
            pause()
            system.managedBundleIdentifiers = nil
            for probe in probes { probe.terminate() }
            try? FileManager.default.removeItem(at: reports)
            _ = previousApp?.activate(options: [])
            diagnostics.isEnabled = loggingWasEnabled
            windowSystem.focusDiagnosticsEnabled = diagnosticLoggingEnabled
        }
        for (label, count) in zip(Self.probeLabels, probeWindows) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.arguments = ["--windows", String(count), "--report", reports.path, "--label", label]
                + (busy ? ["--busy"] : [])
            guard let probe = try? await NSWorkspace.shared.openApplication(at: probeURL, configuration: configuration) else {
                return fail("could not launch the probe.")
            }
            probes.append(probe)
        }
        system.managedBundleIdentifiers = ["dev.stagehand.AcceptanceProbe"]
        let discoveryDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while system.scanWindows().count < windowCount, ContinuousClock.now < discoveryDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard system.scanWindows().count == windowCount else { return fail("the probe windows did not appear.") }
        try? await Task.sleep(for: .milliseconds(400))
        var scans: [Double] = []
        for _ in 0..<9 {
            let began = CACurrentMediaTime()
            _ = system.scanWindows()
            scans.append((CACurrentMediaTime() - began) * 1_000)
        }

        lines.append("Benchmark (\(busy ? "busy" : "responsive") probes, \(windowCount) windows in "
            + "\(probeWindows.count) apps (\(probeWindows.map(String.init).joined(separator: "+"))), \(switches) switches"
            + (arrangesTile ? ", two windows side by side in one tile, tiles "
                + String(format: "%.2f", Self.tileBenchmarkWidthFraction) + " of the screen wide" : "")
            + (drivesGestures ? ", synthetic gestures" : "")
            + (logging ? ")" : ", diagnostic logging off)"))
        if let launchFinishedMilliseconds { lines.append("Launch to didFinishLaunching: \(launchFinishedMilliseconds) ms") }
        if let modelInitMilliseconds { lines.append("Model init: \(modelInitMilliseconds) ms") }
        lines.append("Window scan (\(probeWindows.count) apps): " + Self.percentiles(scans, digits: 1))
        let monitor = MainThreadLatencyMonitor()

        // Startup: Start through the first settled layout.
        let startRecorder = BenchmarkSwitchRecorder()
        diagnostics.eventObserver = { startRecorder.observe($0) }
        changeTraceSink = { startRecorder.observe($0) }
        monitor.start()
        let startCostBegan = BenchmarkRecord.ResourceMark.now()
        let startBegan = CACurrentMediaTime()
        start()
        let startReturned = CACurrentMediaTime()
        let startIdle = await benchmarkWaitUntilIdle()
        let startSettled = CACurrentMediaTime()
        let startWaitSamples = monitor.stop()
        let startCost = BenchmarkRecord.ResourceCost(from: startCostBegan, to: .now())
        diagnostics.eventObserver = nil
        changeTraceSink = nil
        let startWaits = startWaitSamples.map(\.milliseconds)
        let startStalls = Self.stalls(in: startWaitSamples, recorder: startRecorder, thresholds: stallKinds)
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
        guard isRunning else { return fail("Stagehand did not start. Warning: \(warning ?? "none")") }
        if arrangesTile {
            // The focused window shares a tile with a neighbor, so every switch between
            // tiles crosses or reveals a multi-pane tile: several windows written for one place.
            navigate(.arrangeTile(.sideBySide))
            guard await benchmarkWaitUntilIdle() else { return fail("arranging two probe windows did not settle.") }
            guard state.currentSpace.tiles.contains(where: \.isMultiPane) else {
                return fail("could not arrange two probe windows side by side.")
            }
            // Three tiles at the probes' own 640-point width fit a wide screen with a
            // negative gap (1640 of 1800 points at -140), so no switch would slide and
            // the run would measure no motion. Tiles this wide overflow the screen for
            // every allowed gap, so each switch between tiles scrolls.
            state = Self.widenedForTileBenchmark(state)
            enqueue(.refresh)
            guard await benchmarkWaitUntilIdle() else { return fail("widening the probe tiles did not settle.") }
            guard let availableFrame,
                  Self.everyTileSwitchScrolls(state, availableFrame: availableFrame, gap: gap, paneGap: paneGap) else {
                return fail("the probe tiles fit on screen, so switches would not slide.")
            }
        }
        let frameInterval = 1 / ribbonFramesPerSecond

        // Sequential switches: one at a time, settled between them.
        var forward = true
        let sequential = await measureSwitchPhase(count: switches, busy: busy, probes: probes,
                                                  measuresStacking: measuresStacking, monitor: monitor,
                                                  frameInterval: frameInterval, stallKinds: stallKinds) {
            var predicted = state
            if !predicted.applyStepToWindow(forward ? .focusNext : .focusPrevious) { forward.toggle() }
            return forward ? .focusNext : .focusPrevious
        }
        record.phases.sequential = sequential
        record.failures += BenchmarkRecord.switchFailures(sequential, name: "sequential")
        lines.append("Sequential switches:")
        lines += Self.switchPhaseLines(sequential, measuresStacking: measuresStacking, attributesStalls: true)

        // Rapid switches with reversals, as in acceptance.
        var rapidRejections = 0
        let rapidRecorder = BenchmarkSwitchRecorder()
        diagnostics.eventObserver = { event in
            rapidRecorder.observe(event)
            if event == "navigation_focus_rejected" { rapidRejections += 1 }
        }
        changeTraceSink = { rapidRecorder.observe($0) }
        monitor.start()
        let rapidCostBegan = BenchmarkRecord.ResourceMark.now()
        let rapidBegan = CACurrentMediaTime()
        var predicted = state
        for index in 0..<switches {
            let action: NavigationAction = index % 7 == 3 || index % 11 == 5 ? .focusPrevious : .focusNext
            if !predicted.applyStepToWindow(action) {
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
        let rapidWaitSamples = monitor.stop()
        let rapidCost = BenchmarkRecord.ResourceCost(from: rapidCostBegan, to: .now())
        diagnostics.eventObserver = nil
        changeTraceSink = nil
        let rapidWaits = rapidWaitSamples.map(\.milliseconds)
        let rapidStalls = Self.stalls(in: rapidWaitSamples, recorder: rapidRecorder, thresholds: stallKinds)
        // A busy probe spins 150 ms on activation, longer than the 100 ms Accessibility
        // timeout, so focus is read after the same pause the other phases leave.
        try? await Task.sleep(for: .milliseconds(busy ? 300 : 150))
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

        if drivesGestures {
            let gestures = await measureGesturePhase(busy: busy, monitor: monitor, frameInterval: frameInterval,
                                                     stallKinds: stallKinds)
            record.phases.gestures = gestures
            record.failures += BenchmarkRecord.gestureFailures(gestures)
            lines.append("Gestures (model path: fixed displacement schedules through the gesture handler, "
                + "not trackpad recognition or delivery):")
            lines += Self.gesturePhaseLines(gestures)
        }

        if arrangesTile, let tile = state.currentSpace.tiles.first(where: \.isMultiPane) {
            // Focus moving between the two panes of the tile: no slide, one focus each.
            focusWindow(tile.windowIDs[0])
            if await benchmarkWaitUntilIdle() {
                var paneIndex = 0
                let panes = await measureSwitchPhase(count: 16, busy: busy, probes: probes,
                                                     measuresStacking: false, monitor: monitor,
                                                     frameInterval: frameInterval, stallKinds: stallKinds) {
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

        // Space switches: no slide; the outgoing space is parked as a whole.
        navigate(.moveToSpace(index: 1, follow: false))
        let spaceSetupIdle = await benchmarkWaitUntilIdle()
        if spaceSetupIdle, state.spaces[1].windowIDs.count == 1 {
            var spaceIndex = 0
            let spaces = await measureSwitchPhase(count: 16, busy: busy, probes: probes,
                                                  measuresStacking: measuresStacking, monitor: monitor,
                                                  frameInterval: frameInterval, stallKinds: stallKinds) {
                defer { spaceIndex += 1 }
                return spaceIndex.isMultiple(of: 2) ? .nextSpace : .previousSpace
            }
            record.phases.spaces = spaces
            record.failures += BenchmarkRecord.switchFailures(spaces, name: "spaces")
            lines.append("Space switches:")
            lines += Self.switchPhaseLines(spaces, measuresStacking: measuresStacking, attributesStalls: false)
        } else {
            record.failures.append("spaces: setup failed")
            lines.append("Space switches: setup failed")
        }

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

        // Idle: nothing driven and no latency monitor, so the cost is Stagehand's own.
        _ = await benchmarkWaitUntilIdle()
        try? await Task.sleep(for: Self.idleSettleDelay)
        let idleBegan = BenchmarkRecord.ResourceMark.now()
        try? await Task.sleep(for: Self.idleDuration)
        let idleCost = BenchmarkRecord.ResourceCost(from: idleBegan, to: .now())
        record.phases.idle = .init(seconds: idleCost.durationMs / 1_000, resourceCost: idleCost)
        lines.append(String(format: "Idle %.0f s, latency monitor stopped: ", idleCost.durationMs / 1_000)
            + Self.costSummary(idleCost))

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

    static let probeLabels = ["a", "b", "c"]
    static let defaultProbeWindowCount = 4

    /// `total` windows over the probe processes, the first ones taking one more when it
    /// does not divide: 4 is 2+1+1, 12 is 4+4+4. Nil when a process would have none.
    static func probeWindows(total: Int) -> [Int]? {
        let processes = probeLabels.count
        guard total >= processes else { return nil }
        return (0..<processes).map { total / processes + ($0 < total % processes ? 1 : 0) }
    }

    static let idleDuration: Duration = .seconds(10)
    /// Lets the app bar shown by the interface phase dismiss (after 1.5 s) before idle is measured.
    static let idleSettleDelay: Duration = .seconds(2)

    /// Runs `count` navigations, each settled before the next, and times motion, focus and frames.
    private func measureSwitchPhase(count: Int, busy: Bool, probes: [NSRunningApplication], measuresStacking: Bool,
                                    monitor: MainThreadLatencyMonitor, frameInterval: Double,
                                    stallKinds: BenchmarkRecord.StallKind.Thresholds,
                                    nextAction: () -> NavigationAction) async -> BenchmarkRecord.SwitchPhase {
        let recorder = BenchmarkSwitchRecorder()
        diagnostics.eventObserver = { recorder.observe($0) }
        changeTraceSink = { recorder.observe($0) }
        ribbonMotion.onFrameTiming = { recorder.frame(at: $0, work: $1, interval: frameInterval) }
        defer {
            diagnostics.eventObserver = nil
            changeTraceSink = nil
            ribbonMotion.onFrameTiming = nil
        }
        var phase = BenchmarkRecord.SwitchPhase()
        monitor.start()
        let costBegan = BenchmarkRecord.ResourceMark.now()
        for _ in 0..<count {
            let action = nextAction()
            let began = CACurrentMediaTime()
            recorder.begin(at: began)
            let lastQueued = lastChangeID
            navigate(action)
            recorder.expectChange(lastChangeID > lastQueued ? lastChangeID : nil)
            let stackingTask = frontmostPoll(measuresStacking ? state.focusedWindowID : nil,
                                             since: began, probes: probes)
            let idle = await benchmarkWaitUntilIdle()
            var timing = recorder.finish()
            timing.settledMs = (CACurrentMediaTime() - began) * 1_000
            timing.timedOut = !idle
            let stacking = await stackingTask.value
            if measuresStacking {
                timing.frontmostMs = stacking.front
                timing.reordersAfterFrontmost = stacking.reorders
            }
            if timing.slid {
                let motion = windowSystem.motionWriteStatistics(reset: false, focusedWindowID: state.focusedWindowID)
                timing.focusedGapMs = motion["focusedMotionGapMilliseconds"].flatMap(Double.init)
                timing.largestGapMs = motion["largestMotionGapMilliseconds"].flatMap(Double.init)
            }
            phase.switches.append(timing)
            try? await Task.sleep(for: .milliseconds(busy ? 300 : 150))
        }
        let waits = monitor.stop()
        phase.resourceCost = BenchmarkRecord.ResourceCost(from: costBegan, to: .now())
        phase.mainThreadWaitsMs = waits.map(\.milliseconds)
        phase.stalls = Self.stalls(in: waits, recorder: recorder, thresholds: stallKinds)
        phase.finalFocusMismatch = finalFocusMismatch()
        phase.finalFocusMatches = phase.finalFocusMismatch == nil
        return phase
    }

    /// The waits over `MainThreadLatencyMonitor.stallMilliseconds`, attributed to the phase, change step and call.
    static func stalls(in waits: [MainThreadLatencyMonitor.Wait], recorder: BenchmarkSwitchRecorder,
                       thresholds: BenchmarkRecord.StallKind.Thresholds) -> [BenchmarkRecord.Stall] {
        waits.filter { $0.milliseconds > MainThreadLatencyMonitor.stallMilliseconds }.map {
            BenchmarkRecord.Stall(
                waitedMs: $0.milliseconds,
                label: $0.label.replacingOccurrences(of: #" pid=-?\d+"#, with: "", options: .regularExpression),
                phase: recorder.lastEvent(atOrBefore: $0.postedUptime) ?? "before",
                changeStep: recorder.changeStep(at: $0.postedUptime),
                mainThreadCPUMs: $0.mainThreadCPUMilliseconds,
                loadAverage: $0.loadAverage,
                kind: BenchmarkRecord.StallKind.classify(waitedMs: $0.milliseconds,
                                                         mainThreadCPUMs: $0.mainThreadCPUMilliseconds,
                                                         loadAverage: $0.loadAverage, thresholds: thresholds)
            )
        }
    }

    /// Stall time by kind and by the call most often running.
    static func stallAttributionLines(_ stalls: [BenchmarkRecord.Stall]) -> [String] {
        guard !stalls.isEmpty else { return ["  stalls by kind: none", "  stalls by call: none"] }
        func total(_ group: [BenchmarkRecord.Stall]) -> Int { Int(group.reduce(0) { $0 + $1.waitedMs }) }
        let kinds = Dictionary(grouping: stalls) { $0.kind?.rawValue ?? "unknown" }
            .sorted { total($0.value) > total($1.value) }
            .map { "\($0.key) \(total($0.value)) ms (\($0.value.count))" }
        let loads = stalls.compactMap(\.loadAverage).sorted()
        let load = loads.isEmpty ? "" : String(format: "; load %.1f-%.1f", loads.first!, loads.last!)
        let calls = Dictionary(grouping: stalls, by: \.label).sorted { total($0.value) > total($1.value) }
            .prefix(4).map { "\($0.key) \(total($0.value))" }
        return ["  stalls by kind: " + kinds.joined(separator: ", ") + load,
                "  stalls by call: " + calls.joined(separator: ", ")]
    }

    /// Nil when macOS reports the ribbon's focused window; otherwise what each side says.
    private func finalFocusMismatch() -> String? {
        guard isRunning else { return "Stagehand is not running" }
        let observed = windowSystem.focusedWindowID()
        guard observed != state.focusedWindowID else { return nil }
        return "macOS reports \(observed ?? "no readable focused window"), the ribbon \(state.focusedWindowID ?? "none")"
    }

    private static func switchPhaseLines(_ phase: BenchmarkRecord.SwitchPhase, measuresStacking: Bool,
                                         attributesStalls: Bool) -> [String] {
        let switches = phase.switches
        var lines = [
            "  slid on \(switches.count(where: \.slid)) of \(switches.count) switches",
            "  to motion scheduled: " + percentiles(switches.compactMap(\.motionScheduledMs)),
            "  to focus confirmed: " + percentiles(switches.compactMap(\.focusMs))
                + ", rejected \(switches.count(where: \.focusRejected))"
                + ", no attempt \(switches.count { !$0.focusAttempted })",
            "  to settled: " + percentiles(switches.map(\.settledMs))
                + ", timed out \(switches.count(where: \.timedOut))",
            "  from queued: wait " + percentiles(switches.compactMap(\.queueWaitMs))
                + "; first acknowledged write of the destination " + percentiles(switches.compactMap(\.firstAcknowledgedWriteMs))
                + "; motion ended " + percentiles(switches.compactMap(\.motionEndedMs)),
            "  motion writes: acknowledged \(switches.compactMap(\.motionWritesAcknowledged).reduce(0, +))"
                + ", unacknowledged \(switches.compactMap(\.motionWritesUnacknowledged).reduce(0, +))"
                + ", failed \(switches.compactMap(\.motionWritesFailed).reduce(0, +))"
        ]
        if measuresStacking {
            let front = switches.map(\.frontmostMs)
            let reorders = switches.compactMap(\.reordersAfterFrontmost)
            lines.append("  destination frontmost on screen: " + percentiles(front.compactMap { $0 })
                + ", never within 1 s: \(front.count { $0 == nil })")
            lines.append("  stacking reorders after the destination was in front: \(reorders.reduce(0, +)) in "
                + "\(reorders.count { $0 > 0 }) of \(reorders.count) switches")
        }
        let work = switches.flatMap(\.frameWorkMs)
        if !work.isEmpty {
            let dropped = switches.map(\.droppedFrames).reduce(0, +)
            lines.append("  frame work per tick: " + percentiles(work, digits: 2)
                + ", dropped frames \(dropped) of \(work.count + dropped)")
            lines.append("  longest freeze of the destination window mid-motion: "
                + percentiles(switches.compactMap(\.focusedGapMs)))
            lines.append("  longest freeze of any moving window: " + percentiles(switches.compactMap(\.largestGapMs)))
        }
        lines.append("  main thread: " + stallSummary(phase.mainThreadWaitsMs))
        if let cost = phase.resourceCost { lines.append("  cost: " + costSummary(cost)) }
        if attributesStalls {
            func totals(_ key: (BenchmarkRecord.Stall) -> String) -> [(String, Double)] {
                Dictionary(grouping: phase.stalls, by: key).mapValues { $0.reduce(0) { $0 + $1.waitedMs } }
                    .sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
            }
            lines.append("  stalls by phase: " + totals(\.phase).map { "\($0.0) \(Int($0.1))" }.joined(separator: ", "))
            lines.append("  stalls by change step: " + totals { $0.changeStep ?? "between changes" }
                .map { "\($0.0) \(Int($0.1))" }.joined(separator: ", "))
            lines += stallAttributionLines(phase.stalls)
        }
        if let finalFocusMatches = phase.finalFocusMatches {
            lines.append("Final focus matches the ribbon: \(finalFocusMatches)"
                + (phase.finalFocusMismatch.map { " (\($0))" } ?? ""))
        }
        return lines
    }

    /// Milliseconds from `since` until WindowServer lists the window frontmost among the
    /// probes' on-screen windows (nil if not within a second), and how many times the
    /// probes' front-to-back order changed after that during the next 600 ms: a
    /// reordering the user can see as a flicker.
    /// Polls the window list off the main thread, so neither the polling nor its
    /// 600 ms hold after the destination comes to the front shows up as time to
    /// settled. Only with --stacking: polling every 4 ms from any thread still
    /// froze the main thread for ~500 ms at the start of motion in 4 of 6 busy
    /// runs, and none in 2 runs without it.
    private func frontmostPoll(_ windowID: String?, since: Double,
                               probes: [NSRunningApplication]) -> Task<(front: Double?, reorders: Int), Never> {
        let number = windowID.flatMap { windowSystem.windowNumber(for: $0) }
        let pids = Set(probes.map(\.processIdentifier))
        return Task.detached(priority: .utility) {
            guard let number else { return (nil, 0) }
            return await Self.timeUntilFrontmost(number, since: since, pids: pids)
        }
    }

    nonisolated private static func timeUntilFrontmost(_ number: UInt32, since: Double,
                                                       pids: Set<pid_t>) async -> (front: Double?, reorders: Int) {
        func order() -> [UInt32] {
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            return info.compactMap { window in
                guard (window[kCGWindowOwnerPID as String] as? Int32).map(pids.contains) == true,
                      (window[kCGWindowLayer as String] as? Int) == 0 else { return nil }
                return window[kCGWindowNumber as String] as? UInt32
            }
        }
        var front: Double?
        var last: [UInt32] = []
        var reorders = 0
        while CACurrentMediaTime() - since < (front == nil ? 1 : 0.6 + (front ?? 0) / 1_000) {
            let current = order()
            if front == nil, current.first == number {
                front = (CACurrentMediaTime() - since) * 1_000
                last = current
            } else if front != nil, current != last {
                reorders += 1
                last = current
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
        return (front, reorders)
    }

    /// The tile width the `--tiles` run sets, one of the default presets.
    static let tileBenchmarkWidthFraction = 0.75

    /// Every tile in the current space at `tileBenchmarkWidthFraction`. Three
    /// such tiles overflow the screen for any gap in `GapInput.tileGapBounds`.
    static func widenedForTileBenchmark(_ state: WorkspaceState) -> WorkspaceState {
        var widened = state
        for tile in state.currentSpace.tiles {
            widened.setWidthFraction(tileBenchmarkWidthFraction, for: tile.activeWindowID)
        }
        return widened
    }

    /// Whether focusing each tile puts the ribbon at a different offset from its
    /// neighbors', so every switch between adjacent tiles slides. False when the
    /// whole ribbon fits on screen, or a clamped end leaves two tiles at one offset.
    static func everyTileSwitchScrolls(_ state: WorkspaceState, availableFrame: CGRect,
                                       gap: Double, paneGap: Double) -> Bool {
        let tiles = state.currentSpace.tiles
        guard tiles.count > 1 else { return false }
        let reference = tiles[0].windowIDs[0]
        var offsets: [CGFloat] = []
        for tile in tiles {
            var focused = state
            focused.focus(windowID: tile.activeWindowID)
            let placements = WindowLayout.placements(for: focused, availableFrame: availableFrame,
                                                     gap: CGFloat(gap), paneGap: CGFloat(paneGap))
            guard let x = placements.first(where: { $0.windowID == reference })?.frame.minX else { return false }
            offsets.append(x)
        }
        return zip(offsets, offsets.dropFirst()).allSatisfy { abs($0 - $1) >= 1 }
    }

    /// False when the change queue or ribbon motion was still busy at the timeout.
    func benchmarkWaitUntilIdle(timeout: Duration = .seconds(8)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while changes.isProcessing || ribbonMotion.isRunning {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    static func percentiles(_ values: [Double], digits: Int = 0) -> String {
        guard !values.isEmpty else { return "n=0" }
        let sorted = values.sorted()
        let at = { (p: Double) in sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        let format = "%.\(digits)f"
        return "n=\(sorted.count) p50=" + String(format: format, at(0.5)) + " p90=" + String(format: format, at(0.9))
            + " max=" + String(format: format, sorted.last!) + " ms"
    }

    /// The whole process's CPU and wakeups over a phase, the latency monitor's own included unless stopped.
    static func costSummary(_ cost: BenchmarkRecord.ResourceCost) -> String {
        guard let cpu = cost.cpuMs, let percent = cost.cpuPercent, let idle = cost.idleWakeupsPerSecond,
              let interrupt = cost.interruptWakeupsPerSecond else {
            return String(format: "unavailable (resource usage could not be read) over %.1f s", cost.durationMs / 1_000)
        }
        return String(format: "CPU %.0f ms (%.1f%% of %.1f s), wakeups %.0f/s idle, %.0f/s interrupt",
                      cpu, percent, cost.durationMs / 1_000, idle, interrupt)
    }

    /// Main-thread wait for a posted block: the worst cases and total time beyond one frame.
    static func stallSummary(_ samples: [Double]) -> String {
        guard !samples.isEmpty else { return "no samples" }
        let sorted = samples.sorted()
        let beyondFrame = samples.reduce(0) { $0 + max(0, $1 - 16.7) }
        return String(format: "p99 %.1f ms, max %.0f ms, %d waits over 33 ms, %.0f ms blocked beyond one frame",
                      sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))], sorted.last!,
                      samples.count { $0 > 33 }, beyondFrame)
    }
}

@MainActor
final class BenchmarkSwitchRecorder {
    private var current: BenchmarkRecord.Switch?
    private var began = 0.0
    private var lastTick: Double?
    private var events: [(uptime: Double, name: String)] = []
    private var traces: [EndedChangeTrace] = []
    private var expectedChangeID: Int?

    func begin(at uptime: Double) {
        current = BenchmarkRecord.Switch()
        began = uptime
        lastTick = nil
        expectedChangeID = nil
    }

    /// The change the switch queued; nil when it queued none.
    func expectChange(_ id: Int?) {
        expectedChangeID = id
    }

    func observe(_ ended: EndedChangeTrace) {
        traces.append(ended)
        if ended.changeID == expectedChangeID { current?.note(ended) }
    }

    func changeStep(at uptime: Double) -> String? {
        traces.last { $0.trace.queued <= uptime && uptime <= ($0.trace.ended ?? .infinity) }?.trace.step(at: uptime)
    }

    func finish() -> BenchmarkRecord.Switch {
        defer { current = nil }
        return current ?? BenchmarkRecord.Switch()
    }

    func observe(_ event: String) {
        let now = CACurrentMediaTime()
        events.append((now, event))
        let elapsed = (now - began) * 1_000
        switch event {
        case "ribbon_animation_started" where current?.motionScheduledMs == nil:
            current?.motionScheduledMs = elapsed
        case "navigation_focus_succeeded" where current?.focusMs == nil:
            current?.focusMs = elapsed
        case "navigation_focus_rejected":
            current?.focusRejected = true
        default: break
        }
    }

    func frame(at timestamp: Double, work: Double, interval: Double) {
        guard current != nil else { return }
        current?.frameWorkMs.append(work * 1_000)
        if let lastTick {
            current?.droppedFrames += max(0, Int(((timestamp - lastTick) / interval).rounded()) - 1)
        }
        lastTick = timestamp
    }

    func lastEvent(atOrBefore uptime: Double) -> String? {
        events.last { $0.uptime <= uptime }?.name
    }
}
