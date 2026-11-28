import AppKit
import StagehandCore
import Testing
@testable import Stagehand
@testable import StagehandPlatform

@MainActor
private final class TestRibbonFrameDriver: RibbonFrameDriving {
    private var handler: ((TimeInterval) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var displays: [CGDirectDisplayID] = []

    func start(display: CGDirectDisplayID, onFrame: @escaping (TimeInterval) -> Void) -> Bool {
        startCount += 1
        displays.append(display)
        handler = onFrame
        return true
    }

    func stop() {
        stopCount += 1
        handler = nil
    }

    func emit(at timestamp: TimeInterval) {
        handler?(timestamp)
    }
}

private let testDisplay: CGDirectDisplayID = 1
private var reduceMotionIsOff: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

@Test func externalFocusChangesDoNotAnimateTheRibbon() {
    let previous = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["a", "b"], focusedWindowID: "a")
    ])
    var destination = previous
    destination.focus(windowID: "b")

    #expect(shouldSlideRibbon(
        from: previous,
        to: destination,
        source: .observedFocus,
        hadPreview: false,
        reduceMotion: false
    ) == false)
    #expect(shouldSlideRibbon(
        from: previous,
        to: destination,
        source: .managed,
        hadPreview: false,
        reduceMotion: false
    ) == true)
}

@Test func removingAWindowAnimatesTheRemainingRibbonWithoutChangingFocus() {
    let previous = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["a", "b", "c"], focusedWindowID: "b")
    ])
    var destination = previous
    destination.reconcile(windowIDs: ["a", "b"])

    #expect(shouldSlideRibbon(
        from: previous,
        to: destination,
        source: .windowRemoval,
        hadPreview: false,
        reduceMotion: false
    ))
    #expect(!shouldSlideRibbon(
        from: previous,
        to: destination,
        source: .windowRemoval,
        hadPreview: false,
        reduceMotion: true
    ))
}

@MainActor @Test func gesturePreviewAndCommitUseTheAdjacentWindow() throws {
    let viewport = CGRect(x: 0, y: 40, width: 1_000, height: 700)
    let state = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["a", "b", "c"], focusedWindowID: "a")
    ])
    let widths = ["a": CGFloat(700), "b": 950, "c": 950]
    let base = Dictionary(uniqueKeysWithValues: WindowLayout.placements(
        for: state,
        availableFrame: viewport,
        observedWidths: widths
    ).map { ($0.windowID, $0.frame) })
    var destinationState = state
    let changed = destinationState.apply(.focusNext)
    #expect(changed)
    let destination = Dictionary(uniqueKeysWithValues: WindowLayout.placements(
        for: destinationState,
        availableFrame: viewport,
        observedWidths: widths
    ).map { ($0.windowID, $0.frame) })

    #expect(RibbonMotion.dragFrames(
        state: state,
        from: base,
        availableFrame: viewport,
        gap: 8,
        displacement: -0.25
    ) == destination)
    #expect(RibbonMotion.horizontalCompletionAction(
        state: state,
        from: base,
        availableFrame: viewport,
        gap: 8,
        displacement: -0.01,
        velocity: 0
    ) == nil)
    #expect(RibbonMotion.horizontalCompletionAction(
        state: state,
        from: base,
        availableFrame: viewport,
        gap: 8,
        displacement: -0.03,
        velocity: -0.6
    ) == .focusNext)
}

