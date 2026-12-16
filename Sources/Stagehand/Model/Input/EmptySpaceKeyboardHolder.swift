import AppKit
import StagehandPlatform

struct KeyboardHolderFocus: Equatable {
    let applicationActive: Bool
    let windowKey: Bool
    var isConfirmed: Bool { applicationActive && windowKey }
}

/// Owns the keyboard on an empty space so typing cannot reach a parked app's window.
@MainActor
protocol EmptySpaceKeyboardHolding: AnyObject {
    var isFocused: Bool { get }
    func takeKeyboard(on frame: CGRect) async -> KeyboardHolderFocus
    func release()
}

/// An invisible 1-point window that keeps Stagehand active and key on an empty space.
/// Clicks pass through to the desktop; typing and command keys go nowhere.
@MainActor
final class EmptySpaceKeyboardHolder: EmptySpaceKeyboardHolding {
    private let window: NSWindow = {
        let window = KeyboardSinkWindow(contentRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                                        styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.transient, .ignoresCycle]
        return window
    }()

    private static let focusDeadline = Duration.milliseconds(180)
    private static let focusPollInterval = Duration.milliseconds(8)

    private var focus: KeyboardHolderFocus {
        KeyboardHolderFocus(applicationActive: NSApp.isActive, windowKey: window.isKeyWindow)
    }

    var isFocused: Bool { focus.isConfirmed }

    func takeKeyboard(on frame: CGRect) async -> KeyboardHolderFocus {
        guard let primary = NSScreen.screens.first else { return focus }
        window.setFrameOrigin(AccessibilityCoordinates.flipped(frame, primaryTop: primary.frame.maxY).origin)
        MainThreadActivity.during("emptySpaceWindow orderFront") {
            OwnApplication.activate()
            window.makeKeyAndOrderFront(nil)
        }
        let deadline = ContinuousClock.now.advanced(by: Self.focusDeadline)
        repeat {
            guard !Task.isCancelled else { return focus }
            if focus.isConfirmed { return focus }
            do { try await Task.sleep(for: Self.focusPollInterval) } catch { return focus }
        } while ContinuousClock.now < deadline
        return focus
    }

    func release() { MainThreadActivity.during("emptySpaceWindow orderOut") { window.orderOut(nil) } }
}

private final class KeyboardSinkWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func keyDown(with event: NSEvent) {}
    // Stagehand's menu would otherwise act on ⌘Q, ⌘, and Edit keys typed on an empty space.
    override func performKeyEquivalent(with event: NSEvent) -> Bool { true }
}
