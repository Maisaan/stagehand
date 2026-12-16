import AppKit
import Carbon
import Testing
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

extension ModelScenarioTests {
    @MainActor
    struct WindowJoin {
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
    }
}
