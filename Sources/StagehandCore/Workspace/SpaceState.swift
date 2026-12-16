import Foundation

public struct SpaceState: Codable, Equatable, Sendable {
    public static let minimumWidthFraction = 0.25
    public static let maximumWidthFraction = 1.0
    public static let defaultWidthFraction = 0.95
    public static let defaultWidthPresets: [Double] = [0.5, 0.75, 1.0]

    public static func normalizedWidthPresets(_ presets: [Double]) -> [Double] {
        let usable = presets.filter(\.isFinite).map { clampedWidth($0) }
        let normalized = Array(Set(usable.map { ($0 * 100).rounded() / 100 })).sorted()
        return normalized.isEmpty ? defaultWidthPresets : normalized
    }

    public internal(set) var tiles: [Tile] {
        didSet { indexMembers() }
    }
    public private(set) var windowIDs: [String] = []
    private var tileIndexByWindowID: [String: Int] = [:]
    public internal(set) var focusedWindowID: String?
    public internal(set) var displayAnchor: DisplayID?

    public init(
        windowIDs: [String] = [],
        focusedWindowID: String? = nil,
        widthFractions: [String: Double] = [:]
    ) {
        self.init(
            tiles: windowIDs.map {
                Tile(windowID: $0, widthFraction: widthFractions[$0] ?? Self.defaultWidthFraction)
            },
            focusedWindowID: focusedWindowID
        )
    }

    public init(tiles: [Tile], focusedWindowID: String? = nil, displayAnchor: DisplayID? = nil) {
        var seen = Set<String>()
        var usedIDs = Set<String>()
        var kept: [Tile] = []
        for tile in tiles {
            guard let panes = tile.panes.restricted(to: { !$0.isEmpty && seen.insert($0).inserted }) else { continue }
            let id = Self.uniqueTileID(tile.id.isEmpty ? panes.windowIDs[0] : tile.id, used: usedIDs)
            usedIDs.insert(id)
            kept.append(Tile(id: id, panes: panes, widthFraction: tile.widthFraction,
                             activeWindowID: tile.activeWindowID))
        }
        self.tiles = kept
        self.focusedWindowID = nil
        self.displayAnchor = displayAnchor
        indexMembers()
        if let focus = focusedWindowID.flatMap({ seen.contains($0) ? $0 : nil }) ?? kept.first?.activeWindowID {
            setFocus(windowID: focus)
        }
    }

    public func contains(windowID: String) -> Bool {
        tileIndexByWindowID[windowID] != nil
    }

    public func tileIndex(of windowID: String) -> Int? {
        tileIndexByWindowID[windowID]
    }

    public var focusedTileIndex: Int? {
        focusedWindowID.flatMap(tileIndex(of:))
    }

    public func tileWidthFraction(containing windowID: String) -> Double {
        tileIndex(of: windowID).map { tiles[$0].widthFraction } ?? Self.defaultWidthFraction
    }

    public func paneWidthFraction(of windowID: String) -> Double {
        tileIndex(of: windowID).map { tiles[$0].paneWidthFraction(of: windowID) } ?? Self.defaultWidthFraction
    }

    static func clampedWidth(_ value: Double) -> Double {
        guard value.isFinite else { return defaultWidthFraction }
        return min(max(value, minimumWidthFraction), maximumWidthFraction)
    }

    static func uniqueTileID(_ base: String, used: Set<String>) -> String {
        guard used.contains(base) else { return base }
        var suffix = 2
        while used.contains("\(base)#\(suffix)") { suffix += 1 }
        return "\(base)#\(suffix)"
    }

    private mutating func indexMembers() {
        var flat: [String] = []
        var index: [String: Int] = [:]
        for (tileIndex, tile) in tiles.enumerated() {
            for windowID in tile.windowIDs {
                flat.append(windowID)
                index[windowID] = tileIndex
            }
        }
        windowIDs = flat
        tileIndexByWindowID = index
    }

    mutating func setFocus(windowID: String) {
        guard let index = tileIndex(of: windowID) else { return }
        if tiles[index].activeWindowID != windowID { tiles[index].activeWindowID = windowID }
        focusedWindowID = windowID
    }

    func newTile(windowID: String, width: Double) -> Tile {
        Tile(id: Self.uniqueTileID(windowID, used: Set(tiles.map(\.id))), windowID: windowID, widthFraction: width)
    }

    private enum CodingKeys: String, CodingKey {
        case tiles, focusedWindowID, displayAnchor
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            tiles: try values.decodeIfPresent([Tile].self, forKey: .tiles) ?? [],
            focusedWindowID: try values.decodeIfPresent(String.self, forKey: .focusedWindowID),
            displayAnchor: try values.decodeIfPresent(DisplayID.self, forKey: .displayAnchor)
        )
    }
}
