import AppKit
import Carbon
import Testing
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

/// End-to-end model behavior against in-memory windows. Each test names the
/// production failure it guards. Real Accessibility behavior still needs the
/// live checks in docs/ACCEPTANCE.md.
@MainActor
@Suite(.serialized)
struct ModelScenarioTests {
    /// A benchmark's runner checkout can differ from the binary that ran; the log names the binary.
    @Test func theSessionStartNamesTheBuildTheProcessAndTheBoot() {
        let harness = ModelHarness(windowIDs: ["a"], focused: "a")
        defer { harness.cleanUp() }
        let details = harness.events("session_started").first?["details"] as? [String: String]
        #expect(details?["pid"] == String(ProcessInfo.processInfo.processIdentifier))
        #expect(details?["bootTime"].flatMap { try? Date($0, strategy: .iso8601) } != nil)
        #expect(details?["buildVersion"] != nil)
        #expect(details?["buildNumber"] != nil)
        #expect(details?["executableModified"] != nil)
    }

    /// Holding ⌃⌥→ past the end of the ribbon (2026-11-12): the steps before the end
    /// were merged into the next one, which had no effect, so nothing laid them out and
    /// the next refresh followed system focus back to the start.
    @Test func navigationStepsMergedIntoAStepWithNoEffectAreStillLaidOut() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()

        harness.model.navigate(.focusNext)
        harness.model.navigate(.focusNext)
        harness.model.navigate(.focusNext)
        await harness.settle()

