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

    /// Quitting while away from the Desktop (2026-10-26 11:56Z, behind the lock screen)
    /// could restore no window, and nothing tried again until Start: seven windows stayed
    /// parked. The quit now restores once without retries, records how the session ended,
    /// and the paused model retries recovery when the user is back, then starts only if
    /// the session ended by quitting.
    @Test func recoveryLeftByAQuitWhileAwayIsRetriedOnReturnAndThenStarts() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer {
            harness.model.disarmRecoveryWatch()
            harness.cleanUp()
        }
        harness.model.start()
        await harness.settle()
        harness.desktop.id = nil
        harness.model.nativeDesktopChanged()
        #expect(harness.model.isSuspended)
        harness.windows.hasPendingRecovery = true
        harness.windows.pendingRecoveryWindowIDs = ["a", "b"]
        harness.model.stop(reason: "application_termination", automatic: false)
        #expect(harness.windows.stopsWhileAway == 1)
        #expect(harness.model.lastSessionEnd == "application_termination")
        #expect(harness.events("restore_deferred").count == 1)
        #expect(harness.model.recoveryWatchTask != nil)

        // Still away: nothing recovers, nothing starts.
        harness.model.startAfterRecovery = true
        harness.model.retryRecovery(trigger: "test")
        #expect(!harness.model.isRunning)

        // Back on the Desktop: recovery completes and Stagehand starts.
        harness.desktop.id = 1
        harness.windows.recoveryReachable = true
        harness.model.retryRecovery(trigger: "test")
        await harness.settle()
        #expect(harness.model.isRunning)
        #expect(harness.model.recoveryWatchTask == nil)
        #expect(harness.events("recovery_completed_start").count == 1)
        #expect(harness.model.lastSessionEnd == nil)
    }

    /// After a pause, recovery on return puts the windows back but Stagehand stays paused.
    @Test func recoveryAfterAPauseWhileAwayDoesNotStart() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer {
            harness.model.disarmRecoveryWatch()
            harness.cleanUp()
        }
        harness.model.start()
        await harness.settle()
        harness.windows.hasPendingRecovery = true
        harness.windows.pendingRecoveryWindowIDs = ["a"]
        harness.model.stop(reason: "manual", automatic: false)
        #expect(harness.model.recoveryWatchTask != nil)
        harness.windows.recoveryReachable = true
        harness.model.retryRecovery(trigger: "test")
        #expect(!harness.windows.hasPendingRecovery)
        #expect(harness.model.recoveryWatchTask == nil)
        #expect(!harness.model.isRunning)
    }

    /// A change arriving while a refresh reads windows used to cancel that read and wait
    /// out the 100 ms debounce again (a launch on 2026-10-26 lost ~110 ms and a scan).
    /// Now the read is applied and one more scan follows at once.
    @Test func aChangeDuringARefreshScanKeepsItsResultAndScansAgain() async throws {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let scansBefore = harness.windows.offMainScans
        let windows = harness.windows
        windows.duringOffMainScan = {
            _ = windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
            windows.onChange?()
            windows.duringOffMainScan = {
                #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
            }
        }
        harness.model.scheduleRefresh(immediately: true)
        let refresh = try #require(harness.model.refreshTask)
        await refresh.value
        // Applying the new window queues a layout. Its completion can replace the
        // pending rescan with the post-layout refresh, which must see the first result.
        await harness.model.waitUntilIdle()
        await harness.model.refreshTask?.value
        #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
        #expect(harness.windows.offMainScans - scansBefore == 2)
    }

    /// A new window is what an app launch waits for: it is scanned without the debounce
    /// that absorbs bursts of moves and resizes.
    @Test func aCreatedWindowIsScannedWithoutTheDebounce() async throws {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        _ = harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
        harness.windows.onWindowCreated?()
        #expect(harness.model.refreshImmediateGeneration == harness.model.refreshGeneration)
        let refresh = try #require(harness.model.refreshTask)
        await refresh.value
        #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
    }

    /// An app's observer registration or focus change right after its new window used to
    /// restart the 100 ms debounce and delay the window's scan (2026-11-21 09:45:20 local).
    @Test func aChangeRightAfterAWindowIsCreatedDoesNotDelayItsScan() async throws {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        _ = harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
        harness.windows.onWindowCreated?()
        harness.windows.onChange?()
        #expect(harness.model.refreshImmediateGeneration == harness.model.refreshGeneration)
        let refresh = try #require(harness.model.refreshTask)
        await refresh.value
        #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
    }

    /// Holding a file and switching windows to drop it: the held button was taken for a
    /// title-bar drag, so the slide stopped on its first frame and layout waited for the
    /// drop (2026-10-25T12:30:37Z, 2026-10-26T03:29:45Z). A title-bar drag still stops it.
    @Test func aSwitchDuringADragAndDropSlidesButOneDuringAWindowDragYields() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()

        harness.pointer.beginDragAndDrop()
        harness.model.navigate(.focusNext)
        await harness.settle()
        #expect(harness.model.state.focusedWindowID == "b")
        #expect(harness.events("ribbon_animation_completed").count == 1)
        #expect(harness.events("ribbon_motion_yielded_to_pointer").isEmpty)
        harness.pointer.release()

        harness.pointer.beginWindowDrag()
        harness.model.navigate(.focusNext)
        await harness.settle(timeout: .milliseconds(500))
        #expect(harness.events("ribbon_motion_yielded_to_pointer").count == 1)
        #expect(harness.events("ribbon_animation_completed").count == 1)
        harness.pointer.release()
        await harness.settle()
        #expect(harness.events("automatic_pause").isEmpty)
    }

    /// A swipe while the button holds a window would slide windows under that drag, so it
    /// is ignored, including a release the keyboard tap claims before its began arrives.
    /// The same swipe while carrying a drag-and-drop switches.
    @Test func aSwipeIsIgnoredDuringAWindowDragButSwitchesDuringADragAndDrop() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let swipe = {
            harness.model.handleGesture(.began(axis: .horizontal, displacement: -0.02, mode: .plain))
            harness.model.handleGesture(.ended(displacement: -0.2, velocity: -1.5, action: .focusNext, mode: .plain))
        }

        harness.pointer.beginWindowDrag()
        swipe()
        harness.model.finishGesture(axis: .horizontal, displacement: -0.2, velocity: -1.5,
                                    recognizerAction: .focusNext, mode: .plain)
        await harness.settle(timeout: .milliseconds(500))
        #expect(harness.model.state.focusedWindowID == "a")
        // Once at the swipe's began, once for the release the keyboard tap claimed.
        #expect(harness.events("gesture_ignored_for_pointer").count == 2)
        harness.pointer.release()
        await harness.settle()

        harness.pointer.beginDragAndDrop()
        swipe()
        await harness.settle()
        #expect(harness.model.state.focusedWindowID == "b")
        harness.pointer.release()
    }

    /// A refresh during a title-bar drag defers its layout to mouse-up. If a drag session
    /// starts later in the same press, the next refresh lays out and keeps that pending
    /// layout, but does not apply the deferral as a window drop.
    @Test func aDragAndDropKeepsAPendingLayoutButAppliesNoWindowDrop() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let order = harness.model.state.currentSpace.windowIDs

        harness.pointer.beginWindowDrag()
        harness.model.pointerInteraction = StagehandModel.PointerInteraction(
            windowID: "a", placements: [], needsLayout: true)
        harness.model.refreshWindows()
        #expect(harness.model.pointerInteraction != nil)

        harness.pointer.dragChangeCount += 1
        let refreshes = harness.events("change_completed").count
        harness.model.refreshWindows()
        await harness.settle()
        #expect(harness.model.pointerInteraction == nil)
        #expect(harness.events("change_completed").count > refreshes)
        #expect(harness.model.state.currentSpace.windowIDs == order)
        harness.pointer.release()
    }

    /// A swipe preview retried a refused first move on every display tick. For a closing
    /// window, or one whose app is not answering, each try is a main-thread round trip.
    /// A refusal that can still be read keeps its per-tick retry.
    @Test func aSwipePreviewStopsRetryingAWindowItCannotRead() async throws {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let display = try #require(harness.model.focusedDisplay)
        let base = harness.model.navigationFrames()
        let preview = { (displacement: Double) in
            _ = harness.model.gesturePreviewFrames(from: base, on: display, sharedEdges: [],
                                                   displacement: displacement)
        }
        func writes(to id: String) -> Int { harness.windows.setFrameCalls.filter { $0 == id }.count }

        harness.model.gestureBase = base
        harness.model.gesturePrepared = ["a"]
        harness.windows.refusesFrames = ["b"]
        harness.windows.unreadableFrames = ["b"]
        let startup = writes(to: "b")
        for displacement in [-0.05, -0.06, -0.07] { preview(displacement) }
        #expect(writes(to: "b") - startup == 1)

        harness.model.resetGestureTracking()
        harness.model.gestureBase = base
        harness.model.gesturePrepared = ["a"]
        harness.windows.unreadableFrames = []
        let before = writes(to: "b")
        for displacement in [-0.05, -0.06, -0.07] { preview(displacement) }
        #expect(writes(to: "b") - before == 3)
        harness.model.resetGestureTracking()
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

    /// Quitting and relaunching Stagehand while apps keep running must return
    /// windows to their spaces and order.
    @Test func relaunchRestoresTheSavedLayoutOfStillRunningWindows() async {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("stagehand-layout-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let launchDate = Date(timeIntervalSinceReferenceDate: 1_000)
        let store = WorkspaceLayoutStore(url: url, launchDate: { _ in launchDate })

        let first = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a", layoutStore: store)
        first.model.start()
        await first.settle()
        first.model.navigate(.reorderNext)
        await first.settle()
        first.model.navigate(.shareToSpace(index: 2))
        await first.settle()
        first.model.shutDown()
        let saved = first.model.state
        first.cleanUp()
        #expect(saved.spaces[0].windowIDs == ["b", "a", "c"])
        #expect(saved.spaces[2].windowIDs == ["a"])

        let second = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a", layoutStore: store)
        defer { second.cleanUp() }
        second.model.start()
        await second.settle()
        #expect(second.model.state.spaces.map(\.windowIDs) == saved.spaces.map(\.windowIDs))
        #expect(second.events("layout_restored").count == 1)

        let relaunchedApps = ModelHarness(
            windowIDs: ["a", "b", "c"], focused: "a",
            layoutStore: WorkspaceLayoutStore(url: url, launchDate: { _ in launchDate.addingTimeInterval(1) })
        )
        defer { relaunchedApps.cleanUp() }
        relaunchedApps.model.start()
        await relaunchedApps.settle()
        #expect(relaunchedApps.events("layout_restored").isEmpty)
        #expect(relaunchedApps.model.state.spaces[2].windowIDs.isEmpty)
    }

    /// 2026-10-01T01:53:56Z: a parked window was minimized without an AX
    /// notification, and navigating onto it paused Stagehand.
    @Test func navigatingOntoASilentlyMinimizedWindowDropsItInsteadOfPausing() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let order = harness.model.state.currentSpace.windowIDs
        let target = order[(order.firstIndex(of: "a")! + 1) % order.count]
        harness.windows.minimizeSilently(target)

        harness.model.navigate(.focusNext)
        await harness.settle()

        #expect(harness.model.isRunning)
        #expect(harness.events("automatic_pause").isEmpty)
        #expect(!harness.model.state.currentSpace.windowIDs.contains(target))
        #expect(harness.model.state.focusedWindowID == harness.windows.focusedWindowID())
        #expect(harness.events("window_unavailable_detected").count == 1)
        #expect(harness.overlays.warnings.isEmpty)

        // Restoring it returns the window to its membership.
        harness.windows.restoreFromDock(target)
        await harness.settle()
        #expect(harness.model.state.currentSpace.windowIDs == order)
    }

    /// Five windows, the second focused: a window reopened from the Dock or a
    /// newly opened app joins third and takes focus, instead of its old place.
    @Test(arguments: ["notification", "scanBeforeFocus", "scanAfterFocus"])
    func aWindowRestoredFromTheDockJoinsAfterTheFocusedWindow(path: String) async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c", "d", "e"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.model.navigate(.focusNext)
        await harness.settle()
        let order = harness.model.state.currentSpace.windowIDs
        let focused = order[1]
        #expect(harness.model.state.focusedWindowID == focused)
        let restored = order[4]
        harness.windows.minimize(restored)
        await harness.settle()
        #expect(harness.model.state.focusedWindowID == focused)

        harness.windows.restoreFromDock(restored, notify: path == "notification",
                                        focus: path != "scanBeforeFocus")
        await harness.settle()

        #expect(harness.model.state.currentSpace.windowIDs == [order[0], focused, restored, order[2], order[3]])
        #expect(harness.model.state.focusedWindowID == restored)
        #expect(harness.windows.focusedWindowID() == restored)
        #expect(harness.events("automatic_pause").isEmpty)
    }

    /// An app updating itself quits and relaunches. Its windows reported their
    /// destruction before the process ended, so the termination arrived with no
    /// windows left; the relaunched window then joined after the focused window
    /// instead of returning to its place.
    @Test func aRelaunchedAppReturnsToItsPlaceInTheRibbon() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let order = harness.model.state.currentSpace.windowIDs
        let updated = order[1]
        let pid = harness.windows.record(windowID: updated)!.pid
        harness.windows.terminate(pid: pid)
        await harness.settle()
        harness.windows.setFocus(order[2])
        harness.windows.onFocusedWindowChange?(order[2])
        await harness.settle()
        #expect(harness.model.state.focusedWindowID == order[2])
        #expect(harness.events("relaunch_places_remembered").count == 1)

        harness.windows.addWindow("relaunched", pid: 900, frame: CGRect(x: 80, y: 60, width: 700, height: 500),
                                  bundleIdentifier: "test.app\(pid)")
        harness.windows.setFocus("relaunched")
        harness.windows.onWindowCreated?()
        await harness.settle()

        #expect(harness.model.state.currentSpace.windowIDs == [order[0], "relaunched", order[2]])
        #expect(harness.model.state.focusedWindowID == "relaunched")
        #expect(harness.events("relaunched_window_placed").count == 1)
    }

    @Test func switchingToAnEmptySpaceHandsTheKeyboardToStagehand() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.model.navigate(.goToSpace(index: 2))
        await harness.settle()

        #expect(harness.model.state.activeSpaceIndex == 2)
        #expect(harness.model.state.currentSpace.windowIDs.isEmpty)
        #expect(harness.emptySpace.isFocused)
        #expect(harness.events("automatic_pause").isEmpty)
    }

    /// Typing must never reach a parked app, so an empty space Stagehand could not
    /// take the keyboard on still pauses, and the log says which half failed.
    @Test func aRefusedEmptySpaceActivationPausesAndSaysWhy() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.emptySpace.activationRefused = true
        harness.model.navigate(.goToSpace(index: 2))
        await harness.settle()

        let failure = harness.events("layout_failed").last?["details"] as? [String: String]
        #expect(failure?["reason"] == "empty_space_focus_failed")
        #expect(failure?["applicationActive"] == "false")
        #expect(failure?["windowKey"] == "false")
        #expect(harness.events("automatic_pause").count == 1)
    }

    /// The owner opened the app on an empty space, so it lands there instead of
    /// returning to the place its previous process left.
    @Test func aRelaunchedAppOpenedOnAnEmptySpaceStaysThere() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let updated = harness.model.state.currentSpace.windowIDs[1]
        let pid = harness.windows.record(windowID: updated)!.pid
        harness.windows.terminate(pid: pid)
        await harness.settle()
        #expect(harness.events("relaunch_places_remembered").count == 1)
        harness.model.navigate(.goToSpace(index: 1))
        await harness.settle()
        #expect(harness.model.state.currentSpace.windowIDs.isEmpty)

        harness.windows.addWindow("relaunched", pid: 900, frame: CGRect(x: 80, y: 60, width: 700, height: 500),
                                  bundleIdentifier: "test.app\(pid)")
        harness.windows.setFocus("relaunched")
        harness.windows.onWindowCreated?()
        await harness.settle()

        #expect(harness.model.state.activeSpaceIndex == 1)
        #expect(harness.model.state.currentSpace.windowIDs == ["relaunched"])
        #expect(harness.events("relaunched_window_placed").isEmpty)
        #expect(harness.events("relaunch_places_forgotten").count == 1)
    }

    @Test(arguments: [true, false])
    func aNewlyOpenedAppJoinsAfterTheFocusedWindow(focusedAtScan: Bool) async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c", "d", "e"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.model.navigate(.focusNext)
        await harness.settle()
        let order = harness.model.state.currentSpace.windowIDs

        harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
        if focusedAtScan { harness.windows.setFocus("new") }
        harness.windows.onChange?()
        await harness.settle()
        if !focusedAtScan {
            // The app activates after its window was discovered.
            harness.windows.setFocus("new")
            harness.windows.onFocusedWindowChange?("new")
            await harness.settle()
        }

        #expect(harness.model.state.currentSpace.windowIDs == [order[0], order[1], "new"] + order[2...])
        #expect(harness.model.state.focusedWindowID == "new")
        #expect(harness.windows.focusedWindowID() == "new")
    }

    /// The dangerous opposite: a live window that refuses focus must still pause
    /// and restore every window, rather than being skipped.
    @Test func aLiveWindowThatRefusesFocusStillPausesAndRestoresFrames() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        let originals = harness.windows.windows.mapValues(\.original)
        harness.model.start()
        await harness.settle()
        harness.windows.refusesFocus = ["b"]

        harness.model.navigate(.focusNext)
        // Stop at the pause; the automatic resume retries 100 ms later.
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while harness.events("automatic_pause").isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let pause = harness.events("automatic_pause").first?["details"] as? [String: String]
        #expect(pause?["reason"] == "focus_confirmation_failed")
        #expect(harness.events("window_unavailable_detected").isEmpty)
        #expect(harness.windows.windows.mapValues(\.frame) == originals)
        #expect(harness.overlays.warnings.contains { $0.contains("paused and restored") })
    }

    /// Navigating to another space parks every window of the old one. A window
    /// minimized without notification used to exhaust parking retries and pause.
    @Test func parkingASilentlyMinimizedWindowDropsItInsteadOfPausing() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.model.navigate(.moveToSpace(index: 1, follow: false))
        await harness.settle()
        let remaining = harness.model.state.currentSpace.windowIDs
        harness.windows.minimizeSilently(remaining.last!)

        harness.model.navigate(.nextSpace)
        await harness.settle()

        #expect(harness.model.isRunning)
        #expect(harness.events("automatic_pause").isEmpty)
        #expect(harness.model.state.activeSpaceIndex == 1)
        #expect(harness.model.state.focusedWindowID == "a")
    }

    @Test func closingTheFocusedWindowFocusesTheMostRecentSurvivor() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.model.navigate(.focusNext)
        await harness.settle()
        harness.model.navigate(.focusNext)
        await harness.settle()
        let closing = harness.model.state.focusedWindowID!
        let previous = harness.model.state.currentSpace.windowIDs.first { $0 != closing && $0 != "a" } ?? "a"

        harness.windows.close(closing)
        await harness.settle()

        #expect(harness.model.isRunning)
        #expect(!harness.model.state.currentSpace.windowIDs.contains(closing))
        #expect(harness.model.state.focusedWindowID == previous)
        #expect(harness.windows.focusedWindowID() == previous)
    }

    /// Background scans are discarded when windows changed during the read. The
    /// refresh must try again rather than miss a newly opened window.
    @Test func aStaleBackgroundScanIsRetriedSoNewWindowsStillJoin() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let scansBefore = harness.windows.offMainScans

        harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
        harness.windows.staleScansRemaining = 1
        harness.windows.onChange?()
        await harness.settle()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !harness.model.state.currentSpace.windowIDs.contains("new"), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(harness.windows.offMainScans - scansBefore >= 2)
        #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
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

    /// A pause during an interrupted switch resumes the layout from before it.
    @Test func pauseAndResumeRestoresTheLayoutAndOmitsClosedWindows() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.model.navigate(.shareToSpace(index: 2))
        await harness.settle()
        let layout = harness.model.state

        harness.model.pause()
        harness.windows.close("c")
        harness.model.start()
        await harness.settle()

        #expect(harness.model.state.spaces[2].windowIDs == layout.spaces[2].windowIDs.filter { $0 != "c" })
        #expect(harness.model.state.spaces[0].windowIDs == layout.spaces[0].windowIDs.filter { $0 != "c" })
    }

    /// Windows that keep changing under the background reader used to restart
    /// the 100 ms cycle forever. After a few stale reads one synchronous scan
    /// completes the refresh.
    @Test func repeatedStaleScansFallBackToASynchronousScan() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let scansBefore = harness.windows.offMainScans

        harness.windows.addWindow("new", pid: 300, frame: CGRect(x: 80, y: 60, width: 700, height: 500))
        harness.windows.staleScansRemaining = harness.model.refreshStaleScanFallback
        harness.windows.onChange?()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !harness.model.state.currentSpace.windowIDs.contains("new"), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await harness.settle()

        #expect(harness.model.state.currentSpace.windowIDs.contains("new"))
        #expect(harness.windows.offMainScans - scansBefore >= harness.model.refreshStaleScanFallback)
        #expect(harness.events("refresh_scan_fallback").count == 1)
        #expect(harness.events("refresh_starved").isEmpty)
        #expect(harness.events("automatic_pause").isEmpty)
    }

    @Test func aRefreshThatStaysBlockedLogsStarvationAndStopsPolling() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.model.refreshRetryLimit = 3
        let scansBefore = harness.windows.offMainScans

        // A gesture in progress blocks every refresh attempt.
        harness.model.gestureBase = [:]
        harness.windows.onChange?()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while harness.events("refresh_starved").isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(250))

        let starved = harness.events("refresh_starved")
        #expect(starved.count == 1)
        #expect((starved.first?["details"] as? [String: String])?["attempts"] == "3")
        #expect((starved.first?["details"] as? [String: String])?["gestureActive"] == "true")
        #expect(harness.windows.offMainScans == scansBefore)
        #expect(harness.model.isRunning)
        harness.model.gestureBase = nil
    }

    /// README: after an automatic pause Stagehand tries to resume once after
    /// 100 ms. The retry must happen exactly once and clear the warning when
    /// it succeeds.
    @Test func anAutomaticPauseResumesOnceAndClearsTheWarning() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.windows.refusesFocus = ["b"]

        harness.model.navigate(.focusNext)
        await harness.settle()

        #expect(harness.model.isRunning)
        #expect(harness.events("automatic_pause").count == 1)
        #expect(harness.events("automatic_resume_attempt").count == 1)
        #expect(harness.events("automatic_resume_succeeded").count == 1)
        #expect(harness.events("automatic_resume_failed").isEmpty)
        #expect(harness.model.warning == nil)
        #expect(harness.model.state.focusedWindowID == "a")
        #expect(harness.model.automaticResumeTask == nil)
    }

    /// If the resume fails too, Stagehand stays paused with frames restored and
    /// tells the user to press Start; it must not keep retrying.
    @Test func aSecondFailureStaysPausedWithARetryWarning() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        let originals = harness.windows.windows.mapValues(\.original)
        harness.model.start()
        await harness.settle()
        harness.windows.refusesFocus = ["a", "b"]
        harness.windows.setFocus("elsewhere")

        harness.model.navigate(.focusNext)
        await harness.settle()
        try? await Task.sleep(for: .milliseconds(300))

        #expect(!harness.model.isRunning)
        #expect(harness.events("automatic_pause").count == 2)
        #expect(harness.events("automatic_resume_attempt").count == 1)
        #expect(harness.events("automatic_resume_succeeded").isEmpty)
        #expect(harness.model.warning?.hasSuffix("Press Start to retry.") == true)
        #expect(harness.overlays.warnings.last?.hasSuffix("Press Start to retry.") == true)
        #expect(harness.windows.windows.mapValues(\.frame) == originals)

        // A manual Start resets the single-retry budget.
        harness.windows.refusesFocus = []
        harness.windows.setFocus("a")
        harness.model.start()
        await harness.settle()
        #expect(harness.model.isRunning)
        #expect(harness.model.warning == nil)
    }

    /// Pausing returns windows to their frames from before Stagehand. Resuming
    /// must lay them out at the heights chosen while Stagehand ran, as it does
    /// for widths, not at those older heights.
    @Test func resumingKeepsTheHeightChosenBeforeThePause() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        let original = harness.windows.windows["a"]!.original.height
        harness.model.navigate(.shrinkHeight)
        await harness.settle()
        let chosen = harness.windows.windows["a"]!.frame.height
        #expect(chosen < original)

        harness.model.pause()
        #expect(harness.windows.windows["a"]!.frame.height == original)
        harness.model.start()
        await harness.settle()

        #expect(harness.windows.windows["a"]!.frame.height == chosen)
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

    /// While WindowServer reports no Desktop (lock screen), the model rechecks
    /// every 500 ms. That must not continue indefinitely.
    @Test func anUnknownDesktopIsRecheckedQuicklyThenBacksOff() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()

        harness.desktop.id = nil
        harness.model.nativeDesktopChanged()
        #expect(harness.model.isSuspended)
        #expect(harness.model.desktopCheckAttempts == 1)
        #expect(harness.model.desktopCheckDelay == .milliseconds(500))

        // Drive the recheck chain without waiting on the real timers.
        for _ in 0..<StagehandModel.quickDesktopChecks {
            harness.model.nativeDesktopChanged()
        }
        #expect(harness.model.desktopCheckAttempts == StagehandModel.quickDesktopChecks + 1)
        #expect(harness.model.desktopCheckDelay == .seconds(5))
        #expect(harness.events("desktop_check_backoff").count == 1)
        #expect(harness.model.isSuspended)

        harness.desktop.id = 1
        harness.model.nativeDesktopChanged()
        await harness.settle()
        #expect(!harness.model.isSuspended)
        #expect(harness.model.desktopCheckAttempts == 0)
        #expect(harness.events("desktop_resumed").count == 1)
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

    /// With separate Spaces, CGSGetActiveSpace follows the display with keyboard focus:
    /// focus on a second display read as "away" and suspended Stagehand. Each display is
    /// now compared with its own home Desktop.
    @Test func focusOnAnotherDisplayStaysHomeAndASwitchThereSuspends() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        let builtIn = DisplayID(rawValue: "37D8832A-0000-0000-0000-000000000001")
        let external = DisplayID(rawValue: "9A1F2B3C-0000-0000-0000-000000000002")
        harness.desktop.displays = [builtIn, external]
        harness.desktop.displaySpaces = [builtIn: 1, external: 5]
        harness.model.start()
        await harness.settle()

        harness.desktop.id = 5
        harness.model.nativeDesktopChanged()
        #expect(!harness.model.isSuspended)

        harness.desktop.displaySpaces[external] = 6
        harness.model.nativeDesktopChanged()
        #expect(harness.model.isSuspended)

        // Unplugging the display that was away leaves only home Desktops.
        harness.desktop.displays = [builtIn]
        harness.desktop.id = 1
        harness.model.screenParametersChanged()
        await harness.settle()
        #expect(!harness.model.isSuspended)
        #expect(harness.events("desktop_resumed").count == 1)
        #expect(harness.events("native_space_readings").count == 2)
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

    /// Unlocking after a long lock rechecks at once and then every 50 ms for a
    /// short while, instead of waiting for the 5 s backoff check.
    @Test func unlockingRechecksTheDesktopImmediatelyAndQuickly() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()

        harness.desktop.id = nil
        for _ in 0...StagehandModel.quickDesktopChecks {
            harness.model.nativeDesktopChanged()
        }
        #expect(harness.model.desktopCheckDelay == .seconds(5))

        // WindowServer still reports the lock when the unlock notification arrives.
        harness.model.screenUnlocked()
        #expect(harness.model.isSuspended)
        #expect(harness.model.desktopCheckDelay == .milliseconds(50))

        harness.desktop.id = 1
        harness.model.nativeDesktopChanged()
        await harness.settle()
        #expect(!harness.model.isSuspended)
        #expect(harness.model.unlockDesktopChecks == 0)
        #expect(harness.events("desktop_resumed").count == 1)

        // A long lock that outlasts the unlock checks falls back to the backoff.
        harness.desktop.id = nil
        harness.model.nativeDesktopChanged()
        harness.model.screenUnlocked()
        for _ in 0..<StagehandModel.unlockDesktopCheckCount {
            harness.model.nativeDesktopChanged()
        }
        #expect(harness.model.unlockDesktopChecks == 0)
        #expect(harness.model.desktopCheckDelay == .seconds(5))
    }

    /// Sleep during a switch: the in-flight transition is dropped and rolled
    /// back without pausing, and the wake refresh lays the ribbon out again.
    @Test func sleepDuringASwitchDropsTheTransitionAndWakeLaysOutAgain() async {
        let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.start()
        await harness.settle()
        harness.windows.focusDelayMilliseconds = 400

        harness.model.navigate(.focusNext)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !harness.model.changes.isProcessing, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(50))
        harness.model.systemWillSleep()

        #expect(harness.model.isRunning)
        #expect(!harness.model.changes.isProcessing)
        #expect(!harness.model.ribbonMotion.isRunning)
        #expect(harness.model.state.focusedWindowID == "a")
        #expect(harness.model.workspaceRestoration.isInTransition == false)
        #expect(harness.events("system_will_sleep").count == 1)

        // Wake: WindowSystem reports a change, and the refresh must lay out again.
        harness.windows.focusDelayMilliseconds = 0
        harness.windows.onChange?()
        await harness.settle()
        #expect(harness.model.isRunning)
        #expect(harness.events("automatic_pause").isEmpty)
        #expect(harness.model.state.focusedWindowID == harness.windows.focusedWindowID())
        #expect(harness.events("change_completed").contains {
            ($0["details"] as? [String: String])?["operation"] == "preferences"
        })
    }

    /// Replaces 070bfa8's pause: a display that leaves hands its spaces to the built-in
    /// display at once, without pausing, and they return with it.
    @Test func unpluggingADisplayReanchorsItsSpacesWithoutPausingAndReplugReturnsThem() async throws {
        let both = DisplayArrangement.builtInBesideExternal
        let builtIn = try #require(both.builtIn).id
        let external = try #require(both.displays.first { !$0.isBuiltIn }).id
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        harness.model.displayCheckDelay = .milliseconds(60)
        harness.model.displayArrangementProvider = { both }
        harness.model.start()
        await harness.settle()
        let externalSpace = try #require(harness.model.state.shownSpaceIndex(on: external))
        #expect(harness.model.state.spaces[externalSpace].displayAnchor == external)
        harness.model.navigate(.moveToSpace(index: externalSpace, follow: false))
        await harness.settle()
        #expect(harness.model.state.spaces[externalSpace].windowIDs == ["a"])

        harness.model.displayArrangementProvider = { .testBuiltIn }
        harness.model.screenParametersChanged()
        #expect(harness.model.state.display(ofSpace: externalSpace) == builtIn)
        try? await Task.sleep(for: .milliseconds(150))
        await harness.settle()
        #expect(harness.model.isRunning)
        #expect(harness.events("automatic_pause").isEmpty)
        #expect(harness.events("paused").isEmpty)
        #expect(harness.model.state.spaces[externalSpace].displayAnchor == external)

        harness.model.displayArrangementProvider = { both }
        harness.model.screenParametersChanged()
        try? await Task.sleep(for: .milliseconds(150))
        await harness.settle()
        #expect(harness.model.isRunning)
        #expect(harness.model.state.display(ofSpace: externalSpace) == external)
        #expect(harness.model.state.shownSpaceIndex(on: external) == externalSpace)
        #expect(harness.events("automatic_pause").isEmpty)
    }

    /// 070bfa8 reversed: with the lid closed, Stagehand starts and lays out on the external display.
    @Test func withTheLidClosedTheExternalDisplayIsManaged() async throws {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        let arrangement = DisplayArrangement.externalOnly
        harness.model.displayArrangementProvider = { arrangement }
        harness.model.start()
        await harness.settle()
        #expect(harness.model.isRunning)
        let external = try #require(arrangement.displays.first)
        #expect(harness.model.state.focusedDisplay == external.id)
        let focused = try #require(harness.windows.windows["a"]?.frame)
        #expect(external.visibleFrame.insetBy(dx: -1, dy: -1).contains(focused))
        #expect(harness.events("start_failed").isEmpty)
    }

    /// Revoking Accessibility in System Settings sends no notification. The
    /// model used to notice only when its own window became active, leaving
    /// windows parked offscreen with no way to move them back.
    @Test func revokingAccessibilityWhileRunningPausesAndRegrantingRecovers() async {
        let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
        defer { harness.cleanUp() }
        let originals = harness.windows.windows.mapValues(\.original)
        harness.model.accessibilityPollInterval = .milliseconds(20)
        harness.model.startAccessibilityMonitor()
        harness.model.start()
        await harness.settle()
        harness.model.navigate(.focusNext)
        await harness.settle()
        #expect(harness.model.isRunning)

        harness.windows.isAccessibilityTrusted = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while harness.model.isRunning, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(!harness.model.isRunning)
        #expect(!harness.model.accessibilityGranted)
        #expect(harness.windows.windows.mapValues(\.frame) == originals)
        #expect((harness.events("paused").last?["details"] as? [String: String])?["reason"] == "accessibility_revoked")
        #expect(harness.events("accessibility_revoked").count == 1)
        #expect(harness.model.warning == StagehandModel.accessibilityRevokedWarning)
        #expect(harness.overlays.warnings.last == StagehandModel.accessibilityRevokedWarning)
        #expect(harness.events("automatic_pause").isEmpty)

        // Start is refused while revoked.
        harness.model.start()
        #expect(!harness.model.isRunning)
        #expect((harness.events("start_failed").last?["details"] as? [String: String])?["reason"] == "accessibility_permission_missing")

        harness.windows.isAccessibilityTrusted = true
        while !harness.model.accessibilityGranted, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.model.accessibilityGranted)
        #expect(harness.events("accessibility_granted").count == 1)
        #expect(!harness.model.isRunning)
        #expect(harness.model.warning == nil)
        harness.model.start()
        await harness.settle()
        #expect(harness.model.isRunning)
    }
}
