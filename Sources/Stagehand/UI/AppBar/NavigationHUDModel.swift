import AppKit
import StagehandCore
import StagehandPlatform

/// What the app bar lists: the focused space with the focused display's picker, or the
/// space another display shows with that display's picker.
struct NavigationHUDContent {
    let spaceIndex: Int
    let availableSpaceIndices: [Int]
    let space: SpaceState

    init(state: WorkspaceState, otherSpaceIndex: Int?, display: DisplayID?) {
        if let otherSpaceIndex, let display, state.spaces.indices.contains(otherSpaceIndex) {
            spaceIndex = otherSpaceIndex
            availableSpaceIndices = state.displayedSpaceIndices(on: display)
        } else {
            spaceIndex = state.activeSpaceIndex
            availableSpaceIndices = state.displayedSpaceIndices
        }
        space = state.spaces[spaceIndex]
    }
}

/// One ribbon tile in the app bar: a lone window, or a multi-pane tile's windows in reading order.
struct AppBarTile: Equatable, Identifiable {
    let id: String
    let windows: [WindowRecord]
}

@MainActor
final class NavigationHUDModel: ObservableObject {

    @Published var space = 1
    @Published var windows: [WindowRecord] = []
    /// `windows` grouped by ribbon tile, so a multi-pane tile shows as one group.
    @Published var tiles: [AppBarTile] = []
    @Published var focusedID: String?
    @Published var warning: String?
    /// The message is a note, such as a refused tile change, rather than a warning.
    @Published var warningIsNotice = false
    @Published var reduceMotion = false
    @Published var attachedToNotch = false
    @Published var spaces: [SpaceState] = []
    @Published var availableSpaceIndices: [Int] = []
    @Published var showingSpaces = false
    @Published var appBarColor = BorderView.defaultColor
    @Published private(set) var animatesFocusIndicator = false
    let animationConfiguration = RibbonAnimationConfiguration.default
    let interfaceAnimationConfiguration = InterfaceAnimationConfiguration.default
    var onFocusWindow: ((String) -> Void)?
    var onSelectSpace: ((Int) -> Void)?
    var onShareWindow: ((String, Int) -> Void)?
    var onRemoveWindow: ((String) -> Void)?
    var onContentChange: (() -> Void)?
    private var lastFocusChange: TimeInterval?

    var displayedItemCount: Int { showingSpaces ? availableSpaceIndices.count : windows.count }
    var focusedWindowLabel: String {
        guard let window = windows.first(where: { $0.id == focusedID }) else { return "No windows" }
        let title = Self.displayTitle(for: window)
        let repeatsAppName = title.caseInsensitiveCompare(window.appName) == .orderedSame
        return title.isEmpty || repeatsAppName ? window.appName : "\(window.appName) - \(title)"
    }
    private static let workspaceTitledEditors: Set<String> = [
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.exafunction.windsurf",
    ]
    /// VS Code-family editors title windows "file — workspace"; keep only the workspace.
    static func displayTitle(for window: WindowRecord) -> String {
        guard workspaceTitledEditors.contains(window.bundleIdentifier),
              let workspace = window.title.components(separatedBy: " — ").last else { return window.title }
        return workspace
    }

    /// The app bar's groups: each tile's windows in reading order, leaving out
    /// windows without a record and tiles left empty by that.
    nonisolated static func tiles(of space: SpaceState, records: [String: WindowRecord]) -> [AppBarTile] {
        space.tiles.compactMap { tile in
            let windows = tile.windowIDs.compactMap { records[$0] }
            return windows.isEmpty ? nil : AppBarTile(id: tile.id, windows: windows)
        }
    }

    func setFocusedID(
        _ id: String?,
        animate: Bool,
        at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard focusedID != id else { return }
        if animate {
            animatesFocusIndicator = lastFocusChange.map {
                timestamp - $0 >= animationConfiguration.duration
            } ?? true
            lastFocusChange = timestamp
        } else {
            animatesFocusIndicator = false
            lastFocusChange = nil
        }
        focusedID = id
    }

    func toggleSpaces() {
        showingSpaces.toggle()
        onContentChange?()
    }

    func selectWindow(id: String) {
        guard windows.contains(where: { $0.id == id }) else { return }
        onFocusWindow?(id)
        onContentChange?()
    }

    func selectSpace(index: Int) {
        guard availableSpaceIndices.contains(index) else { return }
        showingSpaces = false
        onSelectSpace?(index)
        onContentChange?()
    }

    func shareDestinations(for windowID: String) -> [Int] {
        guard windows.contains(where: { $0.id == windowID }) else { return [] }
        return spaces.indices.filter { !spaces[$0].windowIDs.contains(windowID) }
    }

    func canRemoveFromCurrentSpace(windowID: String) -> Bool {
        spaces.indices.contains(space - 1) &&
            spaces[space - 1].windowIDs.contains(windowID) &&
            spaces.membershipCount(of: windowID) > 1
    }

    func shareWindow(id: String, withSpace index: Int) {
        guard shareDestinations(for: id).contains(index) else { return }
        onShareWindow?(id, index)
        onContentChange?()
    }

    func removeWindowFromCurrentSpace(id: String) {
        guard canRemoveFromCurrentSpace(windowID: id) else { return }
        onRemoveWindow?(id)
        onContentChange?()
    }
}
