import AppKit
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

/// A model wired to fakes, recording diagnostics to a temporary file.
@MainActor
struct ModelHarness {
    let model: StagehandModel
    let windows: FakeWindowSystem
    let overlays: FakeOverlays
    let placeholders = FakePlaceholders()
    let emptySpace = FakeEmptySpace()
    let pointer = FakePointer()
    let logURL: URL
    let preferences = TemporaryDefaults()
    let postedEvents: () -> Int
    let frameDriver = ImmediateFrameDriver()

    /// The Desktop reported to the model; nil means WindowServer gave no identity.
    let desktop: DesktopFixture

    init(windowIDs: [String], focused: String, layoutStore: WorkspaceLayoutStore? = nil,
         transferTimeoutMilliseconds: Int = 4_000,
         motionDriver: (any RibbonFrameDriving)? = nil) {
        let desktop = DesktopFixture()
        self.desktop = desktop
        let windows = FakeWindowSystem()
        let available = NSScreen.screens.first?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        for (index, id) in windowIDs.enumerated() {
            windows.addWindow(id, pid: Int32(100 + index), frame: CGRect(
                x: available.minX + CGFloat(index) * 40, y: 40,
                width: available.width * 0.6, height: available.height * 0.8
            ))
        }
        windows.setFocus(focused)
        emptySpace.windows = windows
        logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("stagehand-model-\(UUID().uuidString).log")
        var posted = 0
        let gate = FocusInputGate(transferTimeoutMilliseconds: transferTimeoutMilliseconds,
                                  installsEventTap: false) { _, _ in posted += 1 }
        let overlays = FakeOverlays()
        model = StagehandModel(
            overlays: overlays,
            diagnostics: DiagnosticLogger(logURL: logURL, enabled: true),
            windowSystem: windows,
            input: FakeInput(),
            emptySpace: emptySpace,
            placeholders: placeholders,
            desktopScope: DesktopScope(currentDesktopID: { desktop.id }, displaySource: DisplaySpaceSource(
                connectedDisplays: { desktop.displays }, screensHaveSeparateSpaces: { true },
                currentSpace: { desktop.displaySpaces[$0] }, readerSymbol: "SLSManagedDisplayGetCurrentSpace")),
            focusGate: gate,
            ribbonMotion: RibbonMotion(frameDriver: motionDriver ?? frameDriver),
            pointer: pointer.tracker,
            layoutStore: layoutStore,
            preferences: preferences.defaults
        )
        model.displayArrangementProvider = { .testBuiltIn }
        self.windows = windows
        self.overlays = overlays
        postedEvents = { posted }
    }

    /// Waits for queued changes, motion, and refreshes to finish.
    func settle(timeout: Duration = .seconds(3)) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var quietSince: ContinuousClock.Instant?
        while ContinuousClock.now < deadline {
            let busy = model.changes.isProcessing || model.ribbonMotion.isRunning || model.automaticResumeTask != nil
                || model.refreshScanningGeneration != nil
            if busy {
                quietSince = nil
            } else if let quietSince, quietSince.duration(to: .now) > .milliseconds(150) {
                return
            } else if quietSince == nil {
                quietSince = .now
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func events(_ name: String) -> [[String: Any]] {
        model.diagnostics.flush()
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  object["event"] as? String == name else { return nil }
            return object
        }
    }

    func cleanUp() {
        model.pause()
        model.diagnostics.flush()
        try? FileManager.default.removeItem(at: logURL)
        preferences.remove()
    }
}
