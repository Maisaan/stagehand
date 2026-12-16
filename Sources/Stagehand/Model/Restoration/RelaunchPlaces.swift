import Foundation
import StagehandCore
import StagehandPlatform

struct RelaunchPlaces {
    struct DepartedWindow: Equatable {
        let id: String
        let title: String
        let layout: WorkspaceState
        let preferredHeight: CGFloat?
        var quitLayout: WorkspaceState?
    }

    struct Placement: Equatable {
        let windowID: String
        let departedWindowID: String
        let spaceIndices: [Int]
        let openedSpaceIndices: [Int]
        let preferredHeight: CGFloat?
    }

    static let quitInterval: TimeInterval = 10
    static let claimInterval: TimeInterval = 15

    private struct Leaving {
        let pid: Int32
        let bundleIdentifier: String
        let window: DepartedWindow
        let leftAt: Date
    }

    private struct Departure {
        let pid: Int32
        var windows: [DepartedWindow]
        var returnedIDs: [String: String] = [:]
        var claimant: Int32?
        var claimEnds: Date?
    }

    private var leaving: [Leaving] = []
    private var departures: [String: Departure] = [:]

    var rememberedBundleIdentifiers: Set<String> { Set(departures.keys) }

    mutating func windowsLeft(_ windows: [WindowRecord], layout: WorkspaceState,
                              preferredHeights: [String: CGFloat], at now: Date) {
        guard !windows.isEmpty || !leaving.isEmpty else { return }
        leaving.removeAll { now.timeIntervalSince($0.leftAt) > Self.quitInterval }
        let memberIDs = Set(layout.spaces.flatMap(\.windowIDs))
        for window in windows where !window.bundleIdentifier.isEmpty && memberIDs.contains(window.id) {
            leaving.removeAll { $0.window.id == window.id }
            leaving.append(Leaving(
                pid: window.pid,
                bundleIdentifier: window.bundleIdentifier,
                window: DepartedWindow(id: window.id, title: window.title, layout: layout,
                                       preferredHeight: preferredHeights[window.id]),
                leftAt: now
            ))
        }
    }

    @discardableResult
    mutating func applicationTerminated(pid: Int32, at now: Date) -> (bundleIdentifier: String, count: Int)? {
        let quitting = leaving.filter { $0.pid == pid && now.timeIntervalSince($0.leftAt) <= Self.quitInterval }
        leaving.removeAll { $0.pid == pid }
        guard let bundleIdentifier = quitting.first?.bundleIdentifier else { return nil }
        let quitLayout = quitting.first?.window.layout
        let windows = quitting.filter { $0.bundleIdentifier == bundleIdentifier }.map { leaving in
            var window = leaving.window
            window.quitLayout = quitLayout
            return window
        }.sorted { Self.ribbonOrder($0) < Self.ribbonOrder($1) }
        departures[bundleIdentifier] = Departure(pid: pid, windows: windows)
        return (bundleIdentifier, windows.count)
    }

    mutating func forgetPlaces(ofAppsOpening windows: [WindowRecord], in state: WorkspaceState) -> [String] {
        let members = Set(state.spaces.flatMap(\.windowIDs))
        let opening = Set(windows.filter { !members.contains($0.id) }.map(\.bundleIdentifier))
        let forgotten = departures.keys.filter(opening.contains).sorted()
        for bundleIdentifier in forgotten { departures[bundleIdentifier] = nil }
        return forgotten
    }

    mutating func place(_ windows: [WindowRecord], state: inout WorkspaceState,
                        restoration: inout WorkspaceRestoration, at now: Date) -> [Placement] {
        departures = departures.filter { _, departure in
            departure.claimEnds.map { now <= $0 } ?? true
        }
        guard !departures.isEmpty else { return [] }
        var placements: [Placement] = []
        for window in windows {
            let members = Set(state.spaces.flatMap(\.windowIDs))
            guard !members.contains(window.id),
                  var departure = departures[window.bundleIdentifier],
                  departure.pid != window.pid,
                  departure.claimant.map({ $0 == window.pid }) ?? true,
                  let match = departure.windows.firstIndex(where: { !window.title.isEmpty && $0.title == window.title })
                    ?? departure.windows.indices.first else { continue }
            let departed = departure.windows[match]
            let (spaces, opened) = Self.place(window.id, as: departed, returnedIDs: departure.returnedIDs,
                                              state: &state, restoration: &restoration)
            guard !spaces.isEmpty else { continue }
            departure.windows.remove(at: match)
            departure.returnedIDs[departed.id] = window.id
            departure.claimant = window.pid
            departure.claimEnds = departure.claimEnds ?? now.addingTimeInterval(Self.claimInterval)
            departures[window.bundleIdentifier] = departure.windows.isEmpty ? nil : departure
            placements.append(Placement(windowID: window.id, departedWindowID: departed.id,
                                        spaceIndices: spaces, openedSpaceIndices: opened,
                                        preferredHeight: departed.preferredHeight))
        }
        return placements
    }

