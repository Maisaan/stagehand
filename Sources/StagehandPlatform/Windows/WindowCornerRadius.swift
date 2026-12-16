import AppKit

@MainActor
public enum WindowCornerRadius {
    public static func cornerRadius(windowNumber: CGWindowID) -> CGFloat? {
        guard windowNumber != kCGNullWindowID else { return nil }
        if let window = NSApp?.windows.first(where: {
            CGWindowID(exactly: $0.windowNumber) == windowNumber
        }) {
            return window.contentCornerRadius
        }
        return MainThreadActivity.during("windowCornerRadius") { nativeRadius(windowNumber) }
    }

    public nonisolated static func fallback(majorOSVersion: Int) -> CGFloat {
        majorOSVersion >= 26 ? 16 : 9
    }

    public nonisolated static var fallback: CGFloat {
        fallback(majorOSVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    nonisolated static let glassAlertCornerRadius: CGFloat = 26

    public nonisolated static func displayedRadius(
        _ native: CGFloat?,
        window frame: CGRect,
        isSheetOrDialog: Bool = false,
        majorOSVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> CGFloat {
        let raw: CGFloat
        if let native, native.isFinite, native >= 0 {
            if native == 0, isSheetOrDialog {
                raw = majorOSVersion >= 26
                    ? glassAlertCornerRadius
                    : fallback(majorOSVersion: majorOSVersion)
            } else {
                raw = native
            }
        } else {
            raw = fallback(majorOSVersion: majorOSVersion)
        }
        return min(raw, max(0, min(frame.width, frame.height) / 2))
    }

    static let maximumNativeRadius: CGFloat = 64

    static func validatedRadius(_ values: [NSNumber]) -> CGFloat? {
        guard let first = values.first else { return nil }
        let radius = CGFloat(first.doubleValue)
        guard radius.isFinite, radius >= 0, radius <= maximumNativeRadius else { return nil }
        guard values.dropFirst().allSatisfy({ value in
            let candidate = CGFloat(value.doubleValue)
            return candidate.isFinite && candidate >= 0 && abs(candidate - radius) <= 0.25
        }) else { return nil }
        return radius
    }

    static func validatedRadius(appKitValue value: Any?) -> CGFloat? {
        guard let number = value as? NSNumber else { return nil }
        return validatedRadius([number])
    }

    private static let nativeRadius: (CGWindowID) -> CGFloat? = {
        guard let query = SkyLight.function(
                  "SLSWindowQueryWindows", as: (@convention(c) (Int32, CFArray, UInt32) -> Unmanaged<CFTypeRef>?).self),
              let windows = SkyLight.function(
                  "SLSWindowQueryResultCopyWindows", as: (@convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?).self),
              let advance = SkyLight.function(
                  "SLSWindowIteratorAdvance", as: (@convention(c) (CFTypeRef) -> Bool).self),
              let corners = SkyLight.function(
                  "SLSWindowIteratorGetCornerRadii", as: (@convention(c) (CFTypeRef) -> Unmanaged<CFArray>?).self) else {
            return { _ in nil }
        }
        return { windowNumber in
            guard let client = SkyLight.connection() else { return nil }
            let ids = [NSNumber(value: windowNumber)] as CFArray
            guard let result = query(client, ids, 0)?.takeRetainedValue() else { return nil }
            return withExtendedLifetime(result) {
                guard let iterator = windows(result)?.takeRetainedValue() else { return nil }
                return withExtendedLifetime(iterator) {
                    guard advance(iterator), let radii = corners(iterator)?.takeUnretainedValue(),
                          let values = radii as? [NSNumber] else { return nil }
                    return validatedRadius(values)
                }
            }
        }
    }()
}

extension NSWindow {
    private static let cornerRadiusSelector = NSSelectorFromString("_cornerRadius")

    @MainActor
    public var nativeCornerRadius: CGFloat? {
        guard responds(to: Self.cornerRadiusSelector) else { return nil }
        return WindowCornerRadius.validatedRadius(appKitValue: value(forKey: "_cornerRadius"))
    }

    @MainActor
    public var contentCornerRadius: CGFloat { nativeCornerRadius ?? WindowCornerRadius.fallback }
}