@MainActor @Test func aSwipePastTheRibbonsStartPanelCommitsOnlyWhenLinkedRibbonsCanStep() {
    let viewport = CGRect(x: 0, y: 40, width: 1_000, height: 700)
    var state = WorkspaceState(spaces: [
        SpaceState(windowIDs: ["a", "b"], focusedWindowID: "a"),
        SpaceState(windowIDs: ["c", "d"], focusedWindowID: "d")
    ])
    #expect(state.apply(.focusPrevious) && state.focusedEdge == .start)
    let base = Dictionary(uniqueKeysWithValues: WindowLayout.placements(for: state, availableFrame: viewport)
        .map { ($0.windowID, $0.frame) })
    func action(displacement: Double, linked: Bool) -> NavigationAction? {
        RibbonMotion.horizontalCompletionAction(state: state, from: base, availableFrame: viewport, gap: 8,
                                                displacement: displacement, velocity: 0, linkedRibbons: linked)
    }
    #expect(action(displacement: 0.25, linked: false) == nil)
    #expect(action(displacement: 0.25, linked: true) == .focusPrevious)
    #expect(action(displacement: 0.01, linked: true) == nil)
    #expect(RibbonMotion.dragFrames(state: state, from: base, availableFrame: viewport, gap: 8,
                                    displacement: 0.25)["a"]?.minX ?? 0 > base["a"]?.minX ?? 0)
}

@MainActor @Test func interpolationMovesPositionWithoutInventingGeometry() throws {
    let from = ["a": CGRect(x: 500, y: 10, width: 800, height: 500)]
    let to = ["a": CGRect(x: 0, y: 40, width: 900, height: 700)]
    #expect(RibbonMotion.interpolate(from: from, to: to, progress: 0) == [
        "a": CGRect(x: 500, y: 40, width: 900, height: 700)
    ])
    #expect(RibbonMotion.interpolate(from: from, to: to, progress: 1) == to)
    let middle = try #require(RibbonMotion.interpolate(
        from: from,
        to: to,
        progress: 0.5,
        curve: .linear
    )["a"])
    #expect(middle == CGRect(x: 250, y: 40, width: 900, height: 700))
}

@MainActor @Test func retargetingCancelsTheOldAnimationAndCompletesTheNewOne() {
    let driver = TestRibbonFrameDriver()
    let motion = RibbonMotion(frameDriver: driver, currentTime: { 0 })
    var events: [String] = []
    motion.animate(
        on: testDisplay,
        from: ["a": CGRect(x: 0, y: 0, width: 10, height: 10)],
        to: ["a": CGRect(x: 100, y: 0, width: 10, height: 10)],
        configuration: .init(duration: 1, curve: .linear),
        update: { _ in },
        cancellation: { events.append("cancelled") },
        completion: { events.append("old completed") }
    )
    motion.animate(
        on: testDisplay,
        from: motion.frames,
        to: ["a": CGRect(x: -100, y: 0, width: 10, height: 10)],
        configuration: .init(duration: 1, curve: .linear),
        update: { _ in },
        completion: { events.append("completed") }
    )
    driver.emit(at: 1)
    #expect(events == ["cancelled", "completed"])
    #expect(motion.frames["a"]?.minX == -100)
}

/// The model cancels motion from its frame update when a pointer interaction or
/// Desktop change interrupts it. An instant move used to drop both callbacks,
/// leaving the awaiting worker suspended and navigation stopped until a pause.
@MainActor @Test func instantMotionCancelledFromItsUpdateStillFinishes() {
    let motion = RibbonMotion(frameDriver: TestRibbonFrameDriver(), currentTime: { 0 })
    let frame = CGRect(x: 0, y: 0, width: 10, height: 10)
    for (to, duration) in [(frame.offsetBy(dx: 100, dy: 0), 0.0), (frame, 1.0)] {
        var events: [String] = []
        motion.animate(
            on: testDisplay,
            from: ["a": frame],
            to: ["a": to],
            configuration: .init(duration: duration, curve: .linear),
            update: { _ in motion.cancel() },
            cancellation: { events.append("cancelled") },
            completion: { events.append("completed") }
        )
        #expect(events == ["cancelled"])
    }
}

