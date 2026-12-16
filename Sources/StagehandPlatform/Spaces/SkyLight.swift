import Darwin

enum SkyLight {
    private static let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"

    static func function<Function>(_ name: String, as type: Function.Type) -> Function? {
        guard let framework = dlopen(path, RTLD_NOW | RTLD_LOCAL), let symbol = dlsym(framework, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    static let mainConnectionID = function("CGSMainConnectionID", as: (@convention(c) () -> Int32).self)

    static func connection() -> Int32? {
        guard let mainConnectionID else { return nil }
        let client = mainConnectionID()
        return client == 0 ? nil : client
    }

    private static let getActiveSpace = function("CGSGetActiveSpace", as: (@convention(c) (Int32) -> UInt64).self)

    static func activeSpace() -> UInt64? {
        guard let getActiveSpace, let client = connection() else { return nil }
        let id = getActiveSpace(client)
        return id == 0 ? nil : id
    }
}
