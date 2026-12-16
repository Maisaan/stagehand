import CoreGraphics
import StagehandCore
import StagehandPlatform

enum PaneResize: Equatable {
    /// The resized window's side of the split it shares with the neighbor takes
    /// this part of their combined extent.
    case shares(neighborID: String, share: Double)
    /// The tile's new width, in points.
    case tileWidth(CGFloat)
}

/// On each axis, the dragged edge is the leading one only when it alone moved.
/// An edge shared with a neighbor trades extent between the two sides of the
/// split that separates them, and the neighbor's side keeps its known minimum.
/// The tile's left or right edge sets its width; its top or bottom edge changes
/// nothing, as a multi-pane tile always fills the height.
func paneResize(tile: Tile, windowID: String, previous: CGRect, observed: CGRect,
                frame: (String) -> CGRect?, minimumSize: (Tile) -> CGSize) -> [PaneResize] {
    guard tile.windowIDs.contains(windowID), usable(previous), usable(observed) else { return [] }
    var resizes: [PaneResize] = []
    for axis in [SplitAxis.horizontal, .vertical] {
        let before = span(previous, along: axis)
        let after = span(observed, along: axis)
        let growth = after.upperBound - after.lowerBound - (before.upperBound - before.lowerBound)
        guard abs(growth) > 3 else { continue }
        let leadingOnly = abs(after.lowerBound - before.lowerBound) > 3 && abs(after.upperBound - before.upperBound) <= 3
        let direction: PaneDirection = switch axis {
        case .horizontal: leadingOnly ? .left : .right
        case .vertical: leadingOnly ? .up : .down
        }
        guard let neighborID = tile.panes.neighbor(of: windowID, toward: direction) else {
            if axis == .horizontal, let extent = extent(of: tile.windowIDs, along: axis, frame: frame) {
                resizes.append(.tileWidth(extent + growth))
            }
            continue
        }
        guard let sides = tile.panes.separatingSides(windowID, neighborID),
              let ownExtent = extent(of: sides.first.windowIDs, along: axis, frame: frame),
              let neighborExtent = extent(of: sides.second.windowIDs, along: axis, frame: frame) else { continue }
        let neighborMinimum = minimumSize(Tile(panes: sides.second))
        let floor = max(1, axis == .horizontal ? neighborMinimum.width : neighborMinimum.height)
        let total = ownExtent + neighborExtent
        let resized = min(ownExtent + growth, total - floor)
        guard resized > 0 else { continue }
        resizes.append(.shares(neighborID: neighborID, share: Double(resized / total)))
    }
    return resizes
}

private func usable(_ rect: CGRect) -> Bool {
    rect.width.isFinite && rect.width > 0 && rect.height.isFinite && rect.height > 0
        && rect.minX.isFinite && rect.minY.isFinite
}

private func span(_ rect: CGRect, along axis: SplitAxis) -> ClosedRange<CGFloat> {
    axis == .horizontal ? rect.minX...rect.maxX : rect.minY...rect.maxY
}

/// How far the windows reach together along `axis`; nil if any frame is unknown.
private func extent(of windowIDs: [String], along axis: SplitAxis, frame: (String) -> CGRect?) -> CGFloat? {
    var lower = CGFloat.infinity
    var upper = -CGFloat.infinity
    for windowID in windowIDs {
        guard let rect = frame(windowID), usable(rect) else { return nil }
        let range = span(rect, along: axis)
        lower = min(lower, range.lowerBound)
        upper = max(upper, range.upperBound)
    }
    return upper > lower ? upper - lower : nil
}
