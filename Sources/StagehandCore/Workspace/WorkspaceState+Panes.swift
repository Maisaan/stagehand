import CoreGraphics
import Foundation

public enum TileArrangement: Equatable, Sendable {
    case arranged
    case unchanged
    case notEnoughWindows(needed: Int, available: Int)
}

extension WorkspaceState {
    /// Adds a window as a pane spanning the `edge` of the tile at `tileIndex`,
    /// taking it out of its own tile. Joining at a side adds the window's width
    /// to the tile's, up to the whole display; joining at the top or bottom
    /// keeps the tile's width. A focused window keeps focus.
    @discardableResult
    public mutating func join(windowID: String, intoTileAt tileIndex: Int, edge: TileEdge,
                              inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), spaces[index].tiles.indices.contains(tileIndex),
              let source = spaces[index].tileIndex(of: windowID), source != tileIndex else { return false }
        let wasFocused = spaces[index].focusedWindowID == windowID
        let joinerWidth = spaces[index].paneWidthFraction(of: windowID)
        let sourceDisappears = !spaces[index].tiles[source].isMultiPane
        _ = spaces[index].detach(windowID: windowID)
        let target = sourceDisappears && source < tileIndex ? tileIndex - 1 : tileIndex
        var tile = spaces[index].tiles[target]
        tile.setPanes(tile.panes.joining(windowID, at: edge))
        if edge.axis == .horizontal {
            tile.widthFraction = SpaceState.clampedWidth(tile.widthFraction + joinerWidth)
        }
        spaces[index].tiles[target] = tile
        if wasFocused { spaces[index].setFocus(windowID: windowID) }
        return true
    }

    /// Takes a window out of its multi-pane tile as a tile of its own, directly
    /// before it (`direction` < 0) or after it, with its pane's width. A focused
    /// window keeps focus.
    @discardableResult
    public mutating func expel(windowID: String, toward direction: Int, inSpace index: Int) -> Bool {
        guard direction != 0, spaces.indices.contains(index),
              let source = spaces[index].tileIndex(of: windowID) else { return false }
        return expel(windowID: windowID, toTileAt: direction < 0 ? source : source + 1, inSpace: index)
    }

    /// Takes a window out of its multi-pane tile as a tile of its own at tile
    /// index `position`, counted with its tile still in place, with its pane's
    /// width. A focused window keeps focus.
    @discardableResult
    public mutating func expel(windowID: String, toTileAt position: Int, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index),
              let source = spaces[index].tileIndex(of: windowID),
              spaces[index].tiles[source].isMultiPane else { return false }
        let wasFocused = spaces[index].focusedWindowID == windowID
        guard let tile = spaces[index].detach(windowID: windowID) else { return false }
        spaces[index].tiles.insert(tile, at: min(max(position, 0), spaces[index].tiles.count))
        if wasFocused { spaces[index].setFocus(windowID: windowID) }
        return true
    }

    /// Exchanges a window's pane with the pane on `direction`'s side in its
    /// tile. The weights stay with the positions; focus stays on the window.
    @discardableResult
    public mutating func swapPane(windowID: String, direction: PaneDirection, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), let tile = spaces[index].tileIndex(of: windowID),
              let other = spaces[index].tiles[tile].panes.neighbor(of: windowID, toward: direction) else { return false }
        spaces[index].tiles[tile].setPanes(spaces[index].tiles[tile].panes.swapping(windowID, other))
        return true
    }

    /// Swaps a window's pane with the pane under `point`, in the tile's unit square.
    @discardableResult
    public mutating func movePane(windowID: String, to point: CGPoint, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), let tile = spaces[index].tileIndex(of: windowID),
              let other = spaces[index].tiles[tile].panes.pane(at: point), other != windowID else { return false }
        spaces[index].tiles[tile].setPanes(spaces[index].tiles[tile].panes.swapping(windowID, other))
        return true
    }

    /// Moves focus to the neighboring pane on that side. Left and right go on
    /// into the adjacent tile, entering at its facing edge; up and down stay in
    /// the tile. Nothing happens at an end.
    @discardableResult
    public mutating func focusPane(direction: PaneDirection) -> Bool {
        guard let windowID = focusedWindowID, let index = currentSpace.tileIndex(of: windowID) else { return false }
        let tile = currentSpace.tiles[index]
        if let neighbor = tile.panes.neighbor(of: windowID, toward: direction) {
            spaces[activeSpaceIndex].setFocus(windowID: neighbor)
            return true
        }
        let target = index + (direction.isForward ? 1 : -1)
        guard direction.axis == .horizontal, currentSpace.tiles.indices.contains(target),
              let origin = tile.panes.unitFrame(of: windowID) else { return false }
        let entered = currentSpace.tiles[target]
        let entry = entered.panes.entryPane(movingToward: direction, verticalRange: origin.minY...origin.maxY,
                                            active: entered.activeWindowID) ?? entered.activeWindowID
        spaces[activeSpaceIndex].setFocus(windowID: entry)
        return true
    }

    /// The focused window swaps with the pane on that side; at its tile's edge
    /// it leaves as its own tile on that side; alone in its tile, it joins the
    /// neighboring tile at the facing edge. Focus stays on it.
    @discardableResult
    public mutating func moveFocusedWindowSideways(by direction: Int) -> Bool {
        guard direction != 0, let windowID = focusedWindowID,
              let tile = currentSpace.tileIndex(of: windowID) else { return false }
        if swapPane(windowID: windowID, direction: direction > 0 ? .right : .left, inSpace: activeSpaceIndex) {
            return true
        }
        if currentSpace.tiles[tile].isMultiPane {
            return expel(windowID: windowID, toward: direction, inSpace: activeSpaceIndex)
        }
        let target = tile + direction.signum()
        guard currentSpace.tiles.indices.contains(target) else { return false }
        return join(windowID: windowID, intoTileAt: target, edge: direction > 0 ? .left : .right,
                    inSpace: activeSpaceIndex)
    }

    /// The focused window swaps with the pane above (`direction` < 0) or below.
    @discardableResult
    public mutating func moveFocusedWindowVertically(by direction: Int) -> Bool {
        guard direction != 0, let windowID = focusedWindowID else { return false }
        return swapPane(windowID: windowID, direction: direction > 0 ? .down : .up, inSpace: activeSpaceIndex)
    }

    /// Gives `windowID`'s side of the split that separates it from `neighborID`
    /// `fraction` of the two sides' combined share, in the current space. The
    /// rest of the tile keeps its sizes.
    @discardableResult
    public mutating func setSplitShares(windowID: String, neighborID: String, fraction: Double) -> Bool {
        guard fraction.isFinite, fraction > 0, fraction < 1, windowID != neighborID,
              let tile = currentSpace.tileIndex(of: windowID), currentSpace.tileIndex(of: neighborID) == tile,
              let panes = currentSpace.tiles[tile].panes.settingShares(windowID, neighborID, fraction: fraction)
        else { return false }
        spaces[activeSpaceIndex].tiles[tile].setPanes(panes)
        return true
    }

    /// Lays out the current space's tile holding `windowID` as `layout`. `single`
    /// breaks it into one tile per window, in place. Other layouts take the
    /// windows they lack from the following tiles, then the preceding ones,
    /// nearest first, and expel windows beyond the layout's panes as tiles of
    /// their own just after it. Every window keeps its reading-order rank in the
    /// space, and the focused window keeps focus.
    @discardableResult
    public mutating func arrange(tileOf windowID: String, layout: PaneLayout) -> TileArrangement {
        guard let tileIndex = currentSpace.tileIndex(of: windowID) else { return .unchanged }
        var space = currentSpace
        let tile = space.tiles[tileIndex]
        let focused = space.focusedWindowID
        if layout == .single {
            guard tile.isMultiPane else { return .unchanged }
            var usedIDs = Set(space.tiles.map(\.id))
            let parts = tile.windowIDs.enumerated().map { offset, id in
                let tileID = offset == 0 ? tile.id : SpaceState.uniqueTileID(id, used: usedIDs)
                usedIDs.insert(tileID)
                return Tile(id: tileID, windowID: id, widthFraction: tile.paneWidthFraction(of: id))
            }
            space.tiles.replaceSubrange(tileIndex...tileIndex, with: parts)
        } else {
            let needed = layout.paneCount
            guard space.windowIDs.count >= needed else {
                return .notEnoughWindows(needed: needed, available: space.windowIDs.count)
            }
            var following: [String] = []
            var preceding: [String] = []
            if tile.windowIDs.count < needed {
                for id in space.tiles[(tileIndex + 1)...].flatMap(\.windowIDs)
                where tile.windowIDs.count + following.count < needed {
                    following.append(id)
                }
                for id in space.tiles[..<tileIndex].flatMap(\.windowIDs).reversed()
                where tile.windowIDs.count + following.count + preceding.count < needed {
                    preceding.append(id)
                }
            }
            let ordered = preceding.reversed() + tile.windowIDs + following
            let kept = Array(ordered.prefix(needed))
            let extras = ordered.dropFirst(needed).map { ($0, tile.paneWidthFraction(of: $0)) }
            guard let panes = layout.tree(kept) else { return .unchanged }
            let active = focused.flatMap { kept.contains($0) ? $0 : nil }
                ?? (kept.contains(tile.activeWindowID) ? tile.activeWindowID : kept[0])
            let arranged = Tile(id: tile.id, panes: panes,
                                widthFraction: layout.spansTwoColumns ? SpaceState.maximumWidthFraction
                                    : tile.widthFraction,
                                activeWindowID: active)
            guard arranged != tile else { return .unchanged }
            for id in preceding + following { space.remove(windowID: id) }
            guard let position = space.tiles.firstIndex(where: { $0.id == tile.id }) else { return .unchanged }
            space.tiles[position] = arranged
            for (offset, extra) in extras.enumerated() {
                space.tiles.insert(space.newTile(windowID: extra.0, width: extra.1), at: position + 1 + offset)
            }
        }
        if let focused { space.setFocus(windowID: focused) }
        spaces[activeSpaceIndex] = space
        return .arranged
    }

    /// Sets the width of the window's tile in the current space.
    @discardableResult
    public mutating func setWidthFraction(_ width: Double, for windowID: String) -> Bool {
        guard let tile = currentSpace.tileIndex(of: windowID) else { return false }
        let value = SpaceState.clampedWidth(width)
        guard currentSpace.tiles[tile].widthFraction != value else { return false }
        spaces[activeSpaceIndex].tiles[tile].widthFraction = value
        return true
    }
}
