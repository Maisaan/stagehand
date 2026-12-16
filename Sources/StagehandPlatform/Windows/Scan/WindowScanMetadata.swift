import AppKit
@preconcurrency import ApplicationServices

struct WindowScanMetadata {
    let frame: CGRect?
    let subrole: String?
    let minimized: Bool?
    let modal: Bool
    let fullscreen: (value: CFTypeRef?, error: AXError)
    let title: String?
    /// AXWindow and AXParent, the places an attached sheet or dialog names its owner.
    let ownerCandidates: [AXUIElement?]
    /// Which of subrole, frame, and minimized the app did not supply, with the
    /// Accessibility error for each; nil when all three are present.
    let missing: String?

    private static func missingDescription(subrole: (value: CFTypeRef?, error: AXError),
                                   position: (value: CFTypeRef?, error: AXError),
                                   size: (value: CFTypeRef?, error: AXError),
                                   minimized: (value: CFTypeRef?, error: AXError)) -> String? {
        var missing: [String] = []
        if subrole.value as? String == nil { missing.append("subrole=\(subrole.error.rawValue)") }
        if AccessibilityValues.point(position.value) == nil { missing.append("position=\(position.error.rawValue)") }
        if AccessibilityValues.size(size.value) == nil { missing.append("size=\(size.error.rawValue)") }
        if minimized.value as? Bool == nil { missing.append("minimized=\(minimized.error.rawValue)") }
        return missing.isEmpty ? nil : missing.joined(separator: " ")
    }

    /// Everything a scan needs from one window, in a single round trip when the app
    /// supports batched requests.
    static func read(_ element: AXUIElement, accessibility: AccessibilityClient) -> WindowScanMetadata {
        let names = [kAXPositionAttribute, kAXSizeAttribute, kAXSubroleAttribute, kAXMinimizedAttribute,
                     kAXModalAttribute, "AXFullScreen", kAXTitleAttribute, kAXWindowAttribute, kAXParentAttribute]
        guard let values = accessibility.copyAttributes(element, names) else {
            let subrole = accessibility.copyAttribute(element, kAXSubroleAttribute)
            let position = accessibility.copyAttribute(element, kAXPositionAttribute)
            let size = accessibility.copyAttribute(element, kAXSizeAttribute)
            let minimized = accessibility.copyAttribute(element, kAXMinimizedAttribute)
            return WindowScanMetadata(
                frame: accessibility.readFrame(element),
                subrole: subrole.value as? String,
                minimized: minimized.value as? Bool,
                modal: accessibility.attribute(element, kAXModalAttribute) as? Bool == true,
                fullscreen: accessibility.copyAttribute(element, "AXFullScreen"),
                title: accessibility.attribute(element, kAXTitleAttribute) as? String,
                ownerCandidates: [kAXWindowAttribute, kAXParentAttribute].map { accessibility.elementAttribute(element, $0) },
                missing: missingDescription(subrole: subrole, position: position,
                                                         size: size, minimized: minimized)
                    .map { "unbatched " + $0 }
            )
        }
        let frame = AccessibilityValues.point(values[0].value).flatMap { position in
            AccessibilityValues.size(values[1].value).map { CGRect(origin: position, size: $0) }
        }
        return WindowScanMetadata(
            frame: frame,
            subrole: values[2].value as? String,
            minimized: values[3].value as? Bool,
            modal: values[4].value as? Bool == true,
            fullscreen: values[5],
            title: values[6].value as? String,
            ownerCandidates: values[7...8].map { value in
                value.value.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID()
                    ? unsafeDowncast($0, to: AXUIElement.self) : nil }
            },
            missing: missingDescription(subrole: values[2], position: values[0],
                                                     size: values[1], minimized: values[3])
        )
    }
}
