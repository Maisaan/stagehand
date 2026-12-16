import Darwin

/// Read-only private WindowServer calls. A missing framework or symbol resolves to nil.
enum SkyLight {
    private static let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"

    static func function<Function>(_ name: String, as type: Function.Type) -> Function? {
        // The framework reference is kept for process lifetime while the pointers are in use.
        guard let framework = dlopen(path, RTLD_NOW | RTLD_LOCAL), let symbol = dlsym(framework, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    static let mainConnectionID = function("CGSMainConnectionID", as: (@convention(c) () -> Int32).self)

    /// WindowServer's connection, or nil when it is unavailable.
    static func connection() -> Int32? {
        guard let mainConnectionID else { return nil }
        let client = mainConnectionID()
        return client == 0 ? nil : client
    }

    private static let getActiveSpace = function("CGSGetActiveSpace", as: (@convention(c) (Int32) -> UInt64).self)

    // Read-only private API declarations are recorded in:
    // https://github.com/NUIKit/CGSInternal/blob/master/CGSSpace.h
    // https://github.com/jurplel/InstantSpaceSwitcher/blob/main/Sources/ISS/ISS.c
    // IDs are native Space identities, not their reorderable Mission Control positions.
    // With separate Spaces this follows the display with keyboard focus.
    static func activeSpace() -> UInt64? {
        guard let getActiveSpace, let client = connection() else { return nil }
        let id = getActiveSpace(client)
        return id == 0 ? nil : id
    }
}
