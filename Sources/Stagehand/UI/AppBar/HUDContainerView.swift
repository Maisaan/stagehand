import AppKit
import QuartzCore

/// One hosting view survives consecutive navigation changes. Its parent layer alone moves;
/// no window geometry or managed application participates in the decorative transition.
@MainActor
final class HUDContainerView: NSView {
    static let padding = NavigationHUDGeometry.padding
    private let animatedView = NSView()
    let hostingView: NSView
    var attachedToNotch = false
    /// Where the content sits in the container; nil insets it by the padding on every side.
    var contentRect: CGRect?
    /// Content at the bottom of the screen grows from and sinks toward its bottom edge.
    let anchoredToBottom: Bool
    private var motionConfiguration = InterfaceAnimationConfiguration.default
    private var hiddenTravel: CGFloat {
        CGFloat(attachedToNotch
            ? motionConfiguration.attachedHUDTravel
            : motionConfiguration.floatingHUDTravel)
    }

    convenience init(model: NavigationHUDModel) {
        let hosting = FirstMouseHostingView(rootView: NavigationHUD(model: model))
        // The container sizes the hosting view by frame and never asks for its fitting
        // size, so SwiftUI's minimum, intrinsic, and maximum measurements are wasted work.
        hosting.sizingOptions = []
        self.init(hostingView: hosting)
    }

    init(hostingView: NSView, anchoredToBottom: Bool = false) {
        self.hostingView = hostingView
        self.anchoredToBottom = anchoredToBottom
        super.init(frame: .zero)
        wantsLayer = true
        // The top edge is flush with the physical camera housing on notched displays.
        // Clip translation there so content never travels over the menu bar.
        layer?.masksToBounds = true
        animatedView.wantsLayer = true
        addSubview(animatedView)
        animatedView.addSubview(hostingView)
        animatedView.layer?.shadowColor = NSColor.black.cgColor
        animatedView.layer?.shadowRadius = 12
        animatedView.layer?.shadowOffset = CGSize(width: 0, height: -4)
        // Accepting mouse events, the panel receives the pointer's moves over its
        // transparent padding too, which the local monitor needs to let that padding go.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    /// The tracking area exists for the local monitor; the moves go no further.
    override func mouseMoved(with event: NSEvent) {}

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Liquid Glass casts its own shadow; a second layer shadow would double it.
    private var castsLayerShadow: Bool {
        if #available(macOS 26, *) { return attachedToNotch }
        return true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        animatedView.layer?.shadowOpacity = castsLayerShadow ? 0.25 : 0
        animatedView.frame = contentRect ?? CGRect(
            x: Self.padding, y: Self.padding,
            width: max(0, bounds.width - Self.padding * 2),
            height: max(0, bounds.height - Self.padding * (attachedToNotch ? 1 : 2)))
        hostingView.frame = animatedView.bounds
        CATransaction.commit()
    }

    private func hiddenTransform(reduceMotion: Bool) -> CATransform3D {
        guard !reduceMotion else { return CATransform3DIdentity }
        let scale = CGFloat(motionConfiguration.hiddenHUDScale)
        let size = animatedView.bounds.size
        // AppKit owns this backing layer's bottom-left anchor and resets custom anchors
        // at commit. Compensate the scale in the transform to keep its top (or bottom)
        // center fixed.
        let x = size.width * (1 - scale) / 2
        let y = anchoredToBottom ? -hiddenTravel : size.height * (1 - scale) + hiddenTravel
        return CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), scale, scale, 1)
    }

    func setHidden(
        reduceMotion: Bool,
        configuration: InterfaceAnimationConfiguration = .default
    ) {
        guard let layer = animatedView.layer else { return }
        motionConfiguration = configuration
        layer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 0
        layer.transform = hiddenTransform(reduceMotion: reduceMotion)
        CATransaction.commit()
    }

    func transition(
        visible: Bool,
        reduceMotion: Bool,
        duration: Double,
        configuration: InterfaceAnimationConfiguration = .default
    ) {
        guard let layer = animatedView.layer else { return }
        motionConfiguration = configuration
        let current = layer.presentation() ?? layer
        let opacity = current.opacity
        let transform = current.transform
        let targetOpacity: Float = visible ? 1 : 0
        let targetTransform = visible ? CATransform3DIdentity : hiddenTransform(reduceMotion: reduceMotion)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = targetOpacity
        layer.transform = targetTransform
        CATransaction.commit()

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.toValue = targetOpacity
        fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        fade.duration = duration
        fade.timingFunction = RibbonAnimationCurve.easeOut.mediaTimingFunction
        layer.add(fade, forKey: "hudOpacity")
        if reduceMotion {
            layer.removeAnimation(forKey: "hudTransform")
        } else {
            let motion = CABasicAnimation(keyPath: "transform")
            motion.fromValue = NSValue(caTransform3D: transform)
            motion.toValue = NSValue(caTransform3D: targetTransform)
            motion.beginTime = fade.beginTime
            motion.duration = duration
            motion.timingFunction = fade.timingFunction
            layer.add(motion, forKey: "hudTransform")
        }
    }
}