@MainActor @Test func gestureFramesCoalesceToOneWritePerDisplayRefresh() {
    let driver = TestRibbonFrameDriver()
    let motion = RibbonMotion(frameDriver: driver, currentTime: { 0 })
    var latest = ["a": CGRect(x: 0, y: 0, width: 10, height: 10)]
    var updates: [[String: CGRect]] = []
    motion.follow(on: testDisplay, frames: { latest }, update: { updates.append($0) })
    latest["a"]?.origin.x = 10
    latest["a"]?.origin.x = 20
    #expect(updates.isEmpty)
    driver.emit(at: 1)
    #expect(updates == [latest])
    #expect(driver.startCount == 1)
}

@MainActor @Test func animationWritesRetryButCommitTrustsObservedPosition() {
    let target = CGRect(x: 100, y: 20, width: 300, height: 200)
    var written: [String: CGPoint] = [:]
    writeRibbonPositions(
        frames: ["a": target],
        writtenPositions: &written,
        backingScaleFactor: 2,
        setPosition: { _, _ in false }
    )
    #expect(written.isEmpty)

    let acceptedDespiteSetter = commitRibbonPositions(
        frames: ["a": target],
        backingScaleFactor: 2,
        setPosition: { _, _ in false },
        observedFrame: { _ in target }
    )
    #expect(acceptedDespiteSetter.isEmpty)

    let rejectedDespiteSetter = commitRibbonPositions(
        frames: ["a": target],
        backingScaleFactor: 2,
        setPosition: { _, _ in true },
        observedFrame: { _ in target.offsetBy(dx: -20, dy: 0) }
    )
    #expect(rejectedDespiteSetter.map(\.windowID) == ["a"])

    // A closing window, or one whose app is not answering, is not written to.
    var unreadableWrites = 0
    let unreadable = commitRibbonPositions(
        frames: ["a": target],
        backingScaleFactor: 2,
        setPosition: { _, _ in
            unreadableWrites += 1
            return true
        },
        observedFrame: { _ in nil }
    )
    #expect(unreadableWrites == 0)
    #expect(unreadable == [RibbonPositionWriteFailure(windowID: "a", requestedFrame: target, actualFrame: nil)])
}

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

@MainActor @Test func verifiedFocusDoesNotExpireInputWhileRibbonMotionIsDelayed() async throws {
    var posted: [Int32] = []
    var expired = false
    let gate = FocusInputGate(transferTimeoutMilliseconds: 80, postEvent: { _, pid in posted.append(pid) })
    gate.onTransferExpired = { _ in expired = true }
    let token = gate.beginTransfer()
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    #expect(gate.processKeyboardEvent(type: .keyDown, event: key))

    let outcome = await runConcurrentNavigation(
        revealBorderFirst: true,
        translate: {
            try? await Task.sleep(for: .milliseconds(120))
            #expect(posted == [42])
            return .readyForFocus
        },
        cancelTranslation: {},
        focus: { true },
        focusConfirmed: {},
        commitInput: { gate.commitTransfer(token: token, processIdentifier: 42) },
        revealBorder: {}
    )

    #expect(outcome == .completed)
    #expect(!expired)
    #expect(posted == [42])
}

struct ConcurrentNavigationCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let revealBorderFirst: Bool
    let focusSucceeds: Bool
    let events: [String]
}

