import AppKit
import Carbon
import StagehandCore
import StagehandPlatform
import SwiftUI

struct FileExplorerCorner {
    private let frame: CGRect

    init(screenFrame: CGRect) {
        frame = CGRect(x: screenFrame.minX, y: screenFrame.minY, width: 3, height: 4)
    }

    func matches(_ point: CGPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        frame.contains(point) && modifiers.intersection([.control, .option, .command, .shift]) == [.control, .option]
    }
}

/// Store offsets from the usable bottom-left corner so moving a display or
/// changing the Dock doesn't strand the explorer on a different screen.
struct FileExplorerPlacement {
    static let initialSize = CGSize(width: 370, height: 268)
    static let minimumSize = CGSize(width: 260, height: 160)
    static let inset: CGFloat = 10
    let bounds: CGRect
    private let key: String
    private let defaults: UserDefaults

    init(visibleFrame: CGRect, displayID: DisplayID?, defaults: UserDefaults = .standard) {
        bounds = visibleFrame.insetBy(dx: Self.inset, dy: Self.inset)
        key = "fileExplorerFrame.\(displayID?.rawValue ?? "default")"
        self.defaults = defaults
    }

    func restoredFrame(atCorner: Bool) -> CGRect {
        if let saved = defaults.string(forKey: key) {
            let relative = NSRectFromString(saved)
            if !relative.isEmpty {
                return fitted(relative.offsetBy(dx: bounds.minX, dy: bounds.minY))
            }
        }
        let size = Self.initialSize
        let center = CGPoint(x: (bounds.midX - size.width / 2).rounded(),
                             y: (bounds.midY - size.height / 2).rounded())
        return fitted(CGRect(origin: atCorner ? bounds.origin : center, size: size))
    }

    func fitted(_ frame: CGRect) -> CGRect {
        let width = min(bounds.width, max(Self.minimumSize.width, frame.width))
        let height = min(bounds.height, max(Self.minimumSize.height, frame.height))
        return CGRect(x: min(max(bounds.minX, frame.minX), bounds.maxX - width),
                      y: min(max(bounds.minY, frame.minY), bounds.maxY - height),
                      width: width, height: height)
    }

    func save(_ frame: CGRect) {
        let relative = frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        defaults.set(NSStringFromRect(relative), forKey: key)
    }

    static func snappedOrigin(_ origin: CGPoint, visibleFrame: CGRect) -> CGPoint {
        let anchor = visibleFrame.insetBy(dx: inset, dy: inset).origin
        let distance: CGFloat = 14
        return CGPoint(x: abs(origin.x - anchor.x) <= distance ? anchor.x : origin.x,
                       y: abs(origin.y - anchor.y) <= distance ? anchor.y : origin.y)
    }
}

@MainActor
final class FileExplorerPanel: NSPanel, NSDraggingSource, NSWindowDelegate {
    private var explorer: FileExplorer?
    private var outsideClick: Any?
    private var localClick: Any?

