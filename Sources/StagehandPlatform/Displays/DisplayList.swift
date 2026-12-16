import CoreGraphics

enum DisplayList {
    static func active() -> [CGDirectDisplayID] { read(CGGetActiveDisplayList) }

    static func online() -> [CGDirectDisplayID] { read(CGGetOnlineDisplayList) }

    private static func read(
        _ list: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError
    ) -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard list(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard list(count, &displays, &count) == .success else { return [] }
        return Array(displays.prefix(Int(count)))
    }
}
