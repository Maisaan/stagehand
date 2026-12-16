import AppKit
@preconcurrency import ApplicationServices

extension WindowSystem {
    enum FrameWriteResult: Equatable {
        case matched
        case sizeChosenByApp
        case failed

        var returnsWindowToOrigin: Bool { self != .failed }
    }

    static func writeFrame(frame: CGRect, resizeFirst: Bool = true, readFrame: () -> CGRect?,
                           setSize: (CGSize) -> Bool, setPosition: (CGPoint) -> Bool) -> Bool {
        frameWriteResult(frame: frame, resizeFirst: resizeFirst, readFrame: readFrame,
                         setSize: setSize, setPosition: setPosition) == .matched
    }

    static func frameWriteResult(frame: CGRect, resizeFirst: Bool = true, readFrame: () -> CGRect?,
                                 setSize: (CGSize) -> Bool, setPosition: (CGPoint) -> Bool) -> FrameWriteResult {
        func readBack() -> CGRect? { MainThreadActivity.during("frame write readback") { readFrame() } }
        // Navigation usually changes only position. Avoid native resize animations
        // from the parking side, using layout's one-point size tolerance.
        if let current = MainThreadActivity.during("frame read before write", { readFrame() }),
           sameSize(current.size, frame.size) {
            if samePosition(current.origin, frame.origin) { return .matched }
            _ = setPosition(frame.origin)
            guard let actual = readBack() else { return .failed }
            return samePosition(actual.origin, frame.origin) && sameSize(actual.size, frame.size) ? .matched : .failed
        }
        // Parked windows must leave the side before resizing. Other frame writes
        // retain size, position, size for display-dependent minimum sizes.
        if resizeFirst { _ = setSize(frame.size) }
        _ = setPosition(frame.origin)
        guard let moved = readBack(), samePosition(moved.origin, frame.origin) else { return .failed }
        let sizeAccepted = setSize(frame.size)
        guard let actual = readBack(), samePosition(actual.origin, frame.origin) else { return .failed }
        if sameSize(actual.size, frame.size) { return .matched }
        return sizeAccepted ? .sizeChosenByApp : .failed
    }

    nonisolated private static func sameSize(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
    }

    nonisolated static func samePosition(_ lhs: CGPoint, _ rhs: CGPoint) -> Bool {
        abs(lhs.x - rhs.x) <= 1 && abs(lhs.y - rhs.y) <= 1
    }
}