    init() {
        super.init(contentRect: CGRect(origin: .zero, size: FileExplorerPlacement.initialSize),
                   styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        delegate = self
        contentMinSize = FileExplorerPlacement.minimumSize
        isMovableByWindowBackground = false
        isOpaque = false
        backgroundColor = .clear
        appearance = NSAppearance(named: .darkAqua)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .popUpMenu
        animationBehavior = .none
        collectionBehavior = [.transient, .fullScreenNone, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private func placement(on screen: NSScreen) -> FileExplorerPlacement {
        FileExplorerPlacement(visibleFrame: screen.visibleFrame,
                              displayID: screen.displayNumber.flatMap(DisplayID.init(displayNumber:)))
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        finishAdjustment()
    }

    func finishAdjustment(resetToCorner: Bool = false) {
        guard let screen else { return }
        let placement = placement(on: screen)
        let proposed = resetToCorner ? CGRect(origin: placement.bounds.origin, size: frame.size) : frame
        let target = placement.fitted(proposed)
        if target != frame { setFrame(target, display: true) }
        placement.save(target)
    }

    func present(on screen: NSScreen, atCorner: Bool) {
        guard !isVisible else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? home.appending(path: "Desktop", directoryHint: .isDirectory)
        let model = FileExplorer(home: home, desktop: desktop)
        model.onDismiss = { [weak self] in self?.dismiss() }
        explorer = model
        let hosting = FirstMouseHostingView(rootView: FileExplorerView(explorer: model))
        hosting.sizingOptions = []
        contentView = hosting
        setFrame(placement(on: screen).restoredFrame(atCorner: atCorner), display: false)
        makeKeyAndOrderFront(nil)
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        localClick = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if event.window !== self { self?.dismiss() }
            return event
        }
    }

    func dismiss() {
        guard explorer != nil else { return }
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        if let localClick { NSEvent.removeMonitor(localClick) }
        outsideClick = nil
        localClick = nil
        explorer = nil
        orderOut(nil)
        contentView = nil
    }

    // The panel outlives its rows, including when the source row disappears mid-drag.
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        dismiss()
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    override func sendEvent(_ event: NSEvent) {
        guard let explorer, event.type == .keyDown,
              event.modifierFlags.intersection([.control, .command, .option]).isEmpty,
              (firstResponder as? NSTextView)?.hasMarkedText() != true else {
            super.sendEvent(event)
            return
        }
        switch Int(event.keyCode) {
        case kVK_Escape:
            if explorer.searching { explorer.endSearch() } else { dismiss() }
        case kVK_Delete where !explorer.searching:
            if let parent = explorer.path.dropLast().last { explorer.go(to: parent) }
        case kVK_UpArrow: explorer.moveSelection(by: -1)
        case kVK_DownArrow: explorer.moveSelection(by: 1)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let item = explorer.items.first(where: { $0.url == explorer.selection }) { explorer.activate(item) }
        default:
            if !explorer.searching, let text = event.characters, !text.isEmpty,
               text.allSatisfy({ $0.isLetter || $0.isNumber || $0.isPunctuation || $0.isSymbol }) {
                explorer.searching = true
                explorer.query = text
            } else {
                super.sendEvent(event)
            }
        }
    }
}

/// Only the gap in the header moves the panel. The path, search field and file
/// rows keep their own mouse handling, including while the panel is inactive.
struct FileExplorerGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ view: GripView, context: Context) {}

    final class GripView: NSView {
        private var grabOffset: CGPoint?
        private var moved = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            moved = false
            if event.clickCount == 2 {
                grabOffset = nil
                (window as? FileExplorerPanel)?.finishAdjustment(resetToCorner: true)
            } else {
                grabOffset = event.locationInWindow
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let grabOffset else { return }
            let point = window.convertPoint(toScreen: event.locationInWindow)
            var origin = CGPoint(x: point.x - grabOffset.x, y: point.y - grabOffset.y)
            if let screen = window.screen {
                origin = FileExplorerPlacement.snappedOrigin(origin, visibleFrame: screen.visibleFrame)
            }
            if origin != window.frame.origin {
                moved = true
                window.setFrameOrigin(origin)
            }
        }

        override func mouseUp(with event: NSEvent) {
            grabOffset = nil
            if moved { (window as? FileExplorerPanel)?.finishAdjustment() }
        }
    }
}

/// Use a real file URL on the dragging pasteboard. A folder click navigates only on
/// mouse-up, so the same press can instead drag the folder into another app.
struct FileDragSource: NSViewRepresentable {
    let url: URL
    let onClick: (Int) -> Void

    func makeNSView(context: Context) -> DragView { DragView(source: self) }
    func updateNSView(_ view: DragView, context: Context) { view.source = self }

    final class DragView: NSView {
        var source: FileDragSource
        private var press: CGPoint?

        init(source: FileDragSource) {
            self.source = source
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) { press = event.locationInWindow }

        override func mouseUp(with event: NSEvent) {
            defer { press = nil }
            if press != nil, bounds.contains(convert(event.locationInWindow, from: nil)) {
                source.onClick(event.clickCount)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            let location = event.locationInWindow
            guard let panel = window as? FileExplorerPanel, let press,
                  hypot(press.x - location.x, press.y - location.y) >= 3 else { return }
            self.press = nil
            let item = NSDraggingItem(pasteboardWriter: source.url as NSURL)
            let point = convert(location, from: nil)
            item.setDraggingFrame(CGRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
                                  contents: NSWorkspace.shared.icon(forFile: source.url.path))
            beginDraggingSession(with: [item], event: event, source: panel)
        }
    }
}
