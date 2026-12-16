import AppKit
import Carbon
import os
import StagehandCore
import Testing
@testable import StagehandPlatform
import StagehandTestSupport

@MainActor @Test func focusGateUsesUpdatedAndDisabledShortcuts() throws {
    let gate = FocusInputGate(postEvent: { _, _ in })
    var bindings = ShortcutBinding.defaults
    let index = try #require(bindings.firstIndex { $0.id == "focusNext" })
    bindings[index].key = UInt32(kVK_ANSI_K)
    bindings[index].modifiers = UInt32(controlKey)
    bindings[index].keyLabel = "K"
    gate.setShortcutBindings(bindings)
    var actions: [NavigationAction] = []
    gate.onNavigationAction = { actions.append($0) }
    let event = try #require(CGEvent(
        keyboardEventSource: nil,
        virtualKey: CGKeyCode(kVK_ANSI_K),
        keyDown: true
    ))
    event.flags = [.maskControl]
    #expect(gate.processKeyboardEvent(type: .keyDown, event: event))
    #expect(actions == [.focusNext])
    bindings[index].isEnabled = false
    gate.setShortcutBindings(bindings)
    #expect(!gate.processKeyboardEvent(type: .keyDown, event: event))
}

@MainActor @Test func gateReplaysEachKeyPairToItsTransferDestination() throws {
    var posted: [(event: CGEvent, pid: Int32)] = []
    let gate = FocusInputGate(postEvent: { posted.append(($0, $1)) })
    let first = gate.beginTransfer()
    let aDown = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    #expect(gate.processKeyboardEvent(type: .keyDown, event: aDown))
    let second = gate.beginTransfer()
    let bDown = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 11, keyDown: true))
    #expect(gate.processKeyboardEvent(type: .keyDown, event: bDown))
    let aUp = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false))
    #expect(gate.processKeyboardEvent(type: .keyUp, event: aUp))
    gate.commitTransfer(token: first, processIdentifier: 100)
    gate.commitTransfer(token: second, processIdentifier: 200)
    let bUp = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 11, keyDown: false))
    #expect(gate.processKeyboardEvent(type: .keyUp, event: bUp))
    #expect(posted.map(\.pid) == [100, 100, 200, 200])
}

@MainActor @Test func overflowedInputNeverReplaysToAnUnverifiedProcess() throws {
    var posted = 0
    var discarded: [Int] = []
    var expired: [UInt64] = []
    let gate = FocusInputGate(postEvent: { _, _ in posted += 1 })
    gate.onInputDiscarded = { discarded.append($0) }
    gate.onTransferExpired = { expired.append($0) }
    let token = gate.beginTransfer()
    let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    let up = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false))
    for index in 0 ..< FocusInputGate.maximumBufferedEvents {
        #expect(gate.processKeyboardEvent(type: index.isMultiple(of: 2) ? .keyDown : .keyUp,
                                          event: index.isMultiple(of: 2) ? down : up))
    }
    #expect(gate.pendingEventCount == FocusInputGate.maximumBufferedEvents)
    #expect(gate.processKeyboardEvent(type: .keyDown, event: down))
    // The held events and the one that did not fit are reported once, as a single count.
    #expect(discarded == [FocusInputGate.maximumBufferedEvents + 1])
    #expect(expired == [token])
    #expect(gate.pendingEventCount == 0)
    gate.commitTransfer(token: token, processIdentifier: 100)
    #expect(posted == 0)
}

@MainActor @Test func heldKeyRepeatsAreCoalescedInsteadOfFillingTheBuffer() throws {
    var posted = 0
    var discarded = 0
    let gate = FocusInputGate(postEvent: { _, _ in posted += 1 })
    gate.onInputDiscarded = { discarded += $0 }
    let token = gate.beginTransfer()
    let first = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    #expect(gate.processKeyboardEvent(type: .keyDown, event: first))
    let repeated = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    for _ in 0 ..< FocusInputGate.maximumBufferedEvents + 1 {
        #expect(gate.processKeyboardEvent(type: .keyDown, event: repeated))
    }
    let up = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false))
    #expect(gate.processKeyboardEvent(type: .keyUp, event: up))
    #expect(gate.pendingEventCount == 2)
    gate.commitTransfer(token: token, processIdentifier: 100)
    #expect(posted == 2)
    #expect(discarded == 0)
}

