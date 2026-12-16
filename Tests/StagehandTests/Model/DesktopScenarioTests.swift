import AppKit
import Carbon
import Testing
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

extension ModelScenarioTests {
    @MainActor
    struct Desktop {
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
            #expect(await waitUntil { harness.windows.focusRequestsInFlight > 0 })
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
            #expect(await waitUntil { harness.model.displayCheckTask == nil })
            await harness.settle()
            #expect(harness.model.isRunning)
            #expect(harness.events("automatic_pause").isEmpty)
            #expect(harness.events("paused").isEmpty)
            #expect(harness.model.state.spaces[externalSpace].displayAnchor == external)

            harness.model.displayArrangementProvider = { both }
            harness.model.screenParametersChanged()
            #expect(await waitUntil { harness.model.displayCheckTask == nil })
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
            await waitUntil { !harness.model.isRunning }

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
            await waitUntil { harness.model.accessibilityGranted }
            #expect(harness.model.accessibilityGranted)
            #expect(harness.events("accessibility_granted").count == 1)
            #expect(!harness.model.isRunning)
            #expect(harness.model.warning == nil)
            harness.model.start()
            await harness.settle()
            #expect(harness.model.isRunning)
        }
    }
}
