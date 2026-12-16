import AppKit
import QuartzCore
import SwiftUI

/// Clipping the content keeps icons and text at their native size as the
/// silhouette expands from the camera.
@MainActor
final class FileExplorerSurface: NSView {
    private let placement: FileExplorerPlacement
    private let hosting: FirstMouseHostingView<FileExplorerView>
    private let silhouette = CAShapeLayer()
    private let shoulder = FileExplorerPlacement.shoulder
    private var limit: CGRect
    private var resize: (start: CGPoint, size: CGSize, side: CGFloat, bottom: Bool)?

    init(explorer: FileExplorer, placement: FileExplorerPlacement) {
        self.placement = placement
        limit = placement.restoredFrame()
        hosting = FirstMouseHostingView(rootView: FileExplorerView(
            explorer: explorer, notchWidth: placement.notch?.width ?? 0, headerHeight: placement.headerHeight))
        hosting.sizingOptions = []
        super.init(frame: CGRect(origin: .zero, size: limit.size))
        wantsLayer = true
        layer?.mask = silhouette
        hosting.wantsLayer = true
        addSubview(hosting)
        explorer.onListingChange = { [weak self] in
            guard let self, resize == nil else { return }
            showFrame(fittedFrame)
        }
    }

    required init?(coder: NSCoder) { nil }

    var fittedFrame: CGRect {
        placement.fittedFrame(limit: limit, itemCount: hosting.rootView.explorer.items.count)
    }

    private func showFrame(_ frame: CGRect) {
        guard let window, frame != window.frame else { return }
        window.setFrame(frame, display: true)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        dirtyRect.fill()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hosting.frame = bounds.insetBy(dx: shoulder, dy: 0)
        let resized = silhouette.frame != bounds
        silhouette.frame = bounds
        silhouette.path = path(expanded: true)
        // The directory can finish loading mid-expansion. Keep the original
        // animation clock but redraw both endpoints in the new coordinates.
        if resized, let opening = silhouette.animation(forKey: "opening")?.copy() as? CABasicAnimation {
            opening.fromValue = path(expanded: false)
            opening.toValue = silhouette.path
            silhouette.add(opening, forKey: "opening")
        }
        CATransaction.commit()
    }

    private func path(expanded: Bool) -> CGPath {
        let width = expanded ? bounds.width - 2 * shoulder : placement.notch?.width ?? 120
        let height = expanded ? bounds.height : placement.notch?.height ?? 1
        let left = bounds.midX - width / 2, right = bounds.midX + width / 2
        let top = bounds.maxY, bottom = top - height
        let radius = min(expanded ? 21 : 12, height / 2)
        let lip = placement.notch == nil ? 0 : min(shoulder, height / 2)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: left - lip, y: top))
        p.addQuadCurve(to: CGPoint(x: left, y: top - lip), control: CGPoint(x: left, y: top))
        p.addLine(to: CGPoint(x: left, y: bottom + radius))
        p.addQuadCurve(to: CGPoint(x: left + radius, y: bottom), control: CGPoint(x: left, y: bottom))
        p.addLine(to: CGPoint(x: right - radius, y: bottom))
        p.addQuadCurve(to: CGPoint(x: right, y: bottom + radius), control: CGPoint(x: right, y: bottom))
        p.addLine(to: CGPoint(x: right, y: top - lip))
        p.addQuadCurve(to: CGPoint(x: right + lip, y: top), control: CGPoint(x: right, y: top))
        p.closeSubpath()
        return p
    }

    func transition(opening: Bool, completion: (() -> Void)? = nil) {
        let duration = opening ? 0.25 : 0.18
        let mask = CABasicAnimation(keyPath: "path")
        mask.fromValue = opening ? path(expanded: false) : silhouette.presentation()?.path ?? path(expanded: true)
        mask.toValue = path(expanded: opening)
        mask.duration = duration
        mask.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opening ? 0 : hosting.layer?.presentation()?.opacity ?? 1
        fade.toValue = opening ? 1 : 0
        fade.duration = opening ? 0.18 : 0.1
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        CATransaction.setDisableActions(true)
        silhouette.path = path(expanded: opening)
        hosting.layer?.opacity = opening ? 1 : 0
        silhouette.removeAnimation(forKey: "opening")
        mask.beginTime = silhouette.convertTime(CACurrentMediaTime(), from: nil)
        silhouette.add(mask, forKey: opening ? "opening" : "closing")
        hosting.layer?.add(fade, forKey: "files")
        CATransaction.commit()
    }

    // Resize about the fixed top center, including while the pointer is moving.
    // The narrow insets leave each file's entire row available for dragging out.
    private var inner: CGRect { bounds.insetBy(dx: shoulder + 4, dy: 0) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if bounds.contains(local), local.y < 7 || !inner.contains(local) { return self }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        addCursorRect(CGRect(x: 0, y: 0, width: inner.minX, height: bounds.height), cursor: .resizeLeftRight)
        addCursorRect(CGRect(x: inner.maxX, y: 0, width: inner.minX, height: bounds.height), cursor: .resizeLeftRight)
        addCursorRect(CGRect(x: 0, y: 0, width: bounds.width, height: 7), cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let point = convert(event.locationInWindow, from: nil)
        let side: CGFloat = point.x < inner.minX ? -1 : (point.x >= inner.maxX ? 1 : 0)
        guard side != 0 || point.y < 7 else { return }
        resize = (window.convertPoint(toScreen: event.locationInWindow), hosting.frame.size, side, point.y < 7)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let resize, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let width = resize.size.width + 2 * resize.side * (point.x - resize.start.x)
        let height = resize.bottom ? resize.size.height + resize.start.y - point.y : limit.height
        limit = placement.frame(for: CGSize(width: width, height: height))
        // Show the proposed cap under the pointer even with a short listing.
        showFrame(resize.bottom ? limit : fittedFrame)
    }

    override func mouseUp(with event: NSEvent) {
        guard resize != nil else { return }
        resize = nil
        placement.saveSize(of: limit)
        showFrame(fittedFrame)
    }
}
