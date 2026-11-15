import Testing
@testable import Stagehand

/// A drag session started during a press makes it a drag-and-drop until release, and
/// gesture recognition hears once that the press carries a drop, and again when it ends.
@MainActor
@Test func aDragAndDropIsReportedToGesturesUntilThePressEnds() {
    let pointer = FakePointer()
    var reports: [Bool] = []
    pointer.tracker.onCarriesDropChanged = { reports.append($0) }
    pointer.buttonDown = true
    pointer.tracker.pressBegan(inStagehand: false)
    #expect(!pointer.tracker.isDragAndDrop)
    pointer.dragChangeCount += 1
    #expect(pointer.tracker.isDragAndDrop)
    #expect(pointer.tracker.isDragAndDrop)
    #expect(reports == [true])
    pointer.tracker.pressEnded()
    #expect(!pointer.tracker.isDragAndDrop)
    #expect(reports == [true, false])
    // A title-bar drag reports nothing.
    pointer.tracker.pressBegan(inStagehand: false)
    #expect(!pointer.tracker.isDragAndDrop)
    pointer.tracker.pressEnded()
    #expect(reports == [true, false])
}

/// A press Stagehand did not see begin, or one that began in its own windows, is never
/// a drag-and-drop, so a missed event cannot make a window drag look like one.
@MainActor
@Test func anUnseenOrOwnPressIsNotADragAndDrop() {
    let pointer = FakePointer()
    pointer.buttonDown = true
    pointer.dragChangeCount += 1
    #expect(!pointer.tracker.isDragAndDrop)

    pointer.tracker.pressBegan(inStagehand: true)
    pointer.dragChangeCount += 1
    #expect(!pointer.tracker.isDragAndDrop)
}

/// A missed release: finding the button up ends the press, so the old count is not
/// compared against the next press.
@MainActor
@Test func findingTheButtonUpEndsThePress() {
    let pointer = FakePointer()
    pointer.buttonDown = true
    pointer.tracker.pressBegan(inStagehand: false)
    pointer.dragChangeCount += 1
    #expect(pointer.tracker.isDragAndDrop)

    pointer.buttonDown = false
    #expect(!pointer.tracker.isDragAndDrop)
    pointer.buttonDown = true
    #expect(!pointer.tracker.isDragAndDrop)
}

/// Whether macOS kept moving the pointer while a drag was carried: the longest gap
/// between drag events, including the one before the drop, and how far the held finger
/// moved during it.
@MainActor
@Test func aDragAndDropReportsItsLongestPointerGapAndTheHeldFingerTravel() {
    var buttonDown = true, count = 10, time = 100.0, travel = 0.0
    var reports: [[String: String]] = []
    let tracker = PointerDragTracker(buttonDown: { buttonDown }, dragChangeCount: { count },
                                     now: { time }, heldClickTravel: { travel }, dockEventsWithheld: { 7 })
    tracker.onDragAndDropEnded = { reports.append($0) }
    tracker.pressBegan(inStagehand: false)
    count += 1
    #expect(tracker.isDragAndDrop)
    for _ in 0..<3 {
        time += 0.01
        travel += 0.002
        tracker.pointerDragged()
    }
    // The pointer stops while the held finger keeps moving, until the drop.
    time += 1.5
    travel += 0.25
    tracker.pressEnded()
    buttonDown = false
    #expect(reports.count == 1)
    #expect(reports.first?["pointerDragEvents"] == "3")
    #expect(reports.first?["longestPointerGapMilliseconds"] == "1500")
    #expect(reports.first?["heldFingerTravelDuringGap"] == "250")
    #expect(reports.first?["dockControlEventsWithheld"] == "0")

    // A press that never carried a drag-and-drop reports nothing.
    tracker.pressBegan(inStagehand: false)
    tracker.pressEnded()
    #expect(reports.count == 1)
}

/// Drags Stagehand posts for a locked held click are counted apart from macOS's, so
/// the longest gap still says how long macOS itself sent nothing.
@MainActor
@Test func stagehandsOwnDragsDoNotEndAGapInMacOSDrags() {
    var count = 10, time = 100.0
    var reports: [[String: String]] = []
    let tracker = PointerDragTracker(buttonDown: { true }, dragChangeCount: { count },
                                     now: { time }, heldClickTravel: { 0 }, dockEventsWithheld: { 0 },
                                     syntheticPointerEvents: { 0 })
    tracker.onDragAndDropEnded = { reports.append($0) }
    tracker.pressBegan(inStagehand: false)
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

/// An ignored swipe's log says whether the press was seen, where it began, and whether
/// a drag session started during it.
@MainActor
@Test func dropDetectionDetailsNameWhatDecidedThePress() {
    let pointer = FakePointer()
    pointer.buttonDown = true
    #expect(pointer.tracker.dropDetectionDetails
        == ["pressSeen": "false", "pressBeganInStagehand": "false", "dragStartedDuringPress": "unknown"])

    pointer.tracker.pressBegan(inStagehand: true)
    #expect(pointer.tracker.dropDetectionDetails
        == ["pressSeen": "true", "pressBeganInStagehand": "true", "dragStartedDuringPress": "unknown"])
    pointer.tracker.pressEnded()

    pointer.tracker.pressBegan(inStagehand: false)
    #expect(pointer.tracker.dropDetectionDetails["dragStartedDuringPress"] == "false")
    pointer.dragChangeCount += 1
    #expect(pointer.tracker.dropDetectionDetails["dragStartedDuringPress"] == "true")
}
