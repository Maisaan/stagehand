import AppKit
import StagehandCore
import StagehandPlatform

/// Draws the focus border over one window and caches that window's native corner shape.
@MainActor
final class FocusBorderController {
    private let overlays: any NavigationPresenting
    private let windowNumber: (String) -> CGWindowID?
    private let isDialog: (String) -> Bool
    private let reportSquareWindow: (String, CGSize) -> Void
    private var reportedSquareWindowIDs: Set<String> = []
    private(set) var windowID: String?
    /// The window frame the border was last drawn for, without its sheet.
    private(set) var frame: CGRect?
    private var windowCorner = CachedCorner()
    private var sheetCorner = CachedCorner()

    var cornerRadius: CGFloat? { windowCorner.radius }

    init(
        overlays: any NavigationPresenting,
        windowNumber: @escaping (String) -> CGWindowID?,
        isDialog: @escaping (String) -> Bool = { _ in false },
        reportSquareWindow: @escaping (String, CGSize) -> Void = { _, _ in }
    ) {
        self.overlays = overlays
        self.windowNumber = windowNumber
        self.isDialog = isDialog
        self.reportSquareWindow = reportSquareWindow
    }

    /// `refreshShape` re-reads the corner radius when the size changed or it is still
    /// unresolved. A new window identity always reads it. `sheet` is an attached sheet
    /// that gets its own edge-light outline unless `avoidsOverlay` is set.
    func show(windowID: String, frame: CGRect, sheet: AttachedSheetInfo? = nil, color: NSColor,
              refreshShape: Bool = true, raise: Bool = false) {
        overlays.setBorderColor(color)
        self.frame = frame
        let changed = self.windowID != windowID
        let number = windowNumber(windowID)
        let identityChanged = changed || windowCorner.windowNumber != number
        if windowCorner.update(windowNumber: number, size: frame.size, identityChanged: identityChanged,
                               refreshShape: refreshShape, retryUnresolved: .onRefresh) {
            self.windowID = windowID
        }
        let windowIsDialog = isDialog(windowID)
        if windowCorner.radius == 0, !windowIsDialog, reportedSquareWindowIDs.insert(windowID).inserted {
            reportSquareWindow(windowID, frame.size)
        }
        let resolvedOwnerRadius = WindowCornerRadius.displayedRadius(
            windowCorner.radius, window: frame, isSheetOrDialog: windowIsDialog
        )
        let resolvedSheet = resolveSheet(sheet, ownerChanged: identityChanged, refreshShape: refreshShape)
        overlays.updateBorder(
            frame: frame,
            sheet: resolvedSheet,
            visible: true,
            cornerRadius: resolvedOwnerRadius,
            focusChanged: changed,
            raiseBorder: raise || identityChanged
        )
    }

    func hide() {
        reset()
        overlays.updateBorder(frame: .zero, visible: false)
    }

    /// Forgets the cached window without changing what is on screen.
    func reset() {
        windowID = nil
        frame = nil
        windowCorner = CachedCorner()
        sheetCorner = CachedCorner()
    }

    private func resolveSheet(_ sheet: AttachedSheetInfo?, ownerChanged: Bool,
                              refreshShape: Bool) -> FocusOutlineGeometry.Sheet? {
        guard let sheet else {
            sheetCorner = CachedCorner()
            return nil
        }
        if sheet.avoidsOverlay {
            sheetCorner = CachedCorner()
            return FocusOutlineGeometry.Sheet(frame: sheet.frame, cornerRadius: 0, avoidsOverlay: true)
        }
        let sheetIdentityChanged = ownerChanged || !sheetCorner.isCached
            || sheetCorner.windowNumber != sheet.windowNumber
        sheetCorner.update(windowNumber: sheet.windowNumber, size: sheet.frame.size,
                           identityChanged: sheetIdentityChanged, refreshShape: refreshShape,
                           retryUnresolved: .whenIdentified)
        let radius = WindowCornerRadius.displayedRadius(sheetCorner.radius, window: sheet.frame, isSheetOrDialog: true)
        return FocusOutlineGeometry.Sheet(frame: sheet.frame, cornerRadius: radius, avoidsOverlay: false)
    }
}

/// One window's native corner radius, read again only when its identity or size changes
/// or while it is unresolved.
@MainActor
struct CachedCorner {
    enum UnresolvedRetry {
        case onRefresh
        case whenIdentified
    }

    private(set) var isCached = false
    private(set) var windowNumber: CGWindowID?
    private(set) var radius: CGFloat?
    private var isResolved = false
    private var size: CGSize?

    /// Returns whether the radius was read again.
    @discardableResult
    mutating func update(windowNumber: CGWindowID?, size: CGSize, identityChanged: Bool, refreshShape: Bool,
                         retryUnresolved: UnresolvedRetry) -> Bool {
        let retriesUnresolved = switch retryUnresolved {
        case .onRefresh: refreshShape && !isResolved
        case .whenIdentified: !isResolved && windowNumber != nil
        }
        guard identityChanged || retriesUnresolved || (refreshShape && self.size != size) else { return false }
        isCached = true
        self.windowNumber = windowNumber
        self.size = size
        if let number = windowNumber, let radius = WindowCornerRadius.cornerRadius(windowNumber: number) {
            self.radius = radius
            isResolved = true
        } else {
            if identityChanged { radius = nil }
            isResolved = false
        }
        return true
    }
}
