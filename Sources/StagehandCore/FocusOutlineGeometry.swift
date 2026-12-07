import CoreGraphics

/// Where the focus outline's panels go, in screen coordinates with y growing downward.
///
/// PassKit stops Touch ID while any other process's window lies over its payment sheet,
/// however transparent (2026-11-14 logs: `Payment UI is occluded: true`). So the outline
/// is several thin panels along the window's edges, never one panel over its content.
public enum FocusOutlineGeometry {
    /// How far the window's edge light reaches into the window.
    public static let edgeLightDepth: CGFloat = 16

    /// An attached sheet's outline geometry. When `avoidsOverlay` is true (such as a PassKit
    /// payment sheet that withholds Touch ID if any foreign window overlaps it), the sheet
    /// is cut out of its window's edge strips and receives no panels of its own.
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

    /// One panel of the outline: the part of `outline`, a rounded rectangle, that `panel` shows.
    public struct Segment: Equatable, Sendable {
        public let panel: CGRect
        public let outline: CGRect
        public let cornerRadius: CGFloat
        public let isSheet: Bool
    }

    /// The window's outline, and with an attached sheet its own edge-light outline directly
    /// on the sheet's edges (unless `avoidsOverlay` is true, in which case the sheet receives
    /// no panels). In both cases the window's outline stops at the sheet's edges.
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

    /// `depth` is how far the outline's drawing reaches in from the edge. The sides are
    /// that wide; the top and bottom bands are at least as deep as the corner radius, so
    /// they hold the corner arcs. Nothing overlaps `cutout`, the window's attached sheet,
    /// so the outline stops at its edge.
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

    /// The parts of `rect` outside `hole`: at most a band above and below it, and a piece
    /// on either side between those bands.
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