    private static func ribbonOrder(_ window: DepartedWindow) -> RibbonOrder {
        guard let space = window.layout.spaces.firstIndex(where: { $0.windowIDs.contains(window.id) }),
              let position = window.layout.spaces[space].windowIDs.firstIndex(of: window.id) else {
            return RibbonOrder(space: .max, position: .max)
        }
        return RibbonOrder(space: space, position: position)
    }

    private struct RibbonOrder: Comparable {
        let space: Int
        let position: Int
        static func < (lhs: Self, rhs: Self) -> Bool { (lhs.space, lhs.position) < (rhs.space, rhs.position) }
    }

    private static func place(_ windowID: String, as departed: DepartedWindow, returnedIDs: [String: String],
                              state: inout WorkspaceState,
                              restoration: inout WorkspaceRestoration) -> (joined: [Int], opened: [Int]) {
        let resolve = { (id: String) in returnedIDs[id] ?? id }
        var joined: [Int] = []
        var opened: [Int] = []
        for savedIndex in departed.layout.spaces.indices {
            let savedSpace = departed.layout.spaces[savedIndex]
            guard let savedPosition = savedSpace.windowIDs.firstIndex(of: departed.id) else { continue }
            let neighbors = savedSpace.windowIDs.map(resolve)
            let target: Int
            if let existing = bestSpace(containing: neighbors, in: state, near: savedIndex, excluding: windowID) {
                target = existing
            } else if let (index, isNew) = openSpace(for: savedIndex, from: departed.layout, resolve: resolve,
                                                     state: &state, restoration: &restoration) {
                target = index
                if isNew {
                    joined = joined.map { $0 >= index ? $0 + 1 : $0 }
                    opened.append(index)
                }
            } else {
                continue
            }
            let space = state.spaces[target]
            guard !space.contains(windowID: windowID) else { continue }
            if let savedTile = multiPaneTile(of: departed, in: savedSpace),
               state.rejoin(windowID: windowID,
                            savedTile: Tile(id: savedTile.id,
                                            panes: savedTile.panes.mapWindowIDs {
                                                $0 == departed.id ? windowID : resolve($0)
                                            },
                                            widthFraction: savedTile.widthFraction),
                            inSpace: target) {
                joined.append(target)
                continue
            }
            let earlier = neighbors[..<savedPosition].reversed().first { space.contains(windowID: $0) }
            let later = neighbors[(savedPosition + 1)...].first { space.contains(windowID: $0) }
            let position = earlier.flatMap { space.tileIndex(of: $0) }.map { $0 + 1 }
                ?? later.flatMap { space.tileIndex(of: $0) }
                ?? space.tiles.endIndex
            if state.insert(windowID: windowID, inSpace: target, at: position,
                            width: savedSpace.paneWidthFraction(of: departed.id)) {
                joined.append(target)
            }
        }
        return (joined, opened)
    }

    private static func multiPaneTile(of departed: DepartedWindow, in savedSpace: SpaceState) -> Tile? {
        var candidates = [savedSpace]
        if let quitLayout = departed.quitLayout {
            let members = Set(savedSpace.windowIDs)
            if let before = quitLayout.spaces.filter({ $0.contains(windowID: departed.id) })
                .max(by: { $0.windowIDs.count(where: members.contains) < $1.windowIDs.count(where: members.contains) }) {
                candidates.insert(before, at: 0)
            }
        }
        for space in candidates {
            if let tile = space.tileIndex(of: departed.id), space.tiles[tile].isMultiPane {
                return space.tiles[tile]
            }
        }
        return nil
    }

    private static func bestSpace(containing ids: [String], in state: WorkspaceState,
                                  near savedIndex: Int, excluding windowID: String) -> Int? {
        let wanted = Set(ids).subtracting([windowID])
        let scored = state.spaces.indices.map { index in
            (index, state.spaces[index].windowIDs.count(where: wanted.contains))
        }.filter { $0.1 > 0 }
        return scored.max { lhs, rhs in
            lhs.1 != rhs.1 ? lhs.1 < rhs.1 : abs(lhs.0 - savedIndex) > abs(rhs.0 - savedIndex)
        }?.0
    }

    private static func openSpace(for savedIndex: Int, from layout: WorkspaceState, resolve: (String) -> String,
                                  state: inout WorkspaceState,
                                  restoration: inout WorkspaceRestoration) -> (index: Int, isNew: Bool)? {
        let resolved = layout.spaces.map { $0.windowIDs.map(resolve) }
        let current = state
        let find = { (savedSpace: Int) in
            bestSpace(containing: resolved[savedSpace], in: current, near: savedSpace, excluding: "")
        }
        var found: Int?
        for savedSpace in (0..<savedIndex).reversed() {
            if let before = find(savedSpace) { found = before + 1; break }
        }
        if found == nil {
            for savedSpace in (savedIndex + 1)..<layout.spaces.count {
                if let after = find(savedSpace) { found = after; break }
            }
        }
        guard let index = found else { return nil }
        guard state.spaces.indices.contains(index) else { return nil }
        if state.spaces[index].windowIDs.isEmpty { return (index, false) }
        return restoration.openSpace(state: &state, at: index) ? (index, true) : nil
    }
}
