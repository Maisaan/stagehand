import ApplicationServices
import Foundation
import Testing
@testable import StagehandPlatform

@MainActor
final class FocusDriverFixture: WindowFocusDriving {
    let targetPID: Int32
    var elapsedMilliseconds = 0
    var observationMilliseconds: [Int] = []
    var cancelOnObservation = false
    var targetUnresponsive = false
    var targetNotAnswering = false
    var targetUnavailable = false
    var unavailableDuringPrepare = false
    var unavailableAfterObservations: Int?
    var resyncBehavior: ((WindowFocusReport.Observation) -> WindowFocusResync)?
    private(set) var requestTimes: [Int] = []
    private(set) var resyncTimes: [Int] = []
    var readings: [WindowFocusReport.Observation]
    private var readingIndex = 0
    private(set) var preparations = 0
    private(set) var requests: [Int] = []

    init(targetPID: Int32 = 123, readings: [WindowFocusReport.Observation]) {
        self.targetPID = targetPID
        self.readings = readings
    }

    func prepare() -> [WindowFocusReport.Operation] {
        preparations += 1
        if unavailableDuringPrepare { targetUnavailable = true }
        return [.init("activate", accepted: true)]
    }

    func requestFocus(attempt: Int) -> [WindowFocusReport.Operation] {
        requests.append(attempt)
        requestTimes.append(elapsedMilliseconds)
        return [.init("setFocused", accessibilityStatus: AXError.cannotComplete.rawValue)]
    }

    func observe() -> WindowFocusReport.Observation {
        if cancelOnObservation { withUnsafeCurrentTask { $0?.cancel() } }
        if readingIndex < observationMilliseconds.count {
            elapsedMilliseconds += observationMilliseconds[readingIndex]
        }
        let observation = readings[min(readingIndex, readings.count - 1)]
        readingIndex += 1
        if let unavailableAfterObservations, readingIndex >= unavailableAfterObservations {
            targetUnavailable = true
        }
        return observation
    }

    func resyncStuckActivation(lastObservation: WindowFocusReport.Observation) async -> WindowFocusResync {
        resyncTimes.append(elapsedMilliseconds)
        return resyncBehavior?(lastObservation) ?? WindowFocusResync(resynced: false, operations: [])
    }

    func wait(milliseconds: Int) async throws {
        elapsedMilliseconds += milliseconds
    }
}

func focusReading(active: Bool, matches: Bool) -> WindowFocusReport.Observation {
    WindowFocusReport.Observation(
        frontmostPID: active ? 123 : 456,
        focusedApplicationPID: active ? 123 : 456,
        focusedApplicationStatus: AXError.success.rawValue,
        focusedWindowStatus: AXError.success.rawValue,
        directFocusedWindowStatus: AXError.success.rawValue,
        directTargetWindowMatches: false,
        targetApplicationActive: active,
        targetWindowMatches: matches
    )
}

func missingGlobalReading(
    frontmostPID: Int32 = 123,
    active: Bool = true,
    directMatches: Bool = true,
    directStatus: Int32 = AXError.success.rawValue,
    globalStatus: Int32 = AXError.noValue.rawValue
) -> WindowFocusReport.Observation {
    WindowFocusReport.Observation(
        frontmostPID: frontmostPID,
        focusedApplicationPID: nil,
        focusedApplicationStatus: globalStatus,
        focusedWindowStatus: nil,
        directFocusedWindowStatus: directStatus,
        directTargetWindowMatches: directMatches,
        targetApplicationActive: active,
        targetWindowMatches: false
    )
}
