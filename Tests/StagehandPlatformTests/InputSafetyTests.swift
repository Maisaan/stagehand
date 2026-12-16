import Testing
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
