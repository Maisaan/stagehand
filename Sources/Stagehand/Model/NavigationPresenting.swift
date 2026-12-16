import AppKit
import StagehandCore
import StagehandPlatform

struct NavigationDisplay: Equatable {
    let id: DisplayID
    let number: CGDirectDisplayID
    let spaceIndex: Int
    let isFocused: Bool
}

@MainActor
protocol NavigationPresenting: AnyObject {
    var onFocusWindow: ((String, Int?) -> Void)? { get set }
    var onSelectSpace: ((Int) -> Void)? { get set }
    var onShareWindow: ((String, Int) -> Void)? { get set }
    var onRemoveWindow: ((String, Int?) -> Void)? { get set }
    var navigationDisplays: (() -> [NavigationDisplay])? { get set }
    var spaceBorderColor: ((Int) -> NSColor)? { get set }
    var canRevealNavigation: (() -> Bool)? { get set }
    var pointerCarriesDrop: (() -> Bool)? { get set }
    var onPointerMoved: (() -> Void)? { get set }

    func setBorderColor(_ color: NSColor)
    func updateBorder(frame: CGRect, sheet: FocusOutlineGeometry.Sheet?, visible: Bool, cornerRadius: CGFloat,
                      focusChanged: Bool, raiseBorder: Bool)
    func showNavigation(state: WorkspaceState, windows: [WindowRecord])
    func updateNavigation(state: WorkspaceState, windows: [WindowRecord])
    func settleDesktopCards(state: WorkspaceState)
    func refreshDesktopCardColors()
    func showWarning(_ message: String)
    func showNotice(_ message: String)
    func setShortcutHints(_ bindings: [ShortcutBinding], swipeTip: String?)
    var fileExplorerHotCornerEnabled: Bool { get set }
    func toggleFileExplorer(requiresNotchHover: Bool)
    func toggleShortcutHints()
    func hide()
    func suspend()
}

extension NavigationPresenting {
    func updateBorder(frame: CGRect, visible: Bool) {
        updateBorder(frame: frame, sheet: nil, visible: visible,
                     cornerRadius: WindowCornerRadius.displayedRadius(nil, window: frame),
                     focusChanged: false, raiseBorder: false)
    }
}

extension NavigationOverlays: NavigationPresenting {}
