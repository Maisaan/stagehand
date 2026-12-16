import CoreGraphics
import StagehandCore
import StagehandPlatform

func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
    hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
}

/// The tile index a dropped window lands at: the number of other tiles whose
/// center is left of the window's center. `placements` are the ribbon before
/// the drag; they are grouped by the tiles of `space`. A placement
/// of a window `space` no longer holds counts on its own. While every tile holds
/// one window, this counts windows exactly as the drop always did.
func dropTileIndex(windowID: String, droppedMidX: CGFloat, placements: [WindowPlacement],
                   space: SpaceState) -> Int {
    var spans: [Int: (minX: CGFloat, maxX: CGFloat, midX: CGFloat, count: Int)] = [:]
    var loose = 0
    for placement in placements where placement.windowID != windowID {
        guard let tile = space.tileIndex(of: placement.windowID) else {
            if placement.frame.midX < droppedMidX { loose += 1 }
            continue
        }
        if let span = spans[tile] {
            spans[tile] = (min(span.minX, placement.frame.minX), max(span.maxX, placement.frame.maxX),
                           span.midX, span.count + 1)
        } else {
            spans[tile] = (placement.frame.minX, placement.frame.maxX, placement.frame.midX, 1)
        }
    }
    // A lone window's tile center is its own midX, taken as is so no rounding differs.
    return loose + spans.values.count { ($0.count == 1 ? $0.midX : ($0.minX + $0.maxX) / 2) < droppedMidX }
}
