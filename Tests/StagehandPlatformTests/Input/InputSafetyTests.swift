import Testing
import StagehandCore
@testable import StagehandPlatform

@MainActor @Test func aGateMadeForTestsNeverInstallsARealKeyboardTap() {
    let gate = FocusInputGate(postEvent: { _, _ in })
    var availabilityChanges = 0
    gate.onAvailabilityChanged = { availabilityChanges += 1 }

    gate.start()

    #expect(gate.isAvailable)
    #expect(availabilityChanges == 1)
    gate.stop()
}

@Test func aHotKeyQueuedBeforeReRegistrationCannotRunAnotherBindingsAction() {
    var table = HotKeyActionTable()
    let earlierID = table.nextID()
    table.assign(.focusNext, to: earlierID)

    table.removeAll()
    let laterID = table.nextID()
    table.assign(.togglePause, to: laterID)

    #expect(laterID != earlierID)
    #expect(table.action(for: earlierID) == nil)
    #expect(table.action(for: laterID) == .togglePause)
}