/// Navigation moves before focus is confirmed. Failed focus cancels the translation and
/// never commits input. A removal reveals its border only after the translation.
@MainActor @Test(arguments: [
    ConcurrentNavigationCase(testDescription: "navigation shows the border first", revealBorderFirst: true,
                             focusSucceeds: true,
                             events: ["border", "translateStarted", "focus", "commit", "confirmed", "translateFinished"]),
    ConcurrentNavigationCase(testDescription: "failed navigation focus", revealBorderFirst: true,
                             focusSucceeds: false,
                             events: ["border", "translateStarted", "focus", "cancel", "translateCancelled"]),
    ConcurrentNavigationCase(testDescription: "removal reveals the border afterward", revealBorderFirst: false,
                             focusSucceeds: true,
                             events: ["translateStarted", "focus", "commit", "confirmed", "translateFinished", "border"]),
    ConcurrentNavigationCase(testDescription: "failed removal focus", revealBorderFirst: false,
                             focusSucceeds: false,
                             events: ["translateStarted", "focus", "cancel", "translateCancelled"]),
])
func focusRunsDuringTranslationAndOnlyConfirmedFocusCommitsInput(_ expected: ConcurrentNavigationCase) async {
    var events: [String] = []
    var finishTranslation: CheckedContinuation<Void, Never>?
    let outcome = await runConcurrentNavigation(
        revealBorderFirst: expected.revealBorderFirst,
        translate: {
            events.append("translateStarted")
            await withCheckedContinuation { finishTranslation = $0 }
            events.append(expected.focusSucceeds ? "translateFinished" : "translateCancelled")
            return expected.focusSucceeds ? .readyForFocus : .failed
        },
        cancelTranslation: {
            events.append("cancel")
            finishTranslation?.resume()
        },
        focus: {
            events.append("focus")
            return expected.focusSucceeds
        },
        focusConfirmed: {
            events.append("confirmed")
            finishTranslation?.resume()
        },
        commitInput: { events.append("commit") },
        revealBorder: { events.append("border") }
    )

    #expect(outcome == (expected.focusSucceeds ? .completed : .failed))
    #expect(events == expected.events)
}

/// A display link stops ticking while the display sleeps. The awaiting layout
/// worker used to stay suspended until the display woke, holding the change
/// queue with it.
@MainActor @Test func aDisplayLinkThatNeverFiresCancelsTheAnimationAfterTheWatchdog() async {
    let driver = TestRibbonFrameDriver()
    let motion = RibbonMotion(frameDriver: driver, currentTime: { 0 })
    motion.watchdogGrace = .milliseconds(30)
    var stalls = 0
    motion.onStall = { stalls += 1 }

    let completed = await motion.animate(
        on: testDisplay,
        from: ["a": CGRect(x: 0, y: 0, width: 10, height: 10)],
        to: ["a": CGRect(x: 100, y: 0, width: 10, height: 10)],
        configuration: .init(duration: 0.01, curve: .linear),
        update: { _ in }
    )

    #expect(!completed)
    #expect(stalls == 1)
    #expect(!motion.isRunning)
    #expect(driver.startCount == 1)
    #expect(driver.stopCount >= 1)
}

