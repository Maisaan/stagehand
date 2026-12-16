import AppKit
import StagehandCore
import Testing
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

@MainActor @Test func unavailableParkingDefersButReadableFailureStops() async {
    #expect(await parkWindow(windowID: "a", park: { _ in true }, observedFrame: { _ in nil }) == .parked)
    #expect(await parkWindow(windowID: "a", park: { _ in false }, observedFrame: { _ in nil }) == .deferred)
    #expect(await parkWindow(
        windowID: "a",
        park: { _ in false },
        observedFrame: { _ in CGRect(x: 0, y: 0, width: 10, height: 10) }
    ) == .failed)
}

/// A minimized window keeps a readable frame, so it used to exhaust the retries and pause.
@MainActor @Test func parkingReportsAWindowMinimizedWithoutNotification() async {
    var attempts = 0
    let outcome = await parkWindow(
        windowID: "a",
        park: { _ in
            attempts += 1
            return false
        },
        observedFrame: { _ in CGRect(x: 0, y: 0, width: 10, height: 10) },
        unavailability: { _ in .minimized }
    )

    #expect(outcome == .unavailable(.minimized))
    #expect(attempts == 1)
}

@MainActor @Test func transientParkingFailureDoesNotPauseNavigation() async {
    var attempts = 0
    let outcome = await parkWindow(
        windowID: "a",
        park: { _ in
            attempts += 1
            return attempts == 2
        },
        observedFrame: { _ in CGRect(x: 0, y: 0, width: 10, height: 10) }
    )

    #expect(outcome == .parked)
    #expect(attempts == 2)
}

@MainActor @Test func parkingRetryStopsWhenTheSessionEnds() async {
    var attempts = 0
    let outcome = await parkWindow(
        windowID: "a",
        park: { _ in
            attempts += 1
            return false
        },
        observedFrame: { _ in CGRect(x: 0, y: 0, width: 10, height: 10) },
        canRetry: { attempts == 0 }
    )

    #expect(outcome == .deferred)
    #expect(attempts == 1)
}
