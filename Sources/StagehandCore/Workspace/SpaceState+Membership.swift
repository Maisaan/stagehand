import Foundation

extension SpaceState {
    mutating func insertTile(_ tile: Tile, at position: Int) {
        tiles.insert(tile, at: min(max(position, 0), tiles.count))
    }

    mutating func insert(windowID: String, width: Double, focus: Bool) {
        guard !windowID.isEmpty, !contains(windowID: windowID) else { return }
        let insertionIndex = focusedTileIndex.map { $0 + 1 } ?? tiles.endIndex
        tiles.insert(newTile(windowID: windowID, width: width), at: insertionIndex)
        if focus || focusedWindowID == nil { setFocus(windowID: windowID) }
    }

    mutating func remove(windowID: String) {
        guard let index = tileIndex(of: windowID) else { return }
        if tiles[index].isMultiPane {
            tiles[index].removePane(windowID)
            if focusedWindowID == windowID { setFocus(windowID: tiles[index].activeWindowID) }
        } else {
            tiles.remove(at: index)
            if focusedWindowID == windowID {
                focusedWindowID = nil
                if !tiles.isEmpty { setFocus(windowID: tiles[min(index, tiles.count - 1)].activeWindowID) }
            }
        }
    }

    mutating func rejoin(windowID: String, savedTile: Tile) -> Bool {
        let savedOrder = savedTile.windowIDs
        guard !contains(windowID: windowID), let position = savedOrder.firstIndex(of: windowID) else { return false }
        let earlier = savedOrder[..<position].reversed().first { contains(windowID: $0) }
        let later = savedOrder[(position + 1)...].first { contains(windowID: $0) }
        guard let mate = earlier ?? later, let tile = tileIndex(of: mate) else { return false }
        let current = tiles[tile].panes
        guard let saved = savedTile.panes.restricted(to: { $0 == windowID || current.contains($0) }) else {
            return false
        }
        if saved.removing(windowID) == current {
            tiles[tile].setPanes(saved)
        } else {
            tiles[tile].setPanes(current.inserting(windowID, beside: mate,
                                                   along: saved.separatingAxis(windowID, mate) ?? .vertical,
                                                   after: earlier != nil))
        }
        let mates = Set(saved.windowIDs).subtracting([windowID])
        let addedSpan = savedTile.panes.horizontalSpan(of: mates.union([windowID]))
            - savedTile.panes.horizontalSpan(of: mates)
        if addedSpan > 0 {
            tiles[tile].widthFraction = Self.clampedWidth(tiles[tile].widthFraction
                + savedTile.widthFraction * Double(addedSpan))
        }
        return true
    }

    mutating func detach(windowID: String) -> Tile? {
        guard let index = tileIndex(of: windowID) else { return nil }
        guard tiles[index].isMultiPane else { return tiles.remove(at: index) }
        let width = tiles[index].paneWidthFraction(of: windowID)
        tiles[index].removePane(windowID)
        return newTile(windowID: windowID, width: width)
    }
}
