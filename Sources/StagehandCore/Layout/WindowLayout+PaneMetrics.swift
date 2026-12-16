import CoreGraphics

extension WindowLayout {
    struct PaneMetrics {
        let paneGap: CGFloat
        let observedWidths: [String: CGFloat]
        let observedHeights: [String: CGFloat]
        let minimumWidths: [String: CGFloat]
        let minimumHeights: [String: CGFloat]

        func minimumSize(of tree: PaneTree) -> CGSize {
            switch tree {
            case .pane(let windowID):
                return CGSize(
                    width: max(observed(minimumWidths[windowID]) ?? 0, observed(observedWidths[windowID]) ?? 0),
                    height: max(observed(minimumHeights[windowID]) ?? 0, observed(observedHeights[windowID]) ?? 0)
                )
            case .split(let axis, let children, _):
                let gaps = paneGap * CGFloat(max(0, children.count - 1))
                var along = gaps
                var across: CGFloat = 0
                for child in children {
                    let size = minimumSize(of: child)
                    along += axis == .horizontal ? size.width : size.height
                    across = max(across, axis == .horizontal ? size.height : size.width)
                }
                return axis == .horizontal ? CGSize(width: along, height: across)
                    : CGSize(width: across, height: along)
            }
        }

        func place(_ tree: PaneTree, in rect: CGRect, into ribbon: inout [(windowID: String, frame: CGRect)]) {
            switch tree {
            case .pane(let windowID):
                let width = observed(observedWidths[windowID]) ?? rect.width
                let height = observed(observedHeights[windowID]) ?? rect.height
                ribbon.append((windowID, CGRect(
                    x: width < rect.width ? rect.midX - width / 2 : rect.minX,
                    y: height < rect.height ? rect.midY - height / 2 : rect.minY,
                    width: width, height: height
                )))
            case .split(let axis, let children, let weights):
                let extent = axis == .horizontal ? rect.width : rect.height
                let minimums = children.map { child in
                    let size = minimumSize(of: child)
                    return axis == .horizontal ? size.width : size.height
                }
                let gaps = paneGap * CGFloat(children.count - 1)
                let sizes = Self.shares(of: max(0, extent - gaps), weights: weights, minimums: minimums)
                var start = axis == .horizontal ? rect.minX : rect.minY
                for (child, size) in zip(children, sizes) {
                    let childRect = axis == .horizontal
                        ? CGRect(x: start, y: rect.minY, width: size, height: rect.height)
                        : CGRect(x: rect.minX, y: start, width: rect.width, height: size)
                    place(child, in: childRect, into: &ribbon)
                    start += size + paneGap
                }
            }
        }

        /// Divides `extent` by weight. A child whose share is below its minimum
        /// takes the minimum, and the rest is shared again, until every share is
        /// at least its minimum.
        private static func shares(of extent: CGFloat, weights: [Double], minimums: [CGFloat]) -> [CGFloat] {
            var held = [Bool](repeating: false, count: weights.count)
            var fixed: CGFloat = 0
            var flexibleWeight = 0.0
            var flexible: CGFloat = 0
            var changed = true
            while changed {
                changed = false
                // Summed again rather than subtracted, so no rounding residue is
                // left to share once every child is held.
                flexibleWeight = 0
                for index in weights.indices where !held[index] { flexibleWeight += weights[index] }
                flexible = flexibleWeight > 0 ? max(0, extent - fixed) : 0
                for index in weights.indices where !held[index] {
                    let share = flexible * CGFloat(weights[index] / flexibleWeight)
                    guard share < minimums[index] else { continue }
                    held[index] = true
                    fixed += minimums[index]
                    changed = true
                }
            }
            return weights.indices.map { index in
                held[index] ? minimums[index] : flexible * CGFloat(weights[index] / flexibleWeight)
            }
        }
    }
}