@MainActor @Test func cancellingTheAwaitingTaskCancelsTheAnimation() async {
    let driver = TestRibbonFrameDriver()
    let motion = RibbonMotion(frameDriver: driver, currentTime: { 0 })
    let task = Task { @MainActor in
        await motion.animate(
            on: testDisplay,
            from: ["a": CGRect(x: 0, y: 0, width: 10, height: 10)],
            to: ["a": CGRect(x: 100, y: 0, width: 10, height: 10)],
            configuration: .init(duration: 1, curve: .linear),
            update: { _ in }
        )
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while !motion.isRunning, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(motion.isRunning)

    task.cancel()

    #expect(await task.value == false)
    #expect(!motion.isRunning)
}

/// Cancelling a task whose animation already finished must not cancel the
/// animation that replaced it.
@MainActor @Test func aLateTaskCancellationLeavesTheNextAnimationRunning() async {
    let driver = TestRibbonFrameDriver()
    let motion = RibbonMotion(frameDriver: driver, currentTime: { 0 })
    let first = Task { @MainActor in
        await motion.animate(
            on: testDisplay,
            from: ["a": CGRect(x: 0, y: 0, width: 10, height: 10)],
            to: ["a": CGRect(x: 100, y: 0, width: 10, height: 10)],
            configuration: .init(duration: 1, curve: .linear),
            update: { _ in }
        )
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while !motion.isRunning, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
    driver.emit(at: 1)
    #expect(await first.value == true)

    var secondEvents: [String] = []
    motion.animate(
        on: testDisplay,
        from: ["a": CGRect(x: 100, y: 0, width: 10, height: 10)],
        to: ["a": CGRect(x: 0, y: 0, width: 10, height: 10)],
        configuration: .init(duration: 1, curve: .linear),
        update: { _ in },
        cancellation: { secondEvents.append("cancelled") },
        completion: { secondEvents.append("completed") }
    )
    first.cancel()
    try? await Task.sleep(for: .milliseconds(50))

    #expect(motion.isAnimating)
    #expect(secondEvents.isEmpty)
    driver.emit(at: 2)
    #expect(secondEvents == ["completed"])
}

@Test func aShortMoveSettlesSoonerThanAFullOne() {
    let configuration = RibbonAnimationConfiguration(duration: 0.16, curve: .easeOut)
    #expect(configuration.duration(forTravel: 600) == 0.16)
    #expect(configuration.duration(forTravel: 1_500) == 0.16)
    #expect(abs(configuration.duration(forTravel: 150) - 0.08) < 0.000_1)
    #expect(configuration.duration(forTravel: 20) == 0.08)
    var reduced = configuration
    reduced.duration = 0
    #expect(reduced.duration(forTravel: 600) == 0)
}

@MainActor @Test func aShortMoveFinishesAtItsShorterDuration() {
    let driver = TestRibbonFrameDriver()
    let motion = RibbonMotion(frameDriver: driver, currentTime: { 0 })
    var completed = false
    motion.animate(
        on: testDisplay,
        from: ["a": CGRect(x: 0, y: 0, width: 10, height: 10)],
        to: ["a": CGRect(x: 60, y: 0, width: 10, height: 10)],
        configuration: .init(duration: 0.16, curve: .linear),
        update: { _ in },
        completion: { completed = true }
    )
    driver.emit(at: 0.079)
    #expect(!completed)
    driver.emit(at: 0.08)
    #expect(completed)
}

/// Focus is requested only after the slide, so the app bar must not wait for it.
@MainActor @Test(.enabled(if: reduceMotionIsOff))
func theAppBarShowsTheDestinationWhileTheSlideRuns() async {
    let driver = TestRibbonFrameDriver()
    let harness = ModelHarness(windowIDs: ["a", "b", "c"], focused: "a", motionDriver: driver)
    defer { harness.cleanUp() }
    harness.model.start()
    await harness.settle()
    let shownBefore = harness.overlays.navigationShown

    harness.model.navigate(.focusNext)
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !harness.model.ribbonMotion.isAnimating, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }

    #expect(harness.model.ribbonMotion.isAnimating)
    #expect(harness.overlays.navigationShown > shownBefore)
    driver.emit(at: CACurrentMediaTime() + 1)
    await harness.settle()
}

@MainActor @Test func aSwipePastTheLastWindowSlidesItOffAndCommitsToTheDesktopPanel() throws {
    let viewport = CGRect(x: 0, y: 40, width: 1_000, height: 700)
    let state = WorkspaceState(spaces: [SpaceState(windowIDs: ["a", "b"], focusedWindowID: "b")])
    let base = Dictionary(uniqueKeysWithValues: WindowLayout.placements(for: state, availableFrame: viewport)
        .map { ($0.windowID, $0.frame) })
    let dragged = RibbonMotion.dragFrames(state: state, from: base, availableFrame: viewport, gap: 8,
                                          displacement: -0.25)
    #expect(try #require(dragged["b"]).maxX <= viewport.minX)
    #expect(RibbonMotion.horizontalCompletionAction(state: state, from: base, availableFrame: viewport, gap: 8,
                                                    displacement: -0.25, velocity: 0) == .focusNext)
    #expect(shouldSlideRibbon(from: state, to: { var next = state; next.apply(.focusNext); return next }(),
                              source: .managed, hadPreview: false, reduceMotion: false))
}
