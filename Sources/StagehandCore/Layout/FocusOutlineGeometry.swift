import CoreGraphics

public enum FocusOutlineGeometry {
    public static let edgeLightDepth: CGFloat = 16

    public struct Sheet: Equatable, Sendable {
        public let frame: CGRect
        public let cornerRadius: CGFloat
        public let avoidsOverlay: Bool

        public init(frame: CGRect, cornerRadius: CGFloat, avoidsOverlay: Bool = false) {
            self.frame = frame
            self.cornerRadius = cornerRadius
            self.avoidsOverlay = avoidsOverlay
        }
    }

    public struct Segment: Equatable, Sendable {
        public let panel: CGRect
        public let outline: CGRect
        public let cornerRadius: CGFloat
        public let isSheet: Bool
    }

    public static func segments(window: CGRect, cornerRadius: CGFloat, sheet: Sheet?) -> [Segment] {
        guard let sheet, sheet.frame.width > 0, sheet.frame.height > 0 else {
            return panelFrames(window: window, cornerRadius: cornerRadius, depth: edgeLightDepth)
                .map { Segment(panel: $0, outline: window, cornerRadius: cornerRadius, isSheet: false) }
        }
        let windowSegments = panelFrames(window: window, cornerRadius: cornerRadius, depth: edgeLightDepth,
                                         cutout: sheet.frame)
            .map { Segment(panel: $0, outline: window, cornerRadius: cornerRadius, isSheet: false) }
        if sheet.avoidsOverlay {
            return windowSegments
        }
        let sheetSegments = panelFrames(window: sheet.frame, cornerRadius: sheet.cornerRadius, depth: edgeLightDepth)
            .map { Segment(panel: $0, outline: sheet.frame, cornerRadius: sheet.cornerRadius, isSheet: true) }
        return windowSegments + sheetSegments
    }

    public static func panelFrames(window: CGRect, cornerRadius: CGFloat, depth: CGFloat,
                                   cutout: CGRect? = nil) -> [CGRect] {
        guard window.width > 0, window.height > 0 else { return [] }
        let radius = min(max(0, cornerRadius), min(window.width, window.height) / 2)
        let band = min(max(depth, radius.rounded(.up)), window.height / 2)
        let stroke = min(depth, window.width / 2)
        var strips = [
            CGRect(x: window.minX, y: window.minY, width: window.width, height: band),
            CGRect(x: window.minX, y: window.maxY - band, width: window.width, height: band),
        ]
        let sideHeight = window.height - 2 * band
        if sideHeight > 0 {
            strips.append(CGRect(x: window.minX, y: window.minY + band, width: stroke, height: sideHeight))
            strips.append(CGRect(x: window.maxX - stroke, y: window.minY + band, width: stroke, height: sideHeight))
        }
        guard let cutout else { return strips }
        return strips.flatMap { subtract(cutout, from: $0) }
    }

    static func subtract(_ hole: CGRect, from rect: CGRect) -> [CGRect] {
        let overlap = rect.intersection(hole)
        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return [rect] }
        return [
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: overlap.minY - rect.minY),
            CGRect(x: rect.minX, y: overlap.maxY, width: rect.width, height: rect.maxY - overlap.maxY),
            CGRect(x: rect.minX, y: overlap.minY, width: overlap.minX - rect.minX, height: overlap.height),
            CGRect(x: overlap.maxX, y: overlap.minY, width: rect.maxX - overlap.maxX, height: overlap.height),
        ].filter { $0.width > 0 && $0.height > 0 }
    }
}
