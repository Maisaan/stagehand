import AppKit
import StagehandCore
import StagehandPlatform

/// Draws the focus border over one window and caches that window's native corner shape.
@MainActor
final class FocusBorderController {
    private let overlays: any NavigationPresenting
    private let windowNumber: (String) -> CGWindowID?
    private let isDialog: (String) -> Bool
    private(set) var windowID: String?
    /// The window frame the border was last drawn for, without its sheet.
    private(set) var frame: CGRect?
    private(set) var cornerRadius: CGFloat?
    private var cachedWindowNumber: CGWindowID?
    private var cornerRadiusResolved = false
    private var radiusFrameSize: CGSize?
    private var hasCachedSheet = false
    private var cachedSheetWindowNumber: CGWindowID?
    private var sheetCornerRadius: CGFloat?
    private var sheetCornerRadiusResolved = false
    private var sheetRadiusFrameSize: CGSize?

    init(
        overlays: any NavigationPresenting,
        windowNumber: @escaping (String) -> CGWindowID?,
        isDialog: @escaping (String) -> Bool = { _ in false }
    ) {
        self.overlays = overlays
        self.windowNumber = windowNumber
        self.isDialog = isDialog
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
        let identityChanged = changed || cachedWindowNumber != number
        let sizeChanged = radiusFrameSize != frame.size
        if identityChanged || (refreshShape && (!cornerRadiusResolved || sizeChanged)) {
            self.windowID = windowID
            cachedWindowNumber = number
            radiusFrameSize = frame.size
            if let radius = number.flatMap({ WindowCornerRadius.cornerRadius(windowNumber: $0) }) {
                cornerRadius = radius
                cornerRadiusResolved = true
            } else {
                if identityChanged { cornerRadius = nil }
                cornerRadiusResolved = false
            }
        }
        let resolvedOwnerRadius = BorderView.resolvedCornerRadius(
            cornerRadius, window: frame, isSheetOrDialog: isDialog(windowID)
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
        cachedWindowNumber = nil
        cornerRadius = nil
        cornerRadiusResolved = false
        radiusFrameSize = nil
        clearSheetCache()
    }

    private func resolveSheet(_ sheet: AttachedSheetInfo?, ownerChanged: Bool,
                              refreshShape: Bool) -> FocusOutlineGeometry.Sheet? {
        guard let sheet else {
            clearSheetCache()
            return nil
        }
        if sheet.avoidsOverlay {
            clearSheetCache()
            return FocusOutlineGeometry.Sheet(frame: sheet.frame, cornerRadius: 0, avoidsOverlay: true)
        }
        let sheetIdentityChanged = ownerChanged || !hasCachedSheet || cachedSheetWindowNumber != sheet.windowNumber
        let sheetSizeChanged = sheetRadiusFrameSize != sheet.frame.size
        if sheetIdentityChanged || (!sheetCornerRadiusResolved && sheet.windowNumber != nil)
            || (refreshShape && sheetSizeChanged) {
            hasCachedSheet = true
            cachedSheetWindowNumber = sheet.windowNumber
            sheetRadiusFrameSize = sheet.frame.size
            if let number = sheet.windowNumber, let radius = WindowCornerRadius.cornerRadius(windowNumber: number) {
                sheetCornerRadius = radius
                sheetCornerRadiusResolved = true
            } else {
                if sheetIdentityChanged { sheetCornerRadius = nil }
                sheetCornerRadiusResolved = false
            }
        }
        let radius = BorderView.resolvedCornerRadius(sheetCornerRadius, window: sheet.frame, isSheetOrDialog: true)
        return FocusOutlineGeometry.Sheet(frame: sheet.frame, cornerRadius: radius, avoidsOverlay: false)
    }

    private func clearSheetCache() {
        hasCachedSheet = false
        cachedSheetWindowNumber = nil
        sheetCornerRadius = nil
        sheetCornerRadiusResolved = false
        sheetRadiusFrameSize = nil
    }
}