@MainActor @Test func secureInputDuringATransferDropsHeldTypingInsteadOfReorderingIt() async throws {
    let secureInput = OSAllocatedUnfairLock(initialState: false)
    var posted = 0
    var discarded: [Int] = []
    let gate = FocusInputGate(installsEventTap: false, secureInputEnabled: { secureInput.withLock { $0 } },
                              postEvent: { _, _ in posted += 1 })
    gate.start()
    defer { gate.stop() }
    gate.onInputDiscarded = { discarded.append($0) }
    let token = gate.beginTransfer()
    let aDown = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    #expect(gate.receiveFromTap(type: .keyDown, event: aDown))
    secureInput.withLock { $0 = true }
    let bDown = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 11, keyDown: true))
    #expect(!gate.receiveFromTap(type: .keyDown, event: bDown))
    #expect(gate.pendingEventCount == 0)
    #expect(await waitUntil { !discarded.isEmpty })
    #expect(discarded == [1])
    // The held key's release is no longer routed anywhere: it reaches the focused window itself.
    let aUp = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false))
    #expect(!gate.receiveFromTap(type: .keyUp, event: aUp))
    gate.commitTransfer(token: token, processIdentifier: 100)
    #expect(posted == 0)
}

@MainActor @Test func heldNavigationChordsRepeatFocusStepsButNotSpaceSteps() throws {
    let gate = FocusInputGate(postEvent: { _, _ in })
    var actions: [NavigationAction] = []
    gate.onNavigationAction = { actions.append($0) }
    func chord(_ key: Int, repeated: Bool) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true))
        event.flags = [.maskControl, .maskAlternate]
        if repeated { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return event
    }
    #expect(gate.processKeyboardEvent(type: .keyDown, event: try chord(kVK_DownArrow, repeated: false)))
    for _ in 0 ..< 3 {
        #expect(gate.processKeyboardEvent(type: .keyDown, event: try chord(kVK_DownArrow, repeated: true)))
    }
    let downUp = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_DownArrow), keyDown: false))
    #expect(gate.processKeyboardEvent(type: .keyUp, event: downUp))
    #expect(actions == [.focusPaneBelow])
    #expect(gate.processKeyboardEvent(type: .keyDown, event: try chord(kVK_RightArrow, repeated: false)))
    #expect(gate.processKeyboardEvent(type: .keyDown, event: try chord(kVK_RightArrow, repeated: true)))
    #expect(actions == [.focusPaneBelow, .focusNext, .focusNext])
}

@MainActor @Test func heldWindowMoveChordsRunOncePerPress() throws {
    let gate = FocusInputGate(postEvent: { _, _ in })
    defer { gate.cancelAll() }
    var actions: [NavigationAction] = []
    gate.onNavigationAction = { actions.append($0) }
    func chord(_ key: Int, repeated: Bool) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true))
        event.flags = [.maskControl, .maskAlternate, .maskCommand]
        if repeated { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return event
    }
    #expect(gate.processKeyboardEvent(type: .keyDown, event: try chord(kVK_RightArrow, repeated: false)))
    #expect(gate.processKeyboardEvent(type: .keyDown, event: try chord(kVK_RightArrow, repeated: true)))
    #expect(actions == [.moveWindowRightInTile])
    #expect(gate.processKeyboardEvent(type: .keyDown, event: try chord(kVK_DownArrow, repeated: false)))
    #expect(gate.processKeyboardEvent(type: .keyDown, event: try chord(kVK_DownArrow, repeated: true)))
    #expect(actions == [.moveWindowRightInTile, .moveWindowDownInTile])
}

