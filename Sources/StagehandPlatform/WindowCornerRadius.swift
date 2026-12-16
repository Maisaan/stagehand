import AppKit
import Darwin

/// Reads a window's native corner metadata using its exact WindowServer identity.
@MainActor
public enum WindowCornerRadius {
    public static func cornerRadius(windowNumber: CGWindowID) -> CGFloat? {
        guard windowNumber != kCGNullWindowID else { return nil }
        // WindowServer reads 0 for a window with a clear background, though AppKit still
        // draws its frame with rounded corners. Stagehand's own windows ask AppKit.
        if let window = NSApp?.windows.first(where: {
            CGWindowID(exactly: $0.windowNumber) == windowNumber
        }), let radius = window.nativeCornerRadius {
            return radius
        }
        return MainThreadActivity.during("windowCornerRadius") { nativeRadius(windowNumber) }
    }

    /// The usual titled-window corner when none can be read.
    public nonisolated static func fallback(majorOSVersion: Int) -> CGFloat {
        majorOSVersion >= 26 ? 16 : 9
    }

    public nonisolated static var fallback: CGFloat {
        fallback(majorOSVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    nonisolated static let glassAlertCornerRadius: CGFloat = 26

    /// The corner the focus border and placeholders draw for a window of `frame`'s size,
    /// given the radius read for it, or nil when none could be read.
    public nonisolated static func displayedRadius(
        _ native: CGFloat?,
        window frame: CGRect,
        isSheetOrDialog: Bool = false,
        majorOSVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> CGFloat {
        let raw: CGFloat
        if let native, native.isFinite, native >= 0 {
            if native == 0, isSheetOrDialog {
                // macOS 26+ NSAlert sheets and dialogs use NSGlassContentFrameView in a
                // clear window whose SkyLight corner radius reads as 0 instead of 26 pt.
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

    // Native window corners are a few dozen points; larger values come from an app, not macOS.
    static let maximumNativeRadius: CGFloat = 64

    static func validatedRadius(_ values: [NSNumber]) -> CGFloat? {
        guard let first = values.first else { return nil }
        let radius = CGFloat(first.doubleValue)
        guard radius.isFinite, radius >= 0, radius <= maximumNativeRadius else { return nil }
        // SkyLight currently returns four values. Their per-corner order is private,
        // so only consume a uniform shape instead of assigning asymmetric corners incorrectly.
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

    // ABI and ownership reference:
    // https://github.com/FelixKratz/JankyBorders/blob/main/src/windows.c
    // https://github.com/FelixKratz/JankyBorders/blob/main/src/misc/extern.h
    // JankyBorders releases the array GetCornerRadii returns, but the function's "Get"
    // name follows the Core Foundation convention for a borrowed reference and the
    // ownership is undocumented. Releasing a borrowed reference would crash on the
    // next use; leaking an owned one costs a few bytes per focus change. Take it
    // unretained, so the worst case is the leak.
    private static let nativeRadius: (CGWindowID) -> CGFloat? = {
        guard let framework = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW | RTLD_LOCAL),
              let connectionSymbol = dlsym(framework, "SLSMainConnectionID"),
              let querySymbol = dlsym(framework, "SLSWindowQueryWindows"),
              let windowsSymbol = dlsym(framework, "SLSWindowQueryResultCopyWindows"),
              let advanceSymbol = dlsym(framework, "SLSWindowIteratorAdvance"),
              let cornersSymbol = dlsym(framework, "SLSWindowIteratorGetCornerRadii") else {
            return { _ in nil }
        }
        // Keep this single library reference for process lifetime while its pointers are used.
        let connection = unsafeBitCast(connectionSymbol, to: (@convention(c) () -> Int32).self)
        let query = unsafeBitCast(querySymbol, to: (@convention(c) (Int32, CFArray, UInt32) -> Unmanaged<CFTypeRef>?).self)
        let windows = unsafeBitCast(windowsSymbol, to: (@convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?).self)
        let advance = unsafeBitCast(advanceSymbol, to: (@convention(c) (CFTypeRef) -> Bool).self)
        let corners = unsafeBitCast(cornersSymbol, to: (@convention(c) (CFTypeRef) -> Unmanaged<CFArray>?).self)
        return { windowNumber in
            let client = connection()
            guard client != 0 else { return nil }
            let ids = [NSNumber(value: windowNumber)] as CFArray
            guard let result = query(client, ids, 0)?.takeRetainedValue() else { return nil }
            return withExtendedLifetime(result) {
                guard let iterator = windows(result)?.takeRetainedValue() else { return nil }
                return withExtendedLifetime(iterator) {
                    guard advance(iterator), let radii = corners(iterator)?.takeUnretainedValue(),
                          let values = radii as? [NSNumber] else { return nil }
                    // Zero is a valid square window, not a missing-value sentinel.
                    return validatedRadius(values)
                }
            }
        }
    }()
}

extension NSWindow {
    private static let cornerRadiusSelector = NSSelectorFromString("_cornerRadius")

    /// The corner AppKit draws this window's frame with. Private API: nil if a macOS
    /// release removes it or returns something that is not a native corner.
    @MainActor
    public var nativeCornerRadius: CGFloat? {
        guard responds(to: Self.cornerRadiusSelector) else { return nil }
        return WindowCornerRadius.validatedRadius(appKitValue: value(forKey: "_cornerRadius"))
    }

    @MainActor
    public var contentCornerRadius: CGFloat { nativeCornerRadius ?? WindowCornerRadius.fallback }
}
