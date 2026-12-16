import Foundation

extension WorkspaceState {
    public var focusedDisplay: DisplayID? { display(ofSpace: activeSpaceIndex) }

    @discardableResult
    public mutating func setDisplays(_ ids: [DisplayID], fallback: DisplayID?,
                                     anchoringNewDisplays: Bool = true) -> [DisplayID: Int] {
        var connected: [DisplayID] = []
        for id in ids where !connected.contains(id) { connected.append(id) }
        displays = DisplayList(ids: connected,
                               fallback: fallback.flatMap { connected.contains($0) ? $0 : nil } ?? connected.first)
        let anchored = anchoringNewDisplays ? anchorDisplaysWithoutSpaces() : [:]
        dropFocusedDisplayFromShownSpaces()
        return anchored
    }

    public func display(ofSpace index: Int) -> DisplayID? {
        guard spaces.indices.contains(index), let fallback = displays.fallback else { return nil }
        guard let anchor = spaces[index].displayAnchor, displays.ids.contains(anchor) else { return fallback }
        return anchor
    }

    public func shownSpaceIndex(on display: DisplayID) -> Int? {
        guard displays.ids.contains(display) else { return nil }
        if display == focusedDisplay { return activeSpaceIndex }
        if let shown = shownSpaceIndices[display], self.display(ofSpace: shown) == display { return shown }
        let onDisplay = spaces.indices.filter { self.display(ofSpace: $0) == display }
        return onDisplay.first { !spaces[$0].windowIDs.isEmpty } ?? onDisplay.first
    }

    public func displayedSpaceIndices(on display: DisplayID) -> [Int] {
        guard let shown = shownSpaceIndex(on: display) else { return [] }
        return spaces.indices.filter {
            $0 == shown || (!spaces[$0].windowIDs.isEmpty && self.display(ofSpace: $0) == display)
        }
    }

    @discardableResult
    public mutating func moveSpace(_ index: Int, toDisplay display: DisplayID) -> Bool {
        guard displays.ids.count > 1, displays.ids.contains(display), let source = self.display(ofSpace: index),
              source != display else { return false }
        spaces[index].displayAnchor = display
        if shownSpaceIndices[source] == index { shownSpaceIndices[source] = nil }
        if index != activeSpaceIndex { shownSpaceIndices[display] = index }
        anchorDisplaysWithoutSpaces()
        dropFocusedDisplayFromShownSpaces()
        return true
    }

    @discardableResult
    public mutating func stepRibbon(by direction: Int, linked: Bool,
                                    crossingDisplays visibleTiles: ((Int) -> ClosedRange<Int>?)? = nil) -> Bool {
        guard direction != 0 else { return false }
        let before = self
        if apply(direction > 0 ? .focusNext : .focusPrevious) {
            if linked, let step = ribbonStep(since: before) { stepOtherRibbons(by: step) }
            return true
        }
        if let visibleTiles, focusWindowCrossingDisplays(by: direction, visibleTiles: visibleTiles) { return true }
        return linked && stepOtherRibbons(by: direction.signum())
    }

    private func ribbonStep(since previous: WorkspaceState) -> Int? {
        guard previous.activeSpaceIndex == activeSpaceIndex,
              let before = previous.currentSpace.focusedTileIndex,
              let after = currentSpace.focusedTileIndex, after != before else { return nil }
        return after - before
    }

    @discardableResult
    private mutating func stepOtherRibbons(by steps: Int) -> Bool {
        var moved = false
        for index in spaces.indices where index != activeSpaceIndex {
            guard let current = spaces[index].focusedTileIndex else { continue }
            let target = min(max(current + steps, 0), spaces[index].tiles.count - 1)
            guard target != current else { continue }
            spaces[index].setFocus(windowID: spaces[index].tiles[target].activeWindowID)
            moved = true
        }
        return moved
    }

