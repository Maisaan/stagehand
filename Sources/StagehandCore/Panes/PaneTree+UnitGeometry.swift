import CoreGraphics
import Foundation

extension PaneTree {
    /// Each pane's rectangle in the unit square, from the weights alone, in
    /// reading order. y grows downward.
    func unitFrames() -> [(windowID: String, frame: CGRect)] {
        var frames: [(windowID: String, frame: CGRect)] = []
        appendFrames(in: CGRect(x: 0, y: 0, width: 1, height: 1), to: &frames)
        return frames
    }

    private func appendFrames(in rect: CGRect, to frames: inout [(windowID: String, frame: CGRect)]) {
        switch self {
        case .pane(let windowID):
            frames.append((windowID, rect))
        case .split(let axis, let children, let weights):
            let total = weights.reduce(0, +)
            var start: CGFloat = 0
            for (child, weight) in zip(children, weights) {
                let share = CGFloat(weight / total)
                let childRect = axis == .horizontal
                    ? CGRect(x: rect.minX + start * rect.width, y: rect.minY,
                             width: share * rect.width, height: rect.height)
                    : CGRect(x: rect.minX, y: rect.minY + start * rect.height,
                             width: rect.width, height: share * rect.height)
                child.appendFrames(in: childRect, to: &frames)
                start += share
            }
        }
    }

    public func unitFrame(of windowID: String) -> CGRect? {
        unitFrames().first { $0.windowID == windowID }?.frame
    }

    /// The width the panes of `windowIDs` span together in the unit square.
    func horizontalSpan(of windowIDs: Set<String>) -> CGFloat {
        let frames = unitFrames().filter { windowIDs.contains($0.windowID) }.map(\.frame)
        guard let minX = frames.map(\.minX).min(), let maxX = frames.map(\.maxX).max() else { return 0 }
        return maxX - minX
    }

    private static let edgeTolerance: CGFloat = 1e-9

    private struct GreatestOverlap {
        private(set) var windowID: String?
        private var overlap: CGFloat = 0
        private var start: CGFloat = 0

        mutating func consider(_ candidate: String, overlap: CGFloat, start: CGFloat) {
            if windowID != nil,
               overlap < self.overlap - PaneTree.edgeTolerance
                || (abs(overlap - self.overlap) <= PaneTree.edgeTolerance && start >= self.start) {
                return
            }
            windowID = candidate
            self.overlap = overlap
            self.start = start
        }
    }

    private static func overlap(_ a: ClosedRange<CGFloat>, _ b: ClosedRange<CGFloat>) -> CGFloat {
        min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound)
    }

    /// The pane on `direction`'s side of `windowID`'s pane: its facing edge
    /// touches that pane's edge and it overlaps that pane across the move. Ties go
    /// to the greatest overlap, then to the topmost or leftmost pane.
    public func neighbor(of windowID: String, toward direction: PaneDirection) -> String? {
        let frames = unitFrames()
        guard let origin = frames.first(where: { $0.windowID == windowID })?.frame else { return nil }
        let across = { (frame: CGRect) in
            direction.axis == .horizontal ? frame.minY...frame.maxY : frame.minX...frame.maxX
        }
        let originSpan = across(origin)
        var best = GreatestOverlap()
        for candidate in frames where candidate.windowID != windowID {
            let gap = switch direction {
            case .right: candidate.frame.minX - origin.maxX
            case .left: origin.minX - candidate.frame.maxX
            case .down: candidate.frame.minY - origin.maxY
            case .up: origin.minY - candidate.frame.maxY
            }
            let span = across(candidate.frame)
            let overlap = Self.overlap(originSpan, span)
            guard abs(gap) < Self.edgeTolerance, overlap > Self.edgeTolerance else { continue }
            best.consider(candidate.windowID, overlap: overlap, start: span.lowerBound)
        }
        return best.windowID
    }

    /// The pane focus enters when it comes into the tile moving `direction`:
    /// `active` if it touches the entered edge, else the edge pane overlapping
    /// `verticalRange` (in the unit square) the most, then the topmost.
    func entryPane(movingToward direction: PaneDirection, verticalRange: ClosedRange<CGFloat>,
                   active: String) -> String? {
        let edge: [(windowID: String, frame: CGRect)] = unitFrames().filter {
            switch direction {
            case .right: $0.frame.minX < Self.edgeTolerance
            case .left: $0.frame.maxX > 1 - Self.edgeTolerance
            case .down: $0.frame.minY < Self.edgeTolerance
            case .up: $0.frame.maxY > 1 - Self.edgeTolerance
            }
        }
        if edge.contains(where: { $0.windowID == active }) { return active }
        var best = GreatestOverlap()
        for pane in edge {
            best.consider(pane.windowID, overlap: Self.overlap(verticalRange, pane.frame.minY...pane.frame.maxY),
                          start: pane.frame.minY)
        }
        return best.windowID
    }

    /// The pane whose unit rectangle holds `point`.
    func pane(at point: CGPoint) -> String? {
        unitFrames().first { frame in
            (frame.frame.minX...frame.frame.maxX).contains(point.x)
                && (frame.frame.minY...frame.frame.maxY).contains(point.y)
        }?.windowID
    }
}
