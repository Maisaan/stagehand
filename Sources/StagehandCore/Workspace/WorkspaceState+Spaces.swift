import Foundation

extension WorkspaceState {
    /// Remove an empty numbered space so later spaces move down together. A
    /// display's only space stays, so the display keeps its number.
    @discardableResult
    public mutating func closeEmptySpace(at index: Int) -> Bool {
        guard spaces.indices.contains(index), spaces[index].windowIDs.isEmpty,
              spaces[(index + 1)...].contains(where: { !$0.windowIDs.isEmpty }),
              !isOnlySpaceOfItsDisplay(index) else { return false }
        discardSpace(at: index)
        return true
    }

    /// Opens an empty numbered space at `index`; it and later spaces move up one.
    /// Fails when the last space is occupied, active or a display's only space,
    /// since it would be dropped.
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

    /// Adds a window that is not yet a member of the space as its own tile at
    /// tile index `position`, keeping the space's focus, as a relaunched window
    /// returning to its place in the ribbon.
    @discardableResult
    public mutating func insert(windowID: String, inSpace index: Int, at position: Int, width: Double) -> Bool {
        guard spaces.indices.contains(index), !windowID.isEmpty,
              !spaces[index].contains(windowID: windowID) else { return false }
        let clamped = min(max(position, 0), spaces[index].tiles.count)
        spaces[index].tiles.insert(spaces[index].newTile(windowID: windowID, width: width), at: clamped)
        if spaces[index].focusedWindowID == nil { spaces[index].setFocus(windowID: windowID) }
        return true
    }

    /// Adds a window that is not yet a member of the space into the tile holding
    /// its nearest saved tile-mate, as a relaunched window returning to its tile.
    /// `savedTile` holds this window's ID in its own pane. Keeps the space's focus
    /// and the tile's width. False when none of its mates is in the space.
    @discardableResult
    public mutating func rejoin(windowID: String, savedTile: Tile, inSpace index: Int) -> Bool {
        guard spaces.indices.contains(index), !windowID.isEmpty else { return false }
        return spaces[index].rejoin(windowID: windowID, savedTile: savedTile)
    }

    /// Keep a saved membership snapshot aligned after the corresponding live space closes.
    /// A display left without a space takes the lowest empty unanchored one.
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

    /// Moves a member, as a tile of its own, directly after the space's focused
    /// tile, then focuses it there, as macOS does when the user reopens a window.
    /// A window in a multi-pane tile leaves it.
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

    /// Moves the window's whole tile to tile index `index` in the current
    /// space, preserving focus and per-space widths.
    @discardableResult
    public mutating func reorderWindow(windowID: String, to index: Int) -> Bool {
        reorderWindow(windowID: windowID, to: index, inSpace: activeSpaceIndex)
    }

    /// Moves the window's whole tile to tile index `index` without making the
    /// space active. While every tile holds one window, a tile index is a
    /// window index.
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

    /// Removing the final membership would orphan a live window, so it is a no-op.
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

    /// Moves a window out of `source`, its tile collapsing, into `destination` as
    /// a tile of its own at tile index `position`, and focuses it there. A window
    /// already in `destination` leaves its tile there for the new one.
    @discardableResult
    public mutating func moveWindow(_ windowID: String, fromSpace source: Int, toSpace destination: Int,
                                    atTile position: Int) -> Bool {
        guard spaces.indices.contains(source), spaces.indices.contains(destination), source != destination,
              spaces[source].contains(windowID: windowID) else { return false }
        let width = spaces[source].paneWidthFraction(of: windowID)
        spaces[source].remove(windowID: windowID)
        spaces[destination].remove(windowID: windowID)
        let clamped = min(max(position, 0), spaces[destination].tiles.count)
        spaces[destination].tiles.insert(spaces[destination].newTile(windowID: windowID, width: width), at: clamped)
        activate(spaceAt: destination)
        spaces[destination].setFocus(windowID: windowID)
        return true
    }
}
