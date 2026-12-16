import AppKit
import Carbon
import StagehandCore
import StagehandPlatform
import SwiftUI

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
