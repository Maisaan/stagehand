import CoreGraphics
import StagehandCore
import StagehandPlatform

func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
    hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
}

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
    return loose + spans.values.count { ($0.count == 1 ? $0.midX : ($0.minX + $0.maxX) / 2) < droppedMidX }
}
