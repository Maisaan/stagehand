import CoreGraphics

/// Accessibility puts the origin at the top left of the menu-bar display with y growing
/// downward; AppKit puts it at the bottom left with y growing upward.
public enum AccessibilityCoordinates {
    /// The same vertical reflection converts in both directions. `primaryTop` is the
    /// menu-bar display's top edge in AppKit coordinates.
    public static func flipped(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func flipped(_ point: CGPoint, primaryTop: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryTop - point.y)
    }
}
