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
    func runBenchmark(probeURL: URL, options: BenchmarkOptions, switches: Int = 24) async -> String {
        var record = BenchmarkRecord()
        record.build = .running
        var lines: [String] = []
        let ownerInput = OwnerInputMonitor()
        ownerInput.start()
        await performBenchmark(probeURL: probeURL, options: options, switches: switches, record: &record, lines: &lines)
        record.noteOwnerInput(ownerInput.stop())
        lines.append("Owner input during run: \(record.ownerInput ?? "unknown")")
        if let rawOutput = options.rawOutput {
            do {
                try record.jsonData().write(to: rawOutput)
            } catch {
                record.failures.append("raw samples not written to \(rawOutput.path): \(error.localizedDescription)")
            }
        }
        lines.append(record.resultLine)
        return lines.joined(separator: "\n")
    }

    private func performBenchmark(probeURL: URL, options: BenchmarkOptions, switches: Int,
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
        guard let probeWindows = Self.probeWindows(total: options.probeWindowTotal ?? Self.defaultProbeWindowCount) else {
            return fail("--probe-windows needs a whole number of at least \(Self.probeLabels.count).")
        }
        let windowCount = probeWindows.reduce(0, +)
        let ribbonFramesPerSecond = Double(preferredRibbonFrameRate(maximum: screen.maximumFramesPerSecond))
        recordBenchmarkSettings(screen: screen, options: options, switches: switches,
                                probeWindows: probeWindows, record: &record)
        let stallKinds = BenchmarkRecord.StallKind.Thresholds()
        record.stallKindThresholds = stallKinds
        diagnostics.isEnabled = options.logging
        windowSystem.focusDiagnosticsEnabled = options.logging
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
            guard let probe = await launchBenchmarkProbe(probeURL, label: label, windows: count,
                                                         reports: reports, busy: options.busy) else {
                return fail("could not launch the probe.")
            }
            probes.append(probe)
        }
        system.managedBundleIdentifiers = ["dev.stagehand.AcceptanceProbe"]
        guard await Self.waitForProbeWindows(windowCount, in: system) else {
            return fail("the probe windows did not appear.")
        }
        try? await Task.sleep(for: .milliseconds(400))
        let scans = Self.measureWindowScans(system)

        lines.append(Self.benchmarkHeading(options: options, windowCount: windowCount, probeWindows: probeWindows,
                                           switches: switches))
        if let launchFinishedMilliseconds { lines.append("Launch to didFinishLaunching: \(launchFinishedMilliseconds) ms") }
        if let modelInitMilliseconds { lines.append("Model init: \(modelInitMilliseconds) ms") }
        lines.append("Window scan (\(probeWindows.count) apps): " + Self.percentiles(scans, digits: 1))
        let run = BenchmarkRun(options: options, switches: switches, probes: probes,
                               monitor: MainThreadLatencyMonitor(), frameInterval: 1 / ribbonFramesPerSecond,
                               stallKinds: stallKinds)
        await measureStartPhase(run, record: &record, lines: &lines)
        guard isRunning else { return fail("Stagehand did not start. Warning: \(warning ?? "none")") }
        if options.arrangesTile, let reason = await arrangeBenchmarkTile() { return fail(reason) }
        await measureSequentialPhase(run, record: &record, lines: &lines)
        await measureRapidPhase(run, record: &record, lines: &lines)
        if options.drivesGestures { await measureGestures(run, record: &record, lines: &lines) }
        if options.arrangesTile, let tile = state.currentSpace.tiles.first(where: \.isMultiPane) {
            await measurePanePhase(in: tile, run, record: &record, lines: &lines)
        }
        await measureSpacePhase(run, record: &record, lines: &lines)
        await measureInterfacePhase(record: &record, lines: &lines)
        await measureIdlePhase(record: &record, lines: &lines)
        measurePausePhase(record: &record, lines: &lines)
    }

    private func recordBenchmarkSettings(screen: NSScreen, options: BenchmarkOptions, switches: Int,
                                         probeWindows: [Int], record: inout BenchmarkRecord) {
        record.environment = .init(
            displayWidthPoints: screen.frame.width,
            displayHeightPoints: screen.frame.height,
            backingScale: screen.backingScaleFactor,
            maximumFramesPerSecond: screen.maximumFramesPerSecond,
            ribbonFramesPerSecond: Double(preferredRibbonFrameRate(maximum: screen.maximumFramesPerSecond)),
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        record.settings = .init(gap: gap, widthPresets: widthPresets, loggingEnabled: options.logging, busyProbes: options.busy,
                                measuresStacking: options.measuresStacking, tiles: options.arrangesTile, switches: switches,
                                gestures: options.drivesGestures, probeWindows: probeWindows)
    }

    private func launchBenchmarkProbe(_ probeURL: URL, label: String, windows count: Int, reports: URL,
                                      busy: Bool) async -> NSRunningApplication? {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--windows", String(count), "--report", reports.path, "--label", label]
            + (busy ? ["--busy"] : [])
        return try? await NSWorkspace.shared.openApplication(at: probeURL, configuration: configuration)
    }

    private static func waitForProbeWindows(_ windowCount: Int, in system: WindowSystem) async -> Bool {
        let discoveryDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while system.scanWindows().count < windowCount, ContinuousClock.now < discoveryDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return system.scanWindows().count == windowCount
    }

    private static func measureWindowScans(_ system: WindowSystem) -> [Double] {
        var scans: [Double] = []
        for _ in 0..<9 {
            let began = CACurrentMediaTime()
            _ = system.scanWindows()
            scans.append((CACurrentMediaTime() - began) * 1_000)
        }
        return scans
    }

    private static func benchmarkHeading(options: BenchmarkOptions, windowCount: Int, probeWindows: [Int],
                                         switches: Int) -> String {
        "Benchmark (\(options.busy ? "busy" : "responsive") probes, \(windowCount) windows in "
        + "\(probeWindows.count) apps (\(probeWindows.map(String.init).joined(separator: "+"))), \(switches) switches"
        + (options.arrangesTile ? ", two windows side by side in one tile, tiles "
            + String(format: "%.2f", Self.tileBenchmarkWidthFraction) + " of the screen wide" : "")
        + (options.drivesGestures ? ", synthetic gestures" : "")
        + (options.logging ? ")" : ", diagnostic logging off)")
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
    func measureSwitchPhase(count: Int, busy: Bool, probes: [NSRunningApplication], measuresStacking: Bool,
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
    func finalFocusMismatch() -> String? {
        guard isRunning else { return "Stagehand is not running" }
        let observed = windowSystem.focusedWindowID()
        guard observed != state.focusedWindowID else { return nil }
        return "macOS reports \(observed ?? "no readable focused window"), the ribbon \(state.focusedWindowID ?? "none")"
    }

    static func switchPhaseLines(_ phase: BenchmarkRecord.SwitchPhase, measuresStacking: Bool,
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
