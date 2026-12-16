import StagehandCore

/// Keyboard shortcuts and trackpad gestures, as used by the model.
@MainActor
public protocol InputControlling: AnyObject {
    var onAction: ((NavigationAction) -> Void)? { get set }
    var onGesture: ((GestureNavigationEvent) -> Void)? { get set }
    var onStatusChange: (() -> Void)? { get set }
    var onDropCheckRequested: (() -> Void)? { get set }
    var gesturesEnabled: Bool { get set }
    var shortcutSwipesEnabled: Bool { get set }
    var reverseShortcutSwipeDirection: Bool { get set }
    var issues: [String] { get }
    func start()
    func stop()
    func setShortcutBindings(_ bindings: [ShortcutBinding])
    func setShortcutCaptureActive(_ active: Bool)
    func takePendingGestureCompletion() -> GestureNavigationCompletion?
    func cancelGestureSequence()
}

extension InputController: InputControlling {}

