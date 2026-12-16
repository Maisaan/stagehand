import AppKit
import StagehandPlatform

struct RibbonPositionWriteFailure: Equatable {
    let windowID: String
    let requestedFrame: CGRect
    let actualFrame: CGRect?
}

@MainActor
func writeRibbonPositions(
    frames: [String: CGRect],
    writtenPositions: inout [String: CGPoint],
    backingScaleFactor: CGFloat,
    setPosition: (String, CGPoint) -> Bool
) {
    for (windowID, frame) in frames {
        let position = RibbonMotion.pixelAligned(frame.origin, backingScaleFactor: backingScaleFactor)
        if writtenPositions[windowID] == position { continue }
        if setPosition(windowID, position) {
            writtenPositions[windowID] = position
        } else {
            writtenPositions.removeValue(forKey: windowID)
        }
    }
}

@MainActor
func commitRibbonPositions(
    frames: [String: CGRect],
    backingScaleFactor: CGFloat,
    initialObserved: [String: CGRect]? = nil,
    setPosition: (String, CGPoint) -> Bool,
    observedFrame: (String) -> CGRect?
) -> [RibbonPositionWriteFailure] {
    frames.compactMap { windowID, frame in
        let position = RibbonMotion.pixelAligned(frame.origin, backingScaleFactor: backingScaleFactor)
        guard let before = initialObserved.map({ $0[windowID] }) ?? observedFrame(windowID) else {
            return RibbonPositionWriteFailure(windowID: windowID, requestedFrame: frame, actualFrame: nil)
        }
        if ribbonPositionMatches(before.origin, position) { return nil }
        _ = setPosition(windowID, position)
        let actual = observedFrame(windowID)
        guard actual.map({ ribbonPositionMatches($0.origin, position) }) != true else { return nil }
        return RibbonPositionWriteFailure(windowID: windowID, requestedFrame: frame, actualFrame: actual)
    }
}

private func ribbonPositionMatches(_ lhs: CGPoint, _ rhs: CGPoint, tolerance: CGFloat = 1) -> Bool {
    lhs.x.isFinite && lhs.y.isFinite && rhs.x.isFinite && rhs.y.isFinite &&
        abs(lhs.x - rhs.x) <= tolerance && abs(lhs.y - rhs.y) <= tolerance
}
