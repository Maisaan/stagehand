import AppKit
import StagehandCore
import StagehandPlatform

/// UserDefaults keys owned by the model. Keep every literal here so a renamed
/// key cannot silently split a preference between its reader and writer.
enum PreferenceKey {
    static let fileExplorerRequiresNotchHover = "fileExplorerRequiresNotchHover"
    static let fileExplorerHotCornerEnabled = "fileExplorerHotCornerEnabled"
    static let gesturesEnabled = "gesturesEnabled"
    static let shortcutSwipesEnabled = "shortcutSwipesEnabled"
    static let reverseShortcutSwipeDirection = "reverseShortcutSwipeDirection"
    // The stored key keeps its old name, so saved gaps carry over.
    static let tileGap = "windowGap"
    static let paneGap = "paneGap"
    static let linkedRibbons = "linkedRibbons"
    static let diagnosticLoggingEnabled = "diagnosticLoggingEnabled"
    static let legacyFocusBorderColor = "focusBorderColor"
    static let focusBorderColors = "focusBorderColors"
    static let widthPresets = "widthPresets"
    static let wideParkedEdgeBundleIdentifiers = "wideParkedEdgeBundleIdentifiers"
    static let wideParkedEdgeWidth = "wideParkedEdgeWidth"
    static let onboardingComplete = "onboardingComplete"
}

extension StagehandModel {
    static func clampedWideParkedEdgeWidth(_ value: Double) -> Double {
        guard value.isFinite else { return defaultWideParkedEdgeWidth }
        return min(max(value.rounded(), wideParkedEdgeWidthBounds.lowerBound), wideParkedEdgeWidthBounds.upperBound)
    }

    /// The visible strip parking may leave for a window of this app.
    func parkedRemnantWidth(forBundleIdentifier bundleIdentifier: String) -> CGFloat {
        wideParkedEdgeBundleIdentifiers.contains(bundleIdentifier)
            ? CGFloat(wideParkedEdgeWidth) : WindowTuning.parkedRemnantWidth
    }

    var focusBorderColor: NSColor {
        focusBorderColor(forSpace: state.activeSpaceIndex)
    }

    func focusBorderColor(forSpace index: Int) -> NSColor {
        guard focusBorderColors.indices.contains(index) else { return BorderView.defaultColor }
        return focusBorderColors[index]
    }

    func setFocusBorderColor(_ color: NSColor, forSpace index: Int? = nil) {
        let index = index ?? state.activeSpaceIndex
        guard focusBorderColors.indices.contains(index) else { return }
        guard let normalized = Self.normalizedColor(
            color,
            alpha: BorderView.defaultColor.alphaComponent
        ) else { return }
        focusBorderColors[index] = normalized
        saveColors(focusBorderColors, forKey: PreferenceKey.focusBorderColors)
        if index == state.activeSpaceIndex { overlays.setBorderColor(normalized) }
        overlays.refreshDesktopCardColors()
    }

    static func normalizedColor(_ color: NSColor, alpha: CGFloat = 1) -> NSColor? {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        return NSColor(srgbRed: color.redComponent, green: color.greenComponent,
                       blue: color.blueComponent, alpha: alpha)
    }

    func saveColors(_ colors: [NSColor], forKey key: String) {
        preferences.set(colors.map {
            [$0.redComponent, $0.greenComponent, $0.blueComponent]
        }, forKey: key)
    }

    static func savedColor(forKey key: String, in defaults: UserDefaults,
                                   alpha: CGFloat = 1) -> NSColor? {
        guard let values = defaults.array(forKey: key), values.count == 3 else {
            return nil
        }
        let components = values.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard components.count == 3, components.allSatisfy({ (0 ... 1).contains($0) }) else { return nil }
        return NSColor(srgbRed: components[0], green: components[1], blue: components[2],
                       alpha: alpha)
    }

    static func savedColors(
        forKey key: String,
        count: Int,
        in defaults: UserDefaults,
        alpha: CGFloat = 1
    ) -> [NSColor]? {
        guard let saved = defaults.array(forKey: key), saved.count == count else { return nil }
        let colors = saved.compactMap { value -> NSColor? in
            guard let values = value as? [NSNumber], values.count == 3 else { return nil }
            let components = values.map(\.doubleValue)
            guard components.allSatisfy({ (0 ... 1).contains($0) }) else { return nil }
            return NSColor(srgbRed: components[0], green: components[1], blue: components[2], alpha: alpha)
        }
        return colors.count == count ? colors : nil
    }
}
