import AppKit
import QuartzCore
import StagehandCore
import StagehandPlatform

@MainActor
final class FocusBorderPanels {
    private(set) var panels: [OverlayPanel] = []
    private let animation: InterfaceAnimationConfiguration
    var color = BorderView.defaultColor {
        didSet { for panel in panels { (panel.contentView as? BorderView)?.color = color } }
    }

    init(animation: InterfaceAnimationConfiguration = .default) {
        self.animation = animation
    }

    private func panel(at index: Int) -> OverlayPanel {
        if panels.indices.contains(index) { return panels[index] }
        // Stay above clicked normal windows and below floating windows such as picture-in-picture.
        let panel = OverlayPanel(level: NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1))
        let borderView = BorderView()
        borderView.color = color
        panel.contentView = borderView
        panels.append(panel)
        return panel
    }

    func update(
        frame: CGRect,
        sheet: FocusOutlineGeometry.Sheet?,
        visible: Bool,
        cornerRadius: CGFloat,
        focusChanged: Bool,
        raiseBorder: Bool
    ) {
        guard visible, let primary = NSScreen.screens.first else {
            orderOut()
            return
        }
        let pieces = FocusOutlineGeometry.segments(window: frame, cornerRadius: cornerRadius, sheet: sheet)
        let windowOpacity: CGFloat = (sheet != nil && sheet?.avoidsOverlay == false)
            ? BorderView.sheetOwnerOpacity : 1
        func appKitFrame(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        let shown = pieces.indices.map(panel(at:))
        // Frame changes remain synchronous, including throughout a native live resize.
        // Each is a WindowServer round trip, which queues behind a slow window-list call.
        MainThreadActivity.during("borderWindow setFrame") {
            for (panel, piece) in zip(shown, pieces) {
                let converted = appKitFrame(piece.panel)
                if panel.frame != converted { panel.setFrame(converted, display: false) }
                (panel.contentView as? BorderView)?.showOutline(
                    of: piece.outline, radius: piece.cornerRadius, from: piece.panel,
                    opacity: piece.isSheet ? 1 : windowOpacity)
            }
        }
        let unused = panels.dropFirst(pieces.count).filter(\.isVisible)
        if !unused.isEmpty {
            MainThreadActivity.during("borderWindow orderOut") { unused.forEach { $0.orderOut(nil) } }
        }
        let raised = shown.filter { !$0.isVisible || focusChanged || raiseBorder }
        if !raised.isEmpty {
            // Relative ordering does not reliably raise a panel above another app's
            // window. Front ordering is confined to the border's window level.
            MainThreadActivity.during("borderWindow orderFront") { raised.forEach { $0.orderFrontRegardless() } }
        }
        if focusChanged {
            for layer in shown.compactMap({ $0.contentView?.layer }) { addFocusReveal(to: layer) }
        }
    }

    func release() {
        panels = []
    }

    private func orderOut() {
        let visible = panels.filter(\.isVisible)
        guard !visible.isEmpty else { return }
        MainThreadActivity.during("borderWindow orderOut") { visible.forEach { $0.orderOut(nil) } }
    }

    private func addFocusReveal(to layer: CALayer) {
        let reveal = CABasicAnimation(keyPath: "opacity")
        reveal.fromValue = layer.animation(forKey: "focusReveal") == nil
            ? animation.focusRevealOpacity
            : (layer.presentation()?.opacity ?? Float(animation.focusRevealOpacity))
        reveal.toValue = 1
        reveal.duration = animation.focusRevealDuration
        reveal.timingFunction = RibbonAnimationCurve.easeOut.mediaTimingFunction
        layer.add(reveal, forKey: "focusReveal")
    }
}
