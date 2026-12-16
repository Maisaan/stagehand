import Testing
@testable import StagehandPlatform

@MainActor @Test func aFallbackIDSkipsOnesAnEarlierSessionLeftInTheJournal() {
    var counter: UInt64 = 0
    let journaled = ["42:fallback:1", "42:fallback:2", "42:17"]

    let first = WindowSystem.unjournaledFallbackID(pid: 42, counter: &counter, journaledIDs: journaled)
    let second = WindowSystem.unjournaledFallbackID(pid: 42, counter: &counter, journaledIDs: journaled)

    #expect(first == "42:fallback:3")
    #expect(second == "42:fallback:4")
}
