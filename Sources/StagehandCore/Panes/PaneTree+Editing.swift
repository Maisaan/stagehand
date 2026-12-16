import Foundation

extension PaneTree {
    /// The tree with only the panes `keep` accepts, visited in reading order, in
    /// canonical form: every split has two or more children, each with a usable
    /// weight, and none splits along its parent's axis. A removed pane's siblings
    /// keep their relative weights, so they grow into its space; a flattened
    /// split's children share its weight in proportion, so every pane keeps its
    /// size. Nil when no pane is kept.
    public func restricted(to keep: (String) -> Bool) -> PaneTree? {
        switch self {
        case .pane(let windowID):
            return keep(windowID) ? self : nil
        case .split(let axis, let children, let weights):
            var keptChildren: [PaneTree] = []
            var keptWeights: [Double] = []
            for (offset, child) in children.enumerated() {
                guard let kept = child.restricted(to: keep) else { continue }
                let weight = Self.usableWeight(weights.indices.contains(offset) ? weights[offset] : nil)
                if case .split(let childAxis, let grandchildren, let childWeights) = kept, childAxis == axis {
                    let total = childWeights.reduce(0, +)
                    for (grandchild, childWeight) in zip(grandchildren, childWeights) {
                        keptChildren.append(grandchild)
                        keptWeights.append(Self.usableWeight(weight * childWeight / total))
                    }
                } else {
                    keptChildren.append(kept)
                    keptWeights.append(weight)
                }
            }
            if keptChildren.count < 2 { return keptChildren.first }
            return .split(axis: axis, children: keptChildren, weights: keptWeights)
        }
    }

    func removing(_ windowID: String) -> PaneTree? {
        restricted { $0 != windowID }
    }

    /// The window that takes over a removed pane's role: the first pane of the
    /// sibling that absorbs its space, the next one or else the previous one.
    func successor(ofRemoved windowID: String) -> String? {
        guard case .split(_, let children, _) = self,
              let index = children.firstIndex(where: { $0.contains(windowID) }) else { return nil }
        if case .pane = children[index] {
            let sibling = children.indices.contains(index + 1) ? children[index + 1] : children[index - 1]
            return sibling.windowIDs.first
        }
        return children[index].successor(ofRemoved: windowID)
    }

    func swapping(_ first: String, _ second: String) -> PaneTree {
        mapWindowIDs { $0 == first ? second : $0 == second ? first : $0 }
    }

    /// Adds `windowID` beside the pane of `mate`, along `axis`, after it or
    /// before it. Within a split along that axis it becomes the mate's sibling
    /// with `weight`, or the average of its new siblings' weights; otherwise the
    /// mate's pane becomes a split of the two.
    func inserting(_ windowID: String, beside mate: String, along axis: SplitAxis, after: Bool,
                   weight: Double? = nil) -> PaneTree {
        switch self {
        case .pane(let id):
            guard id == mate else { return self }
            let pair: [PaneTree] = after ? [self, .pane(windowID: windowID)] : [.pane(windowID: windowID), self]
            return .split(axis: axis, children: pair, weights: [Self.defaultWeight, Self.defaultWeight])
        case .split(let splitAxis, var children, var weights):
            guard let index = children.firstIndex(where: { $0.contains(mate) }) else { return self }
            if splitAxis == axis, case .pane = children[index] {
                let newWeight = weight.map { Self.usableWeight($0) } ?? weights.reduce(0, +) / Double(weights.count)
                children.insert(.pane(windowID: windowID), at: after ? index + 1 : index)
                weights.insert(newWeight, at: after ? index + 1 : index)
                return .split(axis: splitAxis, children: children, weights: weights)
            }
            children[index] = children[index].inserting(windowID, beside: mate, along: axis, after: after,
                                                        weight: weight)
            return .split(axis: splitAxis, children: children, weights: weights)
        }
    }

    /// Adds `windowID` as a pane spanning the whole `edge` of the tree. Its
    /// weight is the average of its new siblings'.
    func joining(_ windowID: String, at edge: TileEdge) -> PaneTree {
        let joiner = PaneTree.pane(windowID: windowID)
        if case .split(let axis, var children, var weights) = self, axis == edge.axis {
            let weight = weights.reduce(0, +) / Double(weights.count)
            children.insert(joiner, at: edge.isLeading ? 0 : children.endIndex)
            weights.insert(weight, at: edge.isLeading ? 0 : weights.endIndex)
            return .split(axis: axis, children: children, weights: weights)
        }
        return .split(axis: edge.axis, children: edge.isLeading ? [joiner, self] : [self, joiner],
                      weights: [Self.defaultWeight, Self.defaultWeight])
    }

    /// Gives the child holding `windowID` `fraction` of the weight it shares
    /// with the child holding `neighborID`, in the split that separates them.
    func settingShares(_ windowID: String, _ neighborID: String, fraction: Double) -> PaneTree? {
        guard case .split(let axis, var children, var weights) = self,
              let index = children.firstIndex(where: { $0.contains(windowID) }),
              let neighbor = children.firstIndex(where: { $0.contains(neighborID) }) else { return nil }
        if index == neighbor {
            guard let child = children[index].settingShares(windowID, neighborID, fraction: fraction) else {
                return nil
            }
            children[index] = child
            return .split(axis: axis, children: children, weights: weights)
        }
        let pair = weights[index] + weights[neighbor]
        let weight = pair * fraction
        let neighborWeight = pair - weight
        guard weight.isFinite, weight > 0, neighborWeight.isFinite, neighborWeight > 0,
              weights[index] != weight else { return nil }
        weights[index] = weight
        weights[neighbor] = neighborWeight
        return .split(axis: axis, children: children, weights: weights)
    }

    /// The axis of the split that separates two panes, if any.
    func separatingAxis(_ first: String, _ second: String) -> SplitAxis? {
        separatingSides(first, second)?.axis
    }

    /// The split that separates two panes: its axis and the children holding each.
    public func separatingSides(_ first: String, _ second: String)
        -> (axis: SplitAxis, first: PaneTree, second: PaneTree)? {
        guard case .split(let axis, let children, _) = self,
              let index = children.firstIndex(where: { $0.contains(first) }),
              let other = children.firstIndex(where: { $0.contains(second) }) else { return nil }
        return index == other ? children[index].separatingSides(first, second) : (axis, children[index], children[other])
    }
}
