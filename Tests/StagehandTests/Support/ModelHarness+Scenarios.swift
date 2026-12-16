import CoreGraphics
import StagehandCore
@testable import Stagehand
import StagehandTestSupport

extension ModelHarness {
    static func eventDetails(_ event: [String: Any]) -> [String: String] {
        event["details"] as? [String: String] ?? [:]
    }

    func details(of event: String) -> [[String: String]] {
        events(event).map(Self.eventDetails)
    }

    var ranWithoutPausing: Bool {
        model.isRunning && events("automatic_pause").isEmpty
    }

    func frame(of windowID: String) -> CGRect {
        windows.windows[windowID]!.frame
    }

    static func laidOut(_ members: [[String]], focus: String, width: Double = 0.25,
                        prepare: (FakeWindowSystem) -> Void = { _ in }) async -> ModelHarness {
        await laidOut(members.map { Tile(stacking: $0, widthFraction: width) }, focus: focus, prepare: prepare)
    }

    static func laidOut(_ tiles: [Tile], focus: String,
                        prepare: (FakeWindowSystem) -> Void = { _ in }) async -> ModelHarness {
        let harness = ModelHarness(windowIDs: tiles.flatMap(\.windowIDs), focused: focus)
        harness.windows.scansReportLiveFrames = true
        prepare(harness.windows)
        harness.model.start()
        await harness.settle()
        harness.model.state = WorkspaceState(spaces: [SpaceState(tiles: tiles, focusedWindowID: focus)])
        harness.model.enqueue(.refresh)
        await harness.settle()
        return harness
    }
}