@MainActor @Test func transfersWithoutTypingAreCappedOldestFirst() throws {
    var posted = 0
    let gate = FocusInputGate(postEvent: { _, _ in posted += 1 })
    defer { gate.cancelAll() }
    let typed = gate.beginTransfer()
    let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    #expect(gate.processKeyboardEvent(type: .keyDown, event: down))
    let oldestEmpty = gate.beginTransfer()
    for _ in 0 ..< FocusInputGate.maximumActiveTransfers { _ = gate.beginTransfer() }
    // The oldest empty transfer was dropped; the one that owns typing was kept.
    #expect(!gate.cancelTransferIfEmpty(token: oldestEmpty))
    #expect(!gate.cancelTransferIfEmpty(token: typed))
    gate.commitTransfer(token: typed, processIdentifier: 100)
    #expect(posted == 1)
}

/// The tap thread holds typing that follows a trackpad release whose delivery is still
/// queued, then the release's navigation adopts that transfer on the main actor.
@MainActor @Test func typingAfterAPendingTrackpadReleaseFollowsItsNavigation() async throws {
    var posted: [Int32] = []
    let gate = FocusInputGate(installsEventTap: false, frontmostProcessIdentifier: { 77 },
                              postEvent: { _, pid in posted.append(pid) })
    gate.start()
    defer { gate.stop() }
    gate.setPendingGestureCompletionCheck { true }
    var adopted: UInt64?
    gate.onBeforeKeyboardEvent = { adopted = gate.beginTransfer() }
    let consumed = await Task.detached {
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        return gate.receiveFromTap(type: .keyDown, event: down)
    }.value
    #expect(consumed)
    #expect(await waitUntil { adopted != nil })
    #expect(gate.pendingEventCount == 1)
    gate.commitTransfer(token: try #require(adopted), processIdentifier: 99)
    #expect(posted == [99])

    // Without a navigation, the typing belongs to the window that was focused when it was typed.
    gate.onBeforeKeyboardEvent = nil
    let consumedAgain = await Task.detached {
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 11, keyDown: true)!
        return gate.receiveFromTap(type: .keyDown, event: down)
    }.value
    #expect(consumedAgain)
    #expect(await waitUntil { posted.count == 2 })
    #expect(posted == [99, 77])
    let releaseConsumed = await Task.detached {
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 11, keyDown: false)!
        return gate.receiveFromTap(type: .keyUp, event: up)
    }.value
    #expect(releaseConsumed)
    #expect(await waitUntil { posted.count == 3 })
    #expect(posted == [99, 77, 77])
    #expect(gate.pendingEventCount == 0)
}

@MainActor @Test func carbonSkipsNavigationChordsWhileTheTapConsumesThem() {
    #expect(!InputController.shouldDispatchHotKey(.focusNext, tapHandlesNavigation: true))
    #expect(!InputController.shouldDispatchHotKey(.goToSpace(index: 2), tapHandlesNavigation: true))
    #expect(InputController.shouldDispatchHotKey(.focusNext, tapHandlesNavigation: false))
    // The tap passes these through on purpose, so Carbon is their only dispatcher.
    #expect(InputController.shouldDispatchHotKey(.showSettings, tapHandlesNavigation: true))
    #expect(InputController.shouldDispatchHotKey(.togglePause, tapHandlesNavigation: true))
}

/// A chord consumed on the tap thread reserves its transfer under the lock, so typing that
/// follows while main is still busy is held for that navigation.
@MainActor @Test func typingRightAfterAShortcutIsHeldForItsNavigationWhileMainIsBusy() async throws {
    var posted: [Int32] = []
    let gate = FocusInputGate(installsEventTap: false, frontmostProcessIdentifier: { 77 },
                              postEvent: { _, pid in posted.append(pid) })
    gate.start()
    defer { gate.stop() }
    var adopted: UInt64?
    gate.onNavigationAction = { _ in adopted = gate.beginTransfer() }
    // Both events reach the tap before any main-queue hop runs.
    let consumed = await Task.detached { () -> [Bool] in
        let chord = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightArrow), keyDown: true)!
        chord.flags = [.maskControl, .maskAlternate]
        let typing = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        return [gate.receiveFromTap(type: .keyDown, event: chord), gate.receiveFromTap(type: .keyDown, event: typing)]
    }.value
    #expect(consumed == [true, true])
    #expect(await waitUntil { adopted != nil })
    #expect(gate.pendingEventCount == 1)
    gate.commitTransfer(token: try #require(adopted), processIdentifier: 99)
    #expect(posted == [99])
}