    @discardableResult
    public mutating func focusWindowCrossingDisplays(
        by direction: Int,
        visibleTiles: (Int) -> ClosedRange<Int>? = { _ in nil }
    ) -> Bool {
        guard direction != 0 else { return false }
        if apply(direction > 0 ? .focusNext : .focusPrevious) { return true }
        guard let display = displayBesideFocused(by: direction),
              let target = shownSpaceIndex(on: display) else { return false }
        let origin = focusedWindowID.flatMap { id in
            currentSpace.tileIndex(of: id).flatMap { currentSpace.tiles[$0].panes.unitFrame(of: id) }
        }
        let space = spaces[target]
        let entryTile = space.tiles.isEmpty ? nil : visibleTiles(target)
            .map { min(max(direction > 0 ? $0.lowerBound : $0.upperBound, 0), space.tiles.count - 1) }
            ?? space.focusedTileIndex
        activate(spaceAt: target)
        if let entryTile {
            let entry = space.tiles[entryTile].entryWindow(movingToward: direction > 0 ? .right : .left,
                                                           verticalRange: origin.map { $0.minY...$0.maxY } ?? 0...1)
            spaces[target].setFocus(windowID: entry)
        }
        return true
    }

    public func contestedWindowHolders(shownOn shown: [DisplayID: Set<String>],
                                       pointerDisplay: DisplayID?) -> [String: DisplayID] {
        guard shown.count > 1 else { return [:] }
        var displaysByWindow: [String: [DisplayID]] = [:]
        for (display, windowIDs) in shown {
            for windowID in windowIDs { displaysByWindow[windowID, default: []].append(display) }
        }
        var holders: [String: DisplayID] = [:]
        for (windowID, candidates) in displaysByWindow where candidates.count > 1 {
            if windowID == focusedWindowID, let focusedDisplay, candidates.contains(focusedDisplay) {
                holders[windowID] = focusedDisplay
            } else if let pointerDisplay, candidates.contains(pointerDisplay) {
                holders[windowID] = pointerDisplay
            } else {
                holders[windowID] = candidates.min {
                    (shownSpaceIndex(on: $0) ?? Int.max, $0.rawValue) < (shownSpaceIndex(on: $1) ?? Int.max, $1.rawValue)
                }
            }
        }
        return holders
    }

    func displayBesideFocused(by direction: Int) -> DisplayID? {
        guard direction != 0, displays.ids.count > 1, let focused = focusedDisplay,
              let position = displays.ids.firstIndex(of: focused) else { return nil }
        let neighbor = position + direction.signum()
        return displays.ids.indices.contains(neighbor) ? displays.ids[neighbor] : nil
    }

    mutating func activate(spaceAt index: Int) {
        let previous = activeSpaceIndex
        let previousDisplay = focusedDisplay
        activeSpaceIndex = index
        if let previousDisplay, previousDisplay != focusedDisplay { shownSpaceIndices[previousDisplay] = previous }
        dropFocusedDisplayFromShownSpaces()
    }

    mutating func dropFocusedDisplayFromShownSpaces() {
        if let focusedDisplay { shownSpaceIndices[focusedDisplay] = nil }
    }

    func isOnlySpaceOfItsDisplay(_ index: Int) -> Bool {
        guard displays.ids.count > 1, let display = display(ofSpace: index) else { return false }
        return !spaces.indices.contains { $0 != index && self.display(ofSpace: $0) == display }
    }

    @discardableResult
    mutating func anchorDisplaysWithoutSpaces() -> [DisplayID: Int] {
        guard displays.ids.count > 1 else { return [:] }
        var anchored: [DisplayID: Int] = [:]
        for display in displays.ids where !spaces.indices.contains(where: { self.display(ofSpace: $0) == display }) {
            let shown = Set(displays.ids.compactMap(shownSpaceIndex(on:)))
            guard let free = spaces.indices.first(where: {
                spaces[$0].windowIDs.isEmpty && spaces[$0].displayAnchor == nil && !shown.contains($0)
            }) else { continue }
            spaces[free].displayAnchor = display
            anchored[display] = free
        }
        return anchored
    }
}
