import AppKit
@preconcurrency import ApplicationServices

enum AccessibilityWindowNumber {
    typealias Function = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    static let function: Function? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
        let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) ?? dlopen(nil, RTLD_NOW)
        guard let handle, let symbol = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: Function.self)
    }()
}
