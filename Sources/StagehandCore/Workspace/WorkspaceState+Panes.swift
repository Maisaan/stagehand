import CoreGraphics
import Foundation

public enum TileArrangement: Equatable, Sendable {
    case arranged
    case unchanged
    case notEnoughWindows(needed: Int, available: Int)
}

extension WorkspaceState {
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

    @discardableResult
    public mutating func expel(windowID: String, toward direction: Int, inSpace index: Int) -> Bool {
        guard direction != 0, spaces.indices.contains(index),
              let source = spaces[index].tileIndex(of: windowID) else { return false }
        return expel(windowID: windowID, toTileAt: direction < 0 ? source : source + 1, inSpace: index)
    }

    @discardableResult
    public mutating func expel(windowID: String, toTileAt position: Int, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index),
              let source = spaces[index].tileIndex(of: windowID),
              spaces[index].tiles[source].isMultiPane else { return false }
        let wasFocused = spaces[index].focusedWindowID == windowID
        guard let tile = spaces[index].detach(windowID: windowID) else { return false }
        spaces[index].insertTile(tile, at: position)
        if wasFocused { spaces[index].setFocus(windowID: windowID) }
        return true
    }

    @discardableResult
    public mutating func swapPane(windowID: String, direction: PaneDirection, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), let tile = spaces[index].tileIndex(of: windowID),
              let other = spaces[index].tiles[tile].panes.neighbor(of: windowID, toward: direction) else { return false }
        spaces[index].tiles[tile].swapPanes(windowID, other)
        return true
    }

    @discardableResult
    public mutating func movePane(windowID: String, to point: CGPoint, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), let tile = spaces[index].tileIndex(of: windowID),
              let other = spaces[index].tiles[tile].panes.pane(at: point), other != windowID else { return false }
        spaces[index].tiles[tile].swapPanes(windowID, other)
        return true
    }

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
        spaces[activeSpaceIndex].setFocus(windowID: entered.entryWindow(movingToward: direction,
                                                                        verticalRange: origin.minY...origin.maxY))
        return true
    }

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

    @discardableResult
    public mutating func moveFocusedWindowVertically(by direction: Int) -> Bool {
        guard direction != 0, let windowID = focusedWindowID else { return false }
        return swapPane(windowID: windowID, direction: direction > 0 ? .down : .up, inSpace: activeSpaceIndex)
    }

    @discardableResult
    public mutating func setSplitShares(windowID: String, neighborID: String, fraction: Double) -> Bool {
        guard fraction.isFinite, fraction > 0, fraction < 1, windowID != neighborID,
              let tile = currentSpace.tileIndex(of: windowID), currentSpace.tileIndex(of: neighborID) == tile,
              let panes = currentSpace.tiles[tile].panes.settingShares(windowID, neighborID, fraction: fraction)
        else { return false }
        spaces[activeSpaceIndex].tiles[tile].setPanes(panes)
        return true
    }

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

    @discardableResult
    public mutating func setWidthFraction(_ width: Double, for windowID: String) -> Bool {
        guard let tile = currentSpace.tileIndex(of: windowID) else { return false }
        let value = SpaceState.clampedWidth(width)
        guard currentSpace.tiles[tile].widthFraction != value else { return false }
        spaces[activeSpaceIndex].tiles[tile].widthFraction = value
        return true
    }
}
