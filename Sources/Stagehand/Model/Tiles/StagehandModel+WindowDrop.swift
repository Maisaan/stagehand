import AppKit
import StagehandCore
import StagehandPlatform

extension StagehandModel {
    /// Applies a title-bar drop of `windowID` at `frame` against the ribbon as it
    /// was laid out before the drag. A window alone in its tile moves its tile
    /// to where it was dropped. A window of a multi-pane tile dropped within its
    /// tile's span swaps with the pane under the drop; dropped outside it, it
    /// becomes its own tile there. Never joins a tile.
    func applyWindowDrop(windowID: String, frame: CGRect, placements: [WindowPlacement]) {
        let space = state.currentSpace
        guard let tileIndex = space.tileIndex(of: windowID), space.tiles[tileIndex].isMultiPane else {
            state.reorderWindow(windowID: windowID,
                                to: dropTileIndex(windowID: windowID, droppedMidX: frame.midX,
                                                  placements: placements, space: space))
            return
        }
        let tile = space.tiles[tileIndex]
        let members = Set(tile.windowIDs)
        let own = placements.filter { members.contains($0.windowID) }
        guard let minX = own.map(\.frame.minX).min(), let maxX = own.map(\.frame.maxX).max() else { return }
        if (minX...maxX).contains(frame.midX) {
            let drop = CGPoint(x: frame.midX, y: frame.midY)
            guard let target = own.min(by: { distance(from: drop, to: $0.frame) < distance(from: drop, to: $1.frame) }),
                  let pane = tile.panes.unitFrame(of: target.windowID) else { return }
            state.movePane(windowID: windowID, to: CGPoint(x: pane.midX, y: pane.midY),
                           inSpace: state.activeSpaceIndex)
        } else {
            state.expel(windowID: windowID,
                        toTileAt: dropTileIndex(windowID: windowID, droppedMidX: frame.midX,
                                                placements: placements, space: space),
                        inSpace: state.activeSpaceIndex)
        }
    }

    /// A title-bar drop that lands mostly on another managed display joins the space
    /// that display shows, as a tile of its own at the drop position, and takes focus there.
    func applyDropOnOtherDisplay(windowID: String, frame: CGRect) -> Bool {
        let arrangement = displayArrangement
        guard let display = managedDisplay(holding: frame, in: arrangement), display != state.focusedDisplay,
              let layout = otherDisplayLayouts(in: arrangement).first(where: { $0.display.id == display })
        else { return false }
        let position = dropTileIndex(windowID: windowID, droppedMidX: frame.midX, placements: layout.placements,
                                     space: state.spaces[layout.spaceIndex])
        return state.moveWindow(windowID, fromSpace: state.activeSpaceIndex, toSpace: layout.spaceIndex,
                                atTile: position)
    }

    /// A window alone in its tile sets the tile's width and its own preferred
    /// height; a pane's resize goes through `paneResize`.
    func applyPaneResize(windowID: String, previous: CGRect, observed: CGRect, available: CGRect) {
        forgetMinimumSize(windowID: windowID, seen: observed.size)
        let space = state.currentSpace
        guard let tileIndex = space.tileIndex(of: windowID), space.tiles[tileIndex].isMultiPane else {
            state.setWidthFraction(observed.width / available.width, for: windowID)
            preferredHeights[windowID] = preferredHeightAfterResize(previous: previous, observed: observed,
                                                                    available: available)
            return
        }
        let resizes = paneResize(
            tile: space.tiles[tileIndex], windowID: windowID, previous: previous, observed: observed,
            frame: { $0 == windowID ? previous : self.frameMemory.known[$0] },
            minimumSize: { WindowLayout.minimumTileSize($0, paneGap: self.paneGap,
                                                        minimumWidths: self.learnedMinimumWidths,
                                                        minimumHeights: self.learnedMinimumHeights) }
        )
        for resize in resizes {
            switch resize {
            case .shares(let neighborID, let share):
                state.setSplitShares(windowID: windowID, neighborID: neighborID, fraction: share)
            case .tileWidth(let width):
                state.setWidthFraction(width / available.width, for: windowID)
            }
        }
    }
}
