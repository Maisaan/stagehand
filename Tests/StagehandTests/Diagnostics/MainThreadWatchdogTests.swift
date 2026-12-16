import CoreFoundation
import Foundation
import StagehandTestSupport
import Testing
@testable import Stagehand
@testable import StagehandPlatform

@MainActor
@Suite(.serialized)
struct MainThreadWatchdogTests {
    @Test func mainThreadActivityNamesTheOutermostAndInnermostCall() {
        MainThreadActivity.setEnabled(true)
        defer { MainThreadActivity.setEnabled(false) }
        #expect(MainThreadActivity.current == nil)
        MainThreadActivity.during("axCallback AXMoved pid=644") {
            #expect(MainThreadActivity.current == "axCallback AXMoved pid=644")
            MainThreadActivity.during("observe AXMoved pid=644") {}
            MainThreadActivity.during("read AXPosition,AXSize pid=644") {
                #expect(MainThreadActivity.current == "axCallback AXMoved pid=644 > read AXPosition,AXSize pid=644")
            }
        }
        #expect(MainThreadActivity.current == nil)
    }

    @Test func mainThreadActivityKeepsTheCallerOfTheInnermostCall() {
        MainThreadActivity.setEnabled(true)
        defer { MainThreadActivity.setEnabled(false) }
        MainThreadActivity.during("layout frame write") {
            MainThreadActivity.during("frame write readback") {
                MainThreadActivity.during("read AXPosition,AXSize pid=644") {
                    #expect(MainThreadActivity.current
                        == "layout frame write > frame write readback > read AXPosition,AXSize pid=644")
                    MainThreadActivity.during("deeper") {
                        #expect(MainThreadActivity.current == "layout frame write > read AXPosition,AXSize pid=644 > deeper")
                    }
                }
            }
        }
    }

    @Test func mainThreadActivityBuildsNoLabelWhileDisabled() {
        MainThreadActivity.setEnabled(false)
        var built = false
        let result = MainThreadActivity.during({ built = true; return "unused" }()) { 7 }
        #expect(result == 7)
        #expect(!built)
    }

    @Test func stallSummaryListsTheMostSampledLabelsFirst() {
        #expect(MainThreadWatchdog.summary([:]) == "none")
        #expect(MainThreadWatchdog.summary(["unlabeled": 1, "observe AXWindowCreated pid=1": 9, "windowList": 1, "b": 1])
            == "observe AXWindowCreated pid=1 x9, b x1, unlabeled x1")
    }

    @Test func mainThreadActivityCountsCallsToOtherApps() {
        MainThreadActivity.setEnabled(true)
        defer { MainThreadActivity.setEnabled(false) }
        _ = MainThreadActivity.takeAppCallCount()
        MainThreadActivity.during("read AXPosition,AXSize pid=1") {}
        MainThreadActivity.during("write position pid=1") {}
        MainThreadActivity.during("hudWindow setFrame") {}
        #expect(MainThreadActivity.takeAppCallCount() == 2)
        #expect(MainThreadActivity.takeAppCallCount() == 0)
    }

    @Test func watchdogParksWhileIdleAndWakesToReportAStall() async {
        var reported: [(waited: Int, activity: String)] = []
        let watchdog = MainThreadWatchdog(idleParkDelay: 0.05, observesMainRunLoop: false) { waited, activity, _ in
            reported.append((waited, activity))
        }
        defer { watchdog.setEnabled(false) }

        await waitUntil { watchdog.isParked }
        #expect(watchdog.pingCount == 0)

        watchdog.setEnabled(true)
        watchdog.noteRunLoopActivity(.beforeWaiting)
        await waitUntil { watchdog.isParked }
        let pingsWhileParked = watchdog.pingCount
        try? await Task.sleep(for: .milliseconds(120))
        #expect(watchdog.isParked)
        #expect(watchdog.pingCount == pingsWhileParked)

        watchdog.noteRunLoopActivity(.afterWaiting)
        MainThreadActivity.during("watchdog test block") {
            Thread.sleep(forTimeInterval: 0.09)
        }
        await waitUntil { !reported.isEmpty }
        #expect(reported.first?.waited ?? 0 >= MainThreadWatchdog.thresholdMilliseconds)
        #expect(reported.first?.activity.contains("watchdog test block") == true)
    }
}
