import AppKit

enum FrameWriteResult: Equatable {
    case matched
    case sizeChosenByApp
    case failed

    var returnsWindowToOrigin: Bool { self != .failed }

    static func write(frame: CGRect, resizeFirst: Bool = true, readFrame: () -> CGRect?,
                      setSize: (CGSize) -> Bool, setPosition: (CGPoint) -> Bool) -> FrameWriteResult {
        func readBack() -> CGRect? { MainThreadActivity.during("frame write readback") { readFrame() } }
        if let current = MainThreadActivity.during("frame read before write", { readFrame() }),
           FrameTolerance.withinOnePoint(current.size, frame.size) {
            if FrameTolerance.withinOnePoint(current.origin, frame.origin) { return .matched }
            _ = setPosition(frame.origin)
            guard let actual = readBack() else { return .failed }
            let matched = FrameTolerance.withinOnePoint(actual.origin, frame.origin)
                && FrameTolerance.withinOnePoint(actual.size, frame.size)
            return matched ? .matched : .failed
        }
        if resizeFirst { _ = setSize(frame.size) }
        _ = setPosition(frame.origin)
        guard let moved = readBack(), FrameTolerance.withinOnePoint(moved.origin, frame.origin) else { return .failed }
        let sizeAccepted = setSize(frame.size)
        guard let actual = readBack(), FrameTolerance.withinOnePoint(actual.origin, frame.origin) else { return .failed }
        if FrameTolerance.withinOnePoint(actual.size, frame.size) { return .matched }
        return sizeAccepted ? .sizeChosenByApp : .failed
    }
}
