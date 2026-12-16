import Testing
@testable import Stagehand

@MainActor
@Test func aDragAndDropIsReportedToGesturesUntilThePressEnds() {
    let pointer = FakePointer()
    var reports: [Bool] = []
    pointer.tracker.onCarriesDropChanged = { reports.append($0) }
    pointer.buttonDown = true
    pointer.tracker.pressBegan(in: .otherApp)
    #expect(!pointer.tracker.isDragAndDrop)
    pointer.dragChangeCount += 1
    #expect(pointer.tracker.isDragAndDrop)
    #expect(pointer.tracker.isDragAndDrop)
    #expect(reports == [true])
    pointer.tracker.pressEnded()
    #expect(!pointer.tracker.isDragAndDrop)
    #expect(reports == [true, false])
    pointer.tracker.pressBegan(in: .otherApp)
    #expect(!pointer.tracker.isDragAndDrop)
    pointer.tracker.pressEnded()
    #expect(reports == [true, false])
}

@MainActor
@Test func anUnseenPressOrSettingsReorderIsNotADragAndDrop() {
    let pointer = FakePointer()
    pointer.buttonDown = true
    pointer.dragChangeCount += 1
    #expect(!pointer.tracker.isDragAndDrop)

    pointer.tracker.pressBegan(in: .stagehand)
    pointer.dragChangeCount += 1
    #expect(!pointer.tracker.isDragAndDrop)
}

@MainActor
@Test func findingTheButtonUpEndsThePress() {
    let pointer = FakePointer()
    pointer.buttonDown = true
    pointer.tracker.pressBegan(in: .otherApp)
    pointer.dragChangeCount += 1
    #expect(pointer.tracker.isDragAndDrop)

    pointer.buttonDown = false
    #expect(!pointer.tracker.isDragAndDrop)
    pointer.buttonDown = true
    #expect(!pointer.tracker.isDragAndDrop)
}

@MainActor
@Test func aDragAndDropReportsItsLongestPointerGapAndTheHeldFingerTravel() {
    var buttonDown = true, count = 10, time = 100.0, travel = 0.0
    var reports: [[String: String]] = []
    let tracker = PointerDragTracker(buttonDown: { buttonDown }, dragChangeCount: { count },
                                     now: { time }, heldClickTravel: { travel }, dockEventsWithheld: { 7 })
    tracker.onDragAndDropEnded = { reports.append($0) }
    tracker.pressBegan(in: .otherApp)
    count += 1
    #expect(tracker.isDragAndDrop)
    for _ in 0..<3 {
        time += 0.01
        travel += 0.002
        tracker.pointerDragged()
    }
    time += 1.5
    travel += 0.25
    tracker.pressEnded()
    buttonDown = false
    #expect(reports.count == 1)
    #expect(reports.first?["pointerDragEvents"] == "3")
    #expect(reports.first?["longestPointerGapMilliseconds"] == "1500")
    #expect(reports.first?["heldFingerTravelDuringGap"] == "250")
    #expect(reports.first?["dockControlEventsWithheld"] == "0")

    tracker.pressBegan(in: .otherApp)
    tracker.pressEnded()
    #expect(reports.count == 1)
}

@MainActor
@Test func stagehandsOwnDragsDoNotEndAGapInMacOSDrags() {
    var count = 10, time = 100.0
    var reports: [[String: String]] = []
    let tracker = PointerDragTracker(buttonDown: { true }, dragChangeCount: { count },
                                     now: { time }, heldClickTravel: { 0 }, dockEventsWithheld: { 0 },
                                     syntheticPointerEvents: { 0 })
    tracker.onDragAndDropEnded = { reports.append($0) }
    tracker.pressBegan(in: .otherApp)
    count += 1
    #expect(tracker.isDragAndDrop)
    time += 0.01
    tracker.pointerDragged()
    for _ in 0..<50 {
        time += 0.01
        tracker.pointerDragged(synthetic: true)
    }
    tracker.pressEnded()
    #expect(reports.first?["pointerDragEvents"] == "1")
    #expect(reports.first?["syntheticDragsSeen"] == "50")
    #expect(reports.first?["longestPointerGapMilliseconds"] == "500")
}

@MainActor
@Test func dropDetectionDetailsNameWhatDecidedThePress() {
    let pointer = FakePointer()
    pointer.buttonDown = true
    #expect(pointer.tracker.dropDetectionDetails
        == ["pressSeen": "false", "pressBeganInStagehand": "false", "dragStartedDuringPress": "unknown"])

    pointer.tracker.pressBegan(in: .stagehand)
    #expect(pointer.tracker.dropDetectionDetails
        == ["pressSeen": "true", "pressBeganInStagehand": "true", "dragStartedDuringPress": "unknown"])
    pointer.tracker.pressEnded()

    pointer.tracker.pressBegan(in: .otherApp)
    #expect(pointer.tracker.dropDetectionDetails["dragStartedDuringPress"] == "false")
    pointer.dragChangeCount += 1
    #expect(pointer.tracker.dropDetectionDetails["dragStartedDuringPress"] == "true")
}
