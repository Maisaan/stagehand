import Foundation

extension WorkspaceState {
    @discardableResult
    public mutating func closeEmptySpace(at index: Int) -> Bool {
        guard spaces.indices.contains(index), spaces[index].windowIDs.isEmpty,
              spaces[(index + 1)...].contains(where: { !$0.windowIDs.isEmpty }),
              !isOnlySpaceOfItsDisplay(index) else { return false }
        discardSpace(at: index)
        return true
    }

    @discardableResult
    public mutating func openSpace(at index: Int) -> Bool {
        let last = Self.spaceCount - 1
        guard spaces.indices.contains(index), spaces[last].windowIDs.isEmpty,
              activeSpaceIndex != last, !isOnlySpaceOfItsDisplay(last) else { return false }
        spaces.removeLast()
        spaces.insert(SpaceState(), at: index)
        if activeSpaceIndex >= index { activeSpaceIndex += 1 }
        shownSpaceIndices = shownSpaceIndices.compactMapValues { shown in
            let moved = shown >= index ? shown + 1 : shown
            return moved < Self.spaceCount ? moved : nil
        }
        dropFocusedDisplayFromShownSpaces()
        return true
    }

    @discardableResult
    public mutating func insert(windowID: String, inSpace index: Int, at position: Int, width: Double) -> Bool {
        guard spaces.indices.contains(index), !windowID.isEmpty,
              !spaces[index].contains(windowID: windowID) else { return false }
        spaces[index].insertTile(spaces[index].newTile(windowID: windowID, width: width), at: position)
        if spaces[index].focusedWindowID == nil { spaces[index].setFocus(windowID: windowID) }
        return true
    }

    @discardableResult
    public mutating func rejoin(windowID: String, savedTile: Tile, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), !windowID.isEmpty else { return false }
        return spaces[index].rejoin(windowID: windowID, savedTile: savedTile)
    }

    public mutating func discardSpace(at index: Int) {
        guard spaces.indices.contains(index) else { return }
        spaces.remove(at: index)
        spaces.append(SpaceState())
        if activeSpaceIndex > index { activeSpaceIndex -= 1 }
        shownSpaceIndices = shownSpaceIndices.compactMapValues { shown in
            shown == index ? nil : shown > index ? shown - 1 : shown
        }
        anchorDisplaysWithoutSpaces()
        dropFocusedDisplayFromShownSpaces()
    }

    @discardableResult
    public mutating func focus(windowID: String) -> Bool {
        focus(windowID: windowID, inSpace: activeSpaceIndex)
    }

    @discardableResult
    public mutating func focus(windowID: String, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), spaces[index].contains(windowID: windowID),
              activeSpaceIndex != index || spaces[index].focusedWindowID != windowID else { return false }
        activate(spaceAt: index)
        spaces[index].setFocus(windowID: windowID)
        return true
    }

    @discardableResult
    public mutating func placeAfterFocused(windowID: String, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), spaces[index].contains(windowID: windowID) else { return false }
        if let anchor = spaces[index].focusedWindowID, anchor != windowID,
           let tile = spaces[index].detach(windowID: windowID) {
            let anchorIndex = spaces[index].tileIndex(of: anchor) ?? spaces[index].tiles.endIndex - 1
            spaces[index].tiles.insert(tile, at: anchorIndex + 1)
        }
        activate(spaceAt: index)
        spaces[index].setFocus(windowID: windowID)
        return true
    }

    @discardableResult
    public mutating func reorderWindow(windowID: String, to index: Int) -> Bool {
        reorderWindow(windowID: windowID, to: index, inSpace: activeSpaceIndex)
    }

    @discardableResult
    public mutating func reorderWindow(windowID: String, to index: Int, inSpace spaceIndex: Int) -> Bool {
        guard spaces.indices.contains(spaceIndex),
              let originalIndex = spaces[spaceIndex].tileIndex(of: windowID) else { return false }
        let destination = min(max(index, 0), spaces[spaceIndex].tiles.count - 1)
        guard originalIndex != destination else { return false }
        var tiles = spaces[spaceIndex].tiles
        tiles.insert(tiles.remove(at: originalIndex), at: destination)
        spaces[spaceIndex].tiles = tiles
        return true
    }

    @discardableResult
    public mutating func removeFromCurrentSpace(windowID: String) -> Bool {
        remove(windowID: windowID, fromSpace: activeSpaceIndex)
    }

    @discardableResult
    public mutating func remove(windowID: String, fromSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), spaces[index].contains(windowID: windowID),
              spaces.membershipCount(of: windowID) > 1 else { return false }
        spaces[index].remove(windowID: windowID)
        return true
    }

    @discardableResult
    public mutating func share(windowID: String, toSpace index: Int) -> Bool {
        share(windowID: windowID, fromSpace: activeSpaceIndex, toSpace: index)
    }

    @discardableResult
    public mutating func share(windowID: String, fromSpace sourceIndex: Int, toSpace destinationIndex: Int) -> Bool {
        guard spaces.indices.contains(sourceIndex), spaces.indices.contains(destinationIndex),
              sourceIndex != destinationIndex, spaces[sourceIndex].contains(windowID: windowID),
              !spaces[destinationIndex].contains(windowID: windowID) else { return false }
        spaces[destinationIndex].insert(
            windowID: windowID,
            width: spaces[sourceIndex].paneWidthFraction(of: windowID),
            focus: false
        )
        return true
    }

    @discardableResult
    public mutating func move(windowID: String, fromSpace sourceIndex: Int, toSpace destinationIndex: Int) -> Bool {
        guard spaces.indices.contains(sourceIndex), spaces.indices.contains(destinationIndex),
              sourceIndex != destinationIndex, spaces[sourceIndex].contains(windowID: windowID) else { return false }
        let width = spaces[sourceIndex].paneWidthFraction(of: windowID)
        spaces[destinationIndex].insert(windowID: windowID, width: width, focus: false)
        spaces[sourceIndex].remove(windowID: windowID)
        return true
    }

    @discardableResult
    public mutating func moveWindow(_ windowID: String, fromSpace source: Int, toSpace destination: Int,
                                    atTile position: Int) -> Bool {
        guard spaces.indices.contains(source), spaces.indices.contains(destination), source != destination,
              spaces[source].contains(windowID: windowID) else { return false }
        let width = spaces[source].paneWidthFraction(of: windowID)
        spaces[source].remove(windowID: windowID)
        spaces[destination].remove(windowID: windowID)
        spaces[destination].insertTile(spaces[destination].newTile(windowID: windowID, width: width), at: position)
        activate(spaceAt: destination)
        spaces[destination].setFocus(windowID: windowID)
        return true
    }
}
