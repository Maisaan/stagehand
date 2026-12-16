import AppKit
import SwiftUI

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
