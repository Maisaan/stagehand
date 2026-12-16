import Foundation

extension WorkspaceState {
    @discardableResult
    public mutating func apply(_ action: NavigationAction,
                               widthPresets: [Double] = SpaceState.defaultWidthPresets) -> Bool {
        switch action {
        case .focusPrevious: return focusPane(direction: .left)
        case .focusNext: return focusPane(direction: .right)
        case .reorderPrevious: return reorderFocusedTile(by: -1)
        case .reorderNext: return reorderFocusedTile(by: 1)
        case .moveWindowUpSpace:
            return moveFocusedWindow(toSpace: activeSpaceIndex - 1, follow: true)
        case .moveWindowDownSpace:
            guard currentSpace.windowIDs.count > 1 else { return false }
            return moveFocusedWindow(toSpace: activeSpaceIndex + 1, follow: true)
        case .previousSpace:
            guard let index = displayedSpaceIndices.last(where: { $0 < activeSpaceIndex }) else { return false }
            return goToSpace(index: index)
        case .nextSpace:
            guard let index = displayedSpaceIndices.first(where: { $0 > activeSpaceIndex })
                ?? emptySpaceBelowLastOccupied() else { return false }
            return goToSpace(index: index)
        case .goToSpace(let index): return goToSpace(index: index)
        case .moveToSpace(let index, let follow):
            return moveFocusedWindow(toSpace: index, follow: follow)
        case .shareToSpace(let index):
            guard let focusedWindowID else { return false }
            return share(windowID: focusedWindowID, toSpace: index)
        case .shareWindowUpSpace, .shareWindowDownSpace:
            guard let focusedWindowID else { return false }
            let offset = action == .shareWindowUpSpace ? -1 : 1
            return share(windowID: focusedWindowID, toSpace: activeSpaceIndex + offset)
        case .shrinkWidth, .growWidth:
            guard let windowID = focusedWindowID else { return false }
            let adjustment = action == .growWidth ? 0.05 : -0.05
            let width = (currentSpace.tileWidthFraction(containing: windowID) * 100 + adjustment * 100).rounded() / 100
            return setWidthFraction(width, for: windowID)
        case .nextWidthPreset, .previousWidthPreset:
            guard let windowID = focusedWindowID else { return false }
            let presets = SpaceState.normalizedWidthPresets(widthPresets)
            let current = currentSpace.tileWidthFraction(containing: windowID)
            // Half a percent of slack so a width set by a drag lands on the nearest step.
            let target = action == .nextWidthPreset
                ? presets.first { $0 > current + 0.005 } ?? presets[0]
                : presets.last { $0 < current - 0.005 } ?? presets[presets.count - 1]
            return setWidthFraction(target, for: windowID)
        case .shrinkHeight, .growHeight:
            return false
        case .togglePause:
            isPaused.toggle()
            return true
        case .showSettings, .toggleShortcutHints, .toggleFileExplorer:
            return false
        case .focusPaneAbove: return focusPane(direction: .up)
        case .focusPaneBelow: return focusPane(direction: .down)
        case .moveWindowLeftInTile: return moveFocusedWindowSideways(by: -1)
        case .moveWindowRightInTile: return moveFocusedWindowSideways(by: 1)
        case .moveWindowUpInTile: return moveFocusedWindowVertically(by: -1)
        case .moveWindowDownInTile: return moveFocusedWindowVertically(by: 1)
        case .arrangeTile(let layout):
            guard let focusedWindowID else { return false }
            return arrange(tileOf: focusedWindowID, layout: layout) == .arranged
        case .moveSpaceToDisplay(let direction):
            guard let display = displayBesideFocused(by: direction) else { return false }
            return moveSpace(activeSpaceIndex, toDisplay: display)
        }
    }

    private mutating func reorderFocusedTile(by direction: Int) -> Bool {
        guard let index = currentSpace.focusedTileIndex,
              currentSpace.tiles.indices.contains(index + direction) else { return false }
        spaces[activeSpaceIndex].tiles.swapAt(index, index + direction)
        return true
    }

    /// From the focused display's last occupied space, the next empty space on
    /// that display, so a step down past the last space shows the desktop.
    private func emptySpaceBelowLastOccupied() -> Int? {
        guard !currentSpace.windowIDs.isEmpty else { return nil }
        return spaces.indices.first {
            $0 > activeSpaceIndex && spaces[$0].windowIDs.isEmpty && display(ofSpace: $0) == focusedDisplay
        }
    }

    private mutating func goToSpace(index: Int) -> Bool {
        guard spaces.indices.contains(index), index != activeSpaceIndex else { return false }
        activate(spaceAt: index)
        return true
    }

    private mutating func moveFocusedWindow(toSpace index: Int, follow: Bool) -> Bool {
        guard spaces.indices.contains(index), index != activeSpaceIndex,
              let windowID = focusedWindowID else { return false }
        spaces[index].insert(windowID: windowID, width: currentSpace.paneWidthFraction(of: windowID), focus: false)
        spaces[activeSpaceIndex].remove(windowID: windowID)
        if follow {
            activate(spaceAt: index)
            spaces[index].setFocus(windowID: windowID)
        }
        return true
    }
}