@MainActor @Test func typingAfterAShortcutJoinsThatChordNotAnEarlierTransfer() async throws {
    var posted: [Int32] = []
    let gate = FocusInputGate(installsEventTap: false, postEvent: { _, pid in posted.append(pid) })
    gate.start()
    defer { gate.stop() }
    let earlier = gate.beginTransfer()
    var adopted: UInt64?
    gate.onNavigationAction = { _ in adopted = gate.beginTransfer() }
    _ = await Task.detached { () -> [Bool] in
        let chord = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightArrow), keyDown: true)!
        chord.flags = [.maskControl, .maskAlternate]
        let typing = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        return [gate.receiveFromTap(type: .keyDown, event: chord), gate.receiveFromTap(type: .keyDown, event: typing)]
    }.value
    #expect(await waitUntil { adopted != nil })
    gate.commitTransfer(token: earlier, processIdentifier: 11)
    #expect(posted.isEmpty)
    gate.commitTransfer(token: try #require(adopted), processIdentifier: 22)
    #expect(posted == [22])
}

@MainActor @Test func unclaimedShortcutReservationReturnsTypingToTheFocusedProcess() async throws {
    var posted: [Int32] = []
    let gate = FocusInputGate(installsEventTap: false, frontmostProcessIdentifier: { 77 },
                              postEvent: { _, pid in posted.append(pid) })
    gate.start()
    defer { gate.stop() }
    gate.onNavigationAction = { _ in }
    _ = await Task.detached { () -> [Bool] in
        let chord = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightArrow), keyDown: true)!
        chord.flags = [.maskControl, .maskAlternate]
        let typing = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        return [gate.receiveFromTap(type: .keyDown, event: chord), gate.receiveFromTap(type: .keyDown, event: typing)]
    }.value
    #expect(await waitUntil { posted == [77] })
    #expect(gate.pendingEventCount == 0)
}

/// A key that reaches the tap while a committed transfer is still being replayed goes to
/// the same process through the main queue, after the replay, instead of passing through.
@MainActor @Test func typingDuringReplayFollowsTheReplayInOrder() async throws {
    final class Sink: @unchecked Sendable {
        var gate: FocusInputGate?
        var posted: [(key: Int64, pid: Int32)] = []
        var consumedDuringReplay: Bool?
    }
    let sink = Sink()
    let gate = FocusInputGate(installsEventTap: false, postEvent: { event, pid in
        sink.posted.append((event.getIntegerValueField(.keyboardEventKeycode), pid))
        // The tap thread lands a fresh key in the middle of the replay loop.
        if sink.posted.count == 1, let gate = sink.gate {
            let fresh = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true)!
            sink.consumedDuringReplay = gate.receiveFromTap(type: .keyDown, event: fresh)
        }
    })
    sink.gate = gate
    gate.start()
    defer { gate.stop() }
    let token = gate.beginTransfer()
    for key in [0, 1] as [CGKeyCode] {
        let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
        #expect(gate.processKeyboardEvent(type: .keyDown, event: down))
    }
    gate.commitTransfer(token: token, processIdentifier: 55)
    #expect(sink.consumedDuringReplay == true)
    #expect(await waitUntil { sink.posted.count == 3 })
    #expect(sink.posted.map(\.key) == [0, 1, 9])
    #expect(sink.posted.map(\.pid) == [55, 55, 55])
    // Its release follows the same route; a key pressed after the replay passes through.
    let freshUp = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false))
    #expect(gate.processKeyboardEvent(type: .keyUp, event: freshUp))
    let later = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 10, keyDown: true))
    #expect(!gate.processKeyboardEvent(type: .keyDown, event: later))
    #expect(sink.posted.map(\.key) == [0, 1, 9, 9])
}
