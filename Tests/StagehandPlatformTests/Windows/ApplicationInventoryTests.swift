import Testing
@testable import StagehandPlatform

@Test func inventoryPollBacksOffWhileUnchanged() {
    let base = WindowTuning.applicationInventoryPollSeconds
    let maximum = WindowTuning.applicationInventoryMaxPollSeconds
    #expect(WindowSystem.inventoryPollSeconds(unchangedPolls: 0) == base)
    #expect(WindowSystem.inventoryPollSeconds(unchangedPolls: 1) == base * 2)
    #expect(WindowSystem.inventoryPollSeconds(unchangedPolls: 2) == min(base * 4, maximum))
    #expect(WindowSystem.inventoryPollSeconds(unchangedPolls: 20) == maximum)
    #expect(WindowSystem.inventoryPollSeconds(unchangedPolls: -1) == base)
}