        #expect(harness.model.state.focusedWindowID == "c")
        #expect(harness.windows.focusedWindowID() == "c")
        #expect(harness.events("automatic_pause").isEmpty)
    }

    /// The scope that stops calling a timed-out app ends with each layout, so an app is
    /// only skipped within the change that saw it time out.
    @Test func everyLayoutOpensAndClosesItsTimeoutScope() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let begunBefore = harness.windows.layoutsBegun
        harness.model.navigate(.focusNext)
        await harness.settle()
        harness.model.navigate(.focusPrevious)
        await harness.settle()
        #expect(harness.windows.layoutsBegun - begunBefore >= 2)
        #expect(harness.windows.layoutDepth == 0)
    }

    @Test func aWindowOpenedBelowTheLastSpaceStartsThatSpace() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "b")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()

        harness.model.navigate(.focusPaneBelow)
        await harness.settle()
        #expect(harness.model.state.activeSpaceIndex == 1)
        #expect(harness.emptySpace.isFocused)
        #expect(harness.windows.focusedWindowID() == nil)
        #expect(harness.windows.isParked(windowID: "a") && harness.windows.isParked(windowID: "b"))

        harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
        harness.windows.setFocus("new")
        harness.windows.onWindowCreated?()
        await harness.settle()
        #expect(harness.model.state.currentSpace.windowIDs == ["new"])
        #expect(harness.model.state.focusedWindowID == "new")
        #expect(harness.events("automatic_pause").isEmpty)

        harness.model.navigate(.focusPaneAbove)
        await harness.settle()
        #expect(harness.model.state.focusedWindowID == "b")
        #expect(harness.windows.focusedWindowID() == "b")
        #expect(!harness.emptySpace.isFocused)
    }

    @Test func navigationMovesFocusAndParksTheRibbonsHiddenWindows() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()

        harness.model.navigate(.focusNext)
        await harness.settle()

        #expect(harness.model.isRunning)
        #expect(harness.model.state.focusedWindowID == "b")
        #expect(harness.windows.focusedWindowID() == "b")
        #expect(harness.events("automatic_pause").isEmpty)
    }

    /// Every frame read is a synchronous round trip to an app, on the main thread.
    /// A slide starts from the frames Stagehand wrote or scanned and reads a frame
    /// back only once, after activation, when the app may have resized its window.
    @Test func aSlideStartsFromKnownFramesWithoutReadingThem() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.windows.resetReadCounts()

        harness.model.navigate(.focusNext)
        await harness.settle()

        #expect(harness.model.state.focusedWindowID == "b")
        #expect(harness.windows.frameReads == 1)
        // The destination's app was not frontmost, so no focus read preceded
        // activation; the refresh after the switch reads focus once.
        #expect(harness.windows.focusReads == 1)
        #expect(harness.events("ribbon_animation_completed").count == 1)
        #expect(harness.events("ribbon_position_commit_failed").isEmpty)
    }

    /// The preset shortcut steps through the presets saved in settings, and a listed
    /// app's windows are parked with the wider allowance while others keep the default.
    @Test func widthPresetsAndParkedEdgeAllowanceComeFromSettings() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        let savedPresets = harness.model.widthPresets
        let savedApps = harness.model.wideParkedEdgeBundleIdentifiers
        let savedWidth = harness.model.wideParkedEdgeWidth
        defer {
            harness.model.widthPresets = savedPresets
            harness.model.wideParkedEdgeBundleIdentifiers = savedApps
            harness.model.wideParkedEdgeWidth = savedWidth
        }
        harness.model.widthPresets = [1.0, 0.4, .nan, 0.4]
        harness.model.wideParkedEdgeBundleIdentifiers = ["test.app101", "", "test.app101"]
        harness.model.wideParkedEdgeWidth = 1_000
        #expect(harness.model.widthPresets == [0.4, 1.0])
        #expect(harness.model.wideParkedEdgeBundleIdentifiers == ["test.app101"])
        #expect(harness.model.wideParkedEdgeWidth == Double(WindowTuning.maximumParkedRemnantWidth))
        harness.model.start()
        await harness.settle()
        // The harness windows open at 60% of the available width.
        #expect(harness.model.state.currentSpace.tileWidthFraction(containing: "a") == 0.6)

        harness.model.navigate(.nextWidthPreset)
        await harness.settle()
        #expect(harness.model.state.currentSpace.tileWidthFraction(containing: "a") == 1)
        // A full-width window hides both neighbors. b belongs to the listed app.
        #expect(harness.windows.parkRemnantWidths["b"] == WindowTuning.maximumParkedRemnantWidth)
        #expect(harness.windows.parkRemnantWidths["c"] == WindowTuning.parkedRemnantWidth)

        harness.model.navigate(.nextWidthPreset)
        await harness.settle()
        #expect(harness.model.state.currentSpace.tileWidthFraction(containing: "a") == 0.4)
        harness.model.navigate(.previousWidthPreset)
        await harness.settle()
        #expect(harness.model.state.currentSpace.tileWidthFraction(containing: "a") == 1)
        #expect(harness.events("automatic_pause").isEmpty)
    }

    /// Typing during a switch is held and delivered only to the verified destination.
    @Test(.enabled(if: !IsSecureEventInputEnabled(), "Secure Input is on, so the focus gate holds no transfers"))
    func bufferedTypingIsDeliveredAfterVerifiedFocus() async throws {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()

        harness.model.navigate(.focusNext)
        let keyDown = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        #expect(harness.model.focusGate.processKeyboardEvent(type: .keyDown, event: keyDown))
        await harness.settle()

        #expect(harness.model.state.focusedWindowID == "b")
        #expect(harness.postedEvents() == 1)
    }

    /// Typing captured for a switch is held for a bounded time. A destination
    /// that stays busy past that deadline drops the held keys rather than
    /// delivering them late, but the switch still finishes and Stagehand keeps
    /// running: a slow system is not a failed switch.
    @Test(.enabled(if: !IsSecureEventInputEnabled(), "Secure Input is on, so the focus gate holds no transfers"))
    func anExpiredInputTransferFinishesTheSwitchWithoutPausing() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a", transferTimeoutMilliseconds: 40)
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.windows.focusDelayMilliseconds = 300

        harness.model.navigate(.focusNext)
        await harness.settle()

        let expiry = harness.events("input_transfer_expired").first?["details"] as? [String: String]
        #expect(expiry?["token"] != nil)
        #expect(harness.events("automatic_pause").isEmpty)
        #expect(harness.events("layout_failed").isEmpty)
        #expect(harness.model.isRunning)
        #expect(harness.model.state.focusedWindowID == "b")
        #expect(harness.windows.focused == "b")
        #expect(harness.model.focusGate.isAvailable)
    }

    /// The per-display Space readings are logged at Start, so they can be compared with
    /// CGSGetActiveSpace on the built-in display before an external one is attached.
    @Test func startLogsTheNativeSpaceReadings() async {
        let harness = ModelHarness(windowIDs: ["a"], focused: "a")
        defer { harness.cleanUp() }
        let builtIn = DisplayID(rawValue: "37D8832A-0000-0000-0000-000000000001")
        harness.desktop.displays = [builtIn]
        harness.desktop.displaySpaces = [builtIn: 1]
        harness.model.start()
        await harness.settle()

        let readings = harness.events("native_space_readings")
        #expect(readings.count == 1)
        let details = readings.first?["details"] as? [String: String]
        #expect(details?["activeSpace"] == "1")
        #expect(details?["displaySpaces"] == "37D8832A=1")
        #expect(details?["tracking"] == "activeSpace")
        #expect(harness.events("native_space_reader_unavailable").isEmpty)
    }

    /// Returning from the lock screen lays out once; the border appears once
    /// instead of showing, hiding for the layout, and showing again.
    @Test func resumingShowsTheBorderOnceAfterOneLayout() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()

        harness.desktop.id = nil
        harness.model.nativeDesktopChanged()
        #expect(harness.model.isSuspended)
        let refreshesBefore = harness.events("change_queued").count
        harness.overlays.borderVisibility = []

        harness.desktop.id = 1
        harness.model.nativeDesktopChanged()
        await harness.settle()
        #expect(!harness.model.isSuspended)
        #expect(harness.events("change_queued").count == refreshesBefore + 1)
        #expect(harness.overlays.borderVisibility == [true])
    }

    /// A sheet taller than its window, such as Xcode's sign-in sheet over its
    /// Settings window, stays inside the border.
    @Test func theBorderCoversAnAttachedSheet() async throws {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.windows.sheets["a"] = CGRect(x: 40, y: 28, width: 200, height: 2_000)
        harness.model.start()
        await harness.settle()

        let border = try #require(harness.overlays.borderFrame)
        #expect(harness.overlays.borderSheet
            == CGRect(x: border.minX + 40, y: border.minY + 28, width: 200, height: 2_000))
        #expect(harness.overlays.borderSheetInfo?.avoidsOverlay == false)

        // Closing the sheet redraws at once from the last frame, without asking the app.
        harness.windows.sheets["a"] = nil
        let reads = harness.windows.frameReads
        harness.windows.onSheetChange?("a")
        #expect(harness.overlays.borderSheet == nil)
        #expect(harness.overlays.borderFrame == border)
        #expect(harness.windows.frameReads == reads)
    }
}
