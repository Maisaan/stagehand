import CoreGraphics
import StagehandCore

extension [WindowPlacement] {
    var framesByWindowID: [String: CGRect] {
        Dictionary(map { ($0.windowID, $0.frame) }, uniquingKeysWith: { first, _ in first })
    }
}
