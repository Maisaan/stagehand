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

/// AppKit coordinates. On a display without a camera housing, use the same
/// top-center location just below the menu bar.
struct FileExplorerPlacement {
    static let initialSize = CGSize(width: 408, height: 271)
    static let shoulder: CGFloat = 10
    static let rowHeight: CGFloat = 32
    static let rowSpacing: CGFloat = 4
    static let listTop: CGFloat = 6
    static let listBottom: CGFloat = 11
    let notch: CGRect?
    let visibleFrame: CGRect
    private let key: String
    private let defaults: UserDefaults

    init(visibleFrame: CGRect, notch: CGRect?, displayID: DisplayID?, defaults: UserDefaults = .standard) {
        self.visibleFrame = visibleFrame
        self.notch = notch
        self.defaults = defaults
        key = "fileExplorerFrame.\(displayID?.rawValue ?? "default")"
    }

    var headerHeight: CGFloat { max(42, notch?.height ?? 0) }
    var minimumWidth: CGFloat { max(300, (notch?.width ?? 0) + 216) }
    private var singleRowHeight: CGFloat { headerHeight + Self.listTop + Self.rowHeight + Self.listBottom }

    func restoredFrame() -> CGRect {
        // The old floating explorer's height becomes the scrolling limit.
        let saved = defaults.string(forKey: key).map(NSRectFromString)
        return frame(for: saved.flatMap { $0.isEmpty ? nil : $0.size } ?? Self.initialSize)
    }

    func frame(for size: CGSize) -> CGRect {
        let center = notch?.midX ?? visibleFrame.midX
        let top = notch?.maxY ?? visibleFrame.maxY - 6
        let available = 2 * min(center - visibleFrame.minX, visibleFrame.maxX - center)
        let width = min(max(minimumWidth, size.width), available - 2 * Self.shoulder)
        let height = min(max(singleRowHeight, size.height), top - visibleFrame.minY - 10)
        return CGRect(x: center - width / 2 - Self.shoulder, y: top - height,
                      width: width + 2 * Self.shoulder, height: height)
    }

    func fittedFrame(limit: CGRect, itemCount: Int) -> CGRect {
        // Keep one row for the empty state or a folder access message.
        let extraRows = CGFloat(max(0, itemCount - 1))
        let height = min(limit.height, singleRowHeight + extraRows * (Self.rowHeight + Self.rowSpacing))
        return CGRect(x: limit.minX, y: limit.maxY - height, width: limit.width, height: height)
    }

    func saveSize(of frame: CGRect) {
        let content = frame.insetBy(dx: Self.shoulder, dy: 0)
        defaults.set(NSStringFromRect(CGRect(origin: .zero, size: content.size)), forKey: key)
    }
}

@MainActor
final class FileExplorerPanel: NSPanel, NSDraggingSource {
    private var explorer: FileExplorer?
    private var outsideClick: Any?
    private var localClick: Any?
    private var reduceMotion = false
    var isOpen: Bool { explorer != nil }

    init() {
        super.init(contentRect: CGRect(origin: .zero, size: FileExplorerPlacement.initialSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isMovable = false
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

    // The header occupies the menu bar on either side of the physical camera.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func present(on screen: NSScreen, reduceMotion: Bool) {
        guard !isOpen else { return }
        let notch = NavigationHUDGeometry.cameraHousing(
            screenFrame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryLeft: screen.auxiliaryTopLeftArea, auxiliaryRight: screen.auxiliaryTopRightArea)
        let placement = FileExplorerPlacement(visibleFrame: screen.visibleFrame, notch: notch,
                                               displayID: screen.displayNumber.flatMap(DisplayID.init(displayNumber:)))
        let home = FileManager.default.homeDirectoryForCurrentUser
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? home.appending(path: "Desktop", directoryHint: .isDirectory)
        let model = FileExplorer(home: home, desktop: desktop)
        model.onDismiss = { [weak self] in self?.dismiss() }
        explorer = model
        self.reduceMotion = reduceMotion
        ignoresMouseEvents = false
        let surface = FileExplorerSurface(explorer: model, placement: placement)
        contentView = surface
        setFrame(surface.fittedFrame, display: false)
        surface.layoutSubtreeIfNeeded()
        makeKeyAndOrderFront(nil)
        if !reduceMotion { surface.transition(opening: true) }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        localClick = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if event.window !== self { self?.dismiss() }
            return event
        }
    }

    func dismiss(animated: Bool = true) {
        guard isOpen || (!animated && isVisible) else { return }
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        if let localClick { NSEvent.removeMonitor(localClick) }
        outsideClick = nil
        localClick = nil
        explorer?.onListingChange = nil
        explorer = nil
        ignoresMouseEvents = true
        if animated, !reduceMotion, let surface = contentView as? FileExplorerSurface {
            surface.transition(opening: false) { [weak self, weak surface] in
                guard let self, let surface, self.contentView === surface else { return }
                self.orderOut(nil)
                self.contentView = nil
            }
        } else {
            orderOut(nil)
            contentView = nil
        }
    }

    // Release the entire drop target immediately, even when Reduce Motion is off.
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        dismiss(animated: false)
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
