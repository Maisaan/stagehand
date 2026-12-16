import CoreGraphics
import StagehandCore
import StagehandPlatform

struct SharedEdgeSlide: Equatable {
    var from: [String: CGRect]
    var to: [String: CGRect]
    var snappedWindowIDs: Set<String>
}

func isBeyondSharedEdge(_ frame: CGRect, displayFrame: CGRect, sharedEdges: Set<WindowParkingSide>) -> Bool {
    (sharedEdges.contains(.left) && frame.minX < displayFrame.minX)
        || (sharedEdges.contains(.right) && frame.maxX > displayFrame.maxX)
}

/// A window resting across an edge shared with another display would draw there,
/// so it counts as hidden and parks. The focused window always shows.
func restingOffSharedEdges(_ placements: [WindowPlacement], displayFrame: CGRect,
                           sharedEdges: Set<WindowParkingSide>) -> [WindowPlacement] {
    guard !sharedEdges.isEmpty else { return placements }
    return placements.map { placement in
        guard placement.isVisible, !placement.isFocused,
              isBeyondSharedEdge(placement.frame, displayFrame: displayFrame, sharedEdges: sharedEdges) else {
            return placement
        }
        return WindowPlacement(windowID: placement.windowID, frame: placement.frame, isVisible: false, isFocused: false)
    }
}

/// A window sliding across an edge shared with another display would show there mid-slide.
func sharedEdgeSafeSlide(from: [String: CGRect], to: [String: CGRect], displayFrame: CGRect,
                         sharedEdges: Set<WindowParkingSide>) -> SharedEdgeSlide {
    var slide = SharedEdgeSlide(from: from, to: to, snappedWindowIDs: [])
    guard !sharedEdges.isEmpty else { return slide }
    func beyondSharedEdge(_ frame: CGRect) -> Bool {
        isBeyondSharedEdge(frame, displayFrame: displayFrame, sharedEdges: sharedEdges)
    }
    for (windowID, target) in to {
        guard let start = from[windowID] else { continue }
        if beyondSharedEdge(target) {
            guard start != target else { continue }
            slide.to[windowID] = start
        } else if beyondSharedEdge(start) {
            slide.from[windowID] = target
        } else {
            continue
        }
        slide.snappedWindowIDs.insert(windowID)
    }
    return slide
}
