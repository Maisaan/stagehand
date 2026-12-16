import AppKit
import QuartzCore

final class BorderView: NSView {
    static let defaultColor = NSColor(srgbRed: 0.44, green: 0.85, blue: 0.71, alpha: 0.95)
    var color = defaultColor {
        didSet {
            guard oldValue != color else { return }
            applyColor()
        }
    }

    static let sheetOwnerOpacity: CGFloat = 0.45
    private static let coreWidth: CGFloat = 1
    private static let coreHighlight: CGFloat = 0.67
    private static let glowBottomShare: CGFloat = 0.5

    private let outline = CALayer()
    private let glow = CAGradientLayer()
    private let glowShape = CALayer()
    private let core = CAGradientLayer()
    private let coreShape = CALayer()
    private var glowCornerRadius: CGFloat?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayers()
    }

    private func configureLayers() {
        wantsLayer = true
        layer?.masksToBounds = true
        for gradient in [glow, core] {
            gradient.startPoint = CGPoint(x: 0.5, y: 1)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            outline.addSublayer(gradient)
        }
        core.locations = [0, 0.35, 1]
        glowShape.contentsScale = EdgeLightMask.scale
        coreShape.borderColor = .black
        coreShape.borderWidth = Self.coreWidth
        coreShape.cornerCurve = .continuous
        glow.mask = glowShape
        core.mask = coreShape
        applyColor()
        layer?.addSublayer(outline)
    }

    private func applyColor() {
        let highlight = color.blended(withFraction: Self.coreHighlight, of: .white) ?? color
        glow.colors = [color.withAlphaComponent(1).cgColor, color.withAlphaComponent(Self.glowBottomShare).cgColor]
        core.colors = [highlight.withAlphaComponent(0.98).cgColor, highlight.withAlphaComponent(0.6).cgColor,
                       color.withAlphaComponent(0.55).cgColor]
    }

    func showOutline(of window: CGRect, radius: CGFloat, from piece: CGRect, opacity: CGFloat = 1) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.frame = CGRect(x: window.minX - piece.minX, y: piece.maxY - window.maxY,
                               width: window.width, height: window.height)
        outline.opacity = Float(opacity)
        for layer in [glow, glowShape, core, coreShape] { layer.frame = outline.bounds }
        coreShape.cornerRadius = radius
        if glowCornerRadius != radius, let tile = EdgeLightMask.tile(cornerRadius: radius) {
            glowShape.contents = tile.image
            glowShape.contentsCenter = tile.center
            glowCornerRadius = radius
        }
        CATransaction.commit()
    }
}
