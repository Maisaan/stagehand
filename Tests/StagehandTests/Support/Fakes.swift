import AppKit
import StagehandCore
@testable import Stagehand
@testable import StagehandPlatform
import StagehandTestSupport

/// The left button and the drag pasteboard, as PointerDragTracker sees them.
@MainActor
final class FakePointer {
    var buttonDown = false
    var dragChangeCount = 10
    lazy var tracker = PointerDragTracker(buttonDown: { [unowned self] in buttonDown },
                                          dragChangeCount: { [unowned self] in dragChangeCount })

    /// Holds the button over another app and starts a drag session.
    func beginDragAndDrop() {
        buttonDown = true
        tracker.pressBegan(in: .otherApp)
        dragChangeCount += 1
    }

    /// Holds the button over another app without a drag session: a title-bar drag.
    func beginWindowDrag() {
        buttonDown = true
        tracker.pressBegan(in: .otherApp)
    }

    func release() {
        buttonDown = false
        tracker.pressEnded()
    }
}

@MainActor
final class FakeInput: InputControlling {
    var onAction: ((NavigationAction) -> Void)?
    var onGesture: ((GestureNavigationEvent) -> Void)?
    var onStatusChange: (() -> Void)?
    var onDropCheckRequested: (() -> Void)?
    var gesturesEnabled = false
    var shortcutSwipesEnabled = false
    var reverseShortcutSwipeDirection = true
    var issues: [String] = []
    func start() {}
    func stop() {}
    func setShortcutBindings(_ bindings: [ShortcutBinding]) {}
    func setShortcutCaptureActive(_ active: Bool) {}
    func takePendingGestureCompletion() -> GestureNavigationCompletion? { nil }
    func cancelGestureSequence() {}
}

@MainActor
final class FakeEmptySpace: EmptySpaceKeyboardHolding {
    var activationRefused = false
    private(set) var isFocused = false
    /// Stagehand taking the keyboard leaves no app window focused.
    weak var windows: FakeWindowSystem?
    func takeKeyboard(on frame: CGRect) async -> KeyboardHolderFocus {
        isFocused = !activationRefused
        if isFocused { windows?.clearFocus() }
        return KeyboardHolderFocus(applicationActive: isFocused, windowKey: isFocused)
    }
    func release() { isFocused = false }
}

/// Records what the app bar and border would show without opening windows.
@MainActor
final class FakeOverlays: NavigationPresenting {
    var onFocusWindow: ((String, Int?) -> Void)?
    var onSelectSpace: ((Int) -> Void)?
    var onShareWindow: ((String, Int) -> Void)?
    var onRemoveWindow: ((String, Int?) -> Void)?
    var navigationDisplays: (() -> [NavigationDisplay])?
    private(set) var navigationShown = 0
    var spaceBorderColor: ((Int) -> NSColor)?
    var canRevealNavigation: (() -> Bool)?
    var pointerCarriesDrop: (() -> Bool)?
    var onPointerMoved: (() -> Void)?
    private(set) var shortcutHintToggles = 0
    private(set) var warnings: [String] = []
    private(set) var borderFrame: CGRect?
    private(set) var borderSheet: CGRect?
    private(set) var borderSheetInfo: FocusOutlineGeometry.Sheet?
    var suspensions = 0
    /// Each time the border appeared (true) or disappeared (false).
    var borderVisibility: [Bool] = []

    func setBorderColor(_ color: NSColor) {}
    func updateBorder(frame: CGRect, sheet: FocusOutlineGeometry.Sheet?, visible: Bool, cornerRadius: CGFloat,
                      focusChanged: Bool, raiseBorder: Bool) {
        if visible != (borderFrame != nil) { borderVisibility.append(visible) }
        borderFrame = visible ? frame : nil
        borderSheet = visible ? sheet?.frame : nil
        borderSheetInfo = visible ? sheet : nil
    }
    func showNavigation(state: WorkspaceState, windows: [WindowRecord]) { navigationShown += 1 }
    func updateNavigation(state: WorkspaceState, windows: [WindowRecord]) {}
    private(set) var lastDesktopCardSettle: WorkspaceState?
    func settleDesktopCards(state: WorkspaceState) { lastDesktopCardSettle = state }
    func refreshDesktopCardColors() {}
    func showWarning(_ message: String) { warnings.append(message) }
    private(set) var notices: [String] = []
    func showNotice(_ message: String) { notices.append(message) }
    func setShortcutHints(_ bindings: [ShortcutBinding], swipeTip: String?) {}
    var fileExplorerHotCornerEnabled = false
    var fileExplorerToggles = 0
    var fileExplorerRequiresNotchHover = false
    func toggleFileExplorer(requiresNotchHover: Bool) {
        fileExplorerRequiresNotchHover = requiresNotchHover
        fileExplorerToggles += 1
    }
    func toggleShortcutHints() { shortcutHintToggles += 1 }
    func hide() {
        if borderFrame != nil { borderVisibility.append(false) }
        borderFrame = nil
    }
    func suspend() {
        suspensions += 1
        hide()
    }
}

/// Records the placeholders the model shows without opening panels.
@MainActor
final class FakePlaceholders: ContestedPlaceholderPresenting {
    var onClick: ((String, DisplayID) -> Void)?
    private(set) var shown: [ContestedPlaceholder] = []
    private(set) var calls = 0

    func show(_ placeholders: [ContestedPlaceholder]) {
        calls += 1
        shown = placeholders
    }

    func move(_ frames: [String: CGRect], on display: DisplayID) {
        calls += 1
        for index in shown.indices where shown[index].display == display {
            if let frame = frames[shown[index].windowID] { shown[index].frame = frame }
        }
    }

    func hide() {
        calls += 1
        shown = []
    }

    func frame(of windowID: String, on display: DisplayID) -> CGRect? {
        shown.first { $0.windowID == windowID && $0.display == display }?.frame
    }

    func click(_ windowID: String, on display: DisplayID) { onClick?(windowID, display) }
}

/// Finishes every ribbon animation immediately, as with Reduce Motion.
final class ImmediateFrameDriver: RibbonFrameDriving {
    private(set) var displays: [CGDirectDisplayID] = []
    func start(display: CGDirectDisplayID, onFrame: @escaping (TimeInterval) -> Void) -> Bool {
        displays.append(display)
        return false
    }
    func stop() {}
}

/// Starts but never ticks, so a slide stays in flight until it is cancelled or its watchdog fires.
final class HeldFrameDriver: RibbonFrameDriving {
    func start(display: CGDirectDisplayID, onFrame: @escaping (TimeInterval) -> Void) -> Bool { true }
    func stop() {}
}
