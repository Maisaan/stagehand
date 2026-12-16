import CoreGraphics
import SwiftUI
import StagehandCore

@MainActor
enum EdgeLightMask {
    struct Tile {
        let image: CGImage
        let center: CGRect
    }

    static let scale: CGFloat = 2
    private static let rimBlur: CGFloat = 3
    private static let rimInset: CGFloat = 0.5
    private static let rimStrength: CGFloat = 0.9
    private static let glowStrength: CGFloat = 0.5
    private static var tiles: [CGFloat: Tile] = [:]

    static func tile(cornerRadius: CGFloat) -> Tile? {
        if let tile = tiles[cornerRadius] { return tile }
        let depth = FocusOutlineGeometry.edgeLightDepth
        let corner = (cornerRadius * 1.6 + depth).rounded(.up)
        let side = 2 * corner + 1
        let pixels = Int(side * scale)
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        context.addPath(continuousPath(bounds, cornerRadius: cornerRadius))
        context.clip()
        let away = side * 2
        func castInward(blur: CGFloat, inset: CGFloat, strength: CGFloat) {
            let surround = CGMutablePath()
            surround.addRect(bounds.insetBy(dx: -side, dy: -side))
            surround.addPath(continuousPath(bounds.insetBy(dx: inset, dy: inset), cornerRadius: cornerRadius - inset))
            context.saveGState()
            context.setShadow(offset: CGSize(width: -away * scale, height: 0), blur: blur * scale,
                              color: CGColor(gray: 1, alpha: strength))
            context.translateBy(x: away, y: 0)
            context.addPath(surround)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fillPath(using: .evenOdd)
            context.restoreGState()
        }
        castInward(blur: rimBlur, inset: rimInset, strength: rimStrength)
        castInward(blur: depth, inset: 0, strength: glowStrength)
        guard let image = context.makeImage() else { return nil }
        let tile = Tile(image: image,
                        center: CGRect(x: corner / side, y: corner / side, width: 1 / side, height: 1 / side))
        tiles[cornerRadius] = tile
        return tile
    }

    private static func continuousPath(_ rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        RoundedRectangle(cornerRadius: max(0, cornerRadius), style: .continuous).path(in: rect).cgPath
    }
}
