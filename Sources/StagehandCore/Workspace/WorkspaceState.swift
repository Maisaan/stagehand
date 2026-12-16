import Foundation

public struct WorkspaceState: Codable, Equatable, Sendable {
    public static let spaceCount = 9

    public var isPaused: Bool
    public internal(set) var spaces: [SpaceState]
    /// The focused space; its display is the focused display.
    public internal(set) var activeSpaceIndex: Int
    /// The space each other display shows.
    public internal(set) var shownSpaceIndices: [DisplayID: Int]
    /// Runtime only, never saved.
    public internal(set) var displays = DisplayList()

    public var currentSpace: SpaceState { spaces[activeSpaceIndex] }
    public var focusedWindowID: String? { currentSpace.focusedWindowID }
    /// The focused display's picker: its occupied spaces and the active space.
    public var displayedSpaceIndices: [Int] {
        spaces.indices.filter {
            $0 == activeSpaceIndex || (!spaces[$0].windowIDs.isEmpty && display(ofSpace: $0) == focusedDisplay)
        }
    }

    public init(
        isPaused: Bool = false,
        spaces: [SpaceState] = [],
        activeSpaceIndex: Int = 0,
        shownSpaceIndices: [DisplayID: Int] = [:]
    ) {
        self.isPaused = isPaused
        self.spaces = Array(spaces.prefix(Self.spaceCount))
        self.spaces.append(contentsOf: repeatElement(SpaceState(), count: Self.spaceCount - self.spaces.count))
        self.activeSpaceIndex = min(max(activeSpaceIndex, 0), Self.spaceCount - 1)
        self.shownSpaceIndices = shownSpaceIndices.filter { (0..<Self.spaceCount).contains($0.value) }
    }

    /// Restore returning windows without undoing changes to windows already in the workspace.
    public mutating func restoreMemberships(windowIDs: Set<String>, from savedState: WorkspaceState) {
        let returningIDs = windowIDs.subtracting(spaces.flatMap(\.windowIDs))
        for index in spaces.indices {
            let savedSpace = savedState.spaces[index]
            for (offset, windowID) in savedSpace.windowIDs.enumerated() where returningIDs.contains(windowID) {
                if let savedTile = savedSpace.tileIndex(of: windowID).map({ savedSpace.tiles[$0] }),
                   savedTile.isMultiPane, spaces[index].rejoin(windowID: windowID, savedTile: savedTile) {
                    continue
                }
                // Insert before the next surviving neighbor's tile, preserving the
                // current order of windows the user has already resumed and rearranged.
                // Otherwise a returning window comes back as a tile of its own.
                let nextID = savedSpace.windowIDs.dropFirst(offset + 1)
                    .first { spaces[index].contains(windowID: $0) }
                let insertionIndex = nextID.flatMap { spaces[index].tileIndex(of: $0) }
                    ?? spaces[index].tiles.endIndex
                spaces[index].tiles.insert(
                    spaces[index].newTile(windowID: windowID, width: savedSpace.paneWidthFraction(of: windowID)),
                    at: insertionIndex
                )
            }
            if spaces[index].focusedWindowID == nil,
               let focus = savedSpace.focusedWindowID.flatMap({ spaces[index].contains(windowID: $0) ? $0 : nil })
                ?? spaces[index].tiles.first?.activeWindowID {
                spaces[index].setFocus(windowID: focus)
            }
        }
    }

    /// Reconcile against all live managed windows, including windows in other spaces.
    /// Only globally unknown windows are added: to the space shown on the display
    /// `displayOfWindow` names, else to the active space.
    public mutating func reconcile(
        windowIDs: [String],
        initialWidthFractions: [String: Double] = [:],
        displayOfWindow: ((String) -> DisplayID?)? = nil
    ) {
        let wasOccupied = !currentSpace.windowIDs.isEmpty
        let liveIDs = Set(windowIDs)
        for index in spaces.indices {
            for windowID in spaces[index].windowIDs where !liveIDs.contains(windowID) {
                spaces[index].remove(windowID: windowID)
            }
        }
        var knownIDs = Set(spaces.flatMap(\.windowIDs))
        for windowID in windowIDs where !windowID.isEmpty && knownIDs.insert(windowID).inserted {
            let space = displayOfWindow?(windowID).flatMap(shownSpaceIndex(on:)) ?? activeSpaceIndex
            spaces[space].insert(
                windowID: windowID,
                width: initialWidthFractions[windowID] ?? SpaceState.defaultWidthFraction,
                focus: true
            )
        }
        if wasOccupied && currentSpace.windowIDs.isEmpty {
            activate(spaceAt: spaceAfterActiveEmptied())
        }
    }

    /// Keeps numbered shortcuts stable; empty spaces disappear from the picker.
    /// The focused display's own occupied spaces come first, so focus stays on it.
    private func spaceAfterActiveEmptied() -> Int {
        let display = focusedDisplay
        let onDisplay = spaces.indices.filter { self.display(ofSpace: $0) == display }
        for candidates in [onDisplay, Array(spaces.indices)] {
            let occupied = candidates.filter { !spaces[$0].windowIDs.isEmpty }
            if let index = occupied.last(where: { $0 < activeSpaceIndex }) ?? occupied.first { return index }
        }
        return onDisplay.first ?? 0
    }

    /// The space focus follows when macOS focuses `windowID`: the active space
    /// when it holds the window, else the space `display` shows when that holds
    /// it, else the first space holding it.
    public func spaceIndex(followingFocusTo windowID: String, onDisplay display: DisplayID?) -> Int? {
        if currentSpace.contains(windowID: windowID) { return activeSpaceIndex }
        if let shown = display.flatMap(shownSpaceIndex(on:)), spaces[shown].contains(windowID: windowID) {
            return shown
        }
        return spaces.firstIndex { $0.contains(windowID: windowID) }
    }

    private enum CodingKeys: String, CodingKey {
        case isPaused, spaces, activeSpaceIndex, shownSpaceIndices
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isPaused: try values.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false,
            spaces: try values.decodeIfPresent([SpaceState].self, forKey: .spaces) ?? [],
            activeSpaceIndex: try values.decodeIfPresent(Int.self, forKey: .activeSpaceIndex) ?? 0,
            shownSpaceIndices: try values.decodeIfPresent([DisplayID: Int].self, forKey: .shownSpaceIndices) ?? [:]
        )
    }
}

extension Sequence where Element == SpaceState {
    /// The number of spaces that contain the window.
    public func membershipCount(of windowID: String) -> Int {
        count { $0.contains(windowID: windowID) }
    }
}
