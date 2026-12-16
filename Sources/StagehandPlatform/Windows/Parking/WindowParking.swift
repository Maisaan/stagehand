import CoreGraphics

public enum WindowParkingSide: Equatable, Sendable {
    case left
    case right
}

struct WindowParking {
    private(set) var restoreFrame: CGRect?
    private(set) var isParked = false
    private var parkingBounds: CGRect?
    private var parkedFrame: CGRect?
    private var remnantWidth = WindowTuning.parkedRemnantWidth

    mutating func park(frame: CGRect, bounds: CGRect, displays: [CGRect], preferredSide: WindowParkingSide? = nil,
                       remnantWidth requestedRemnantWidth: CGFloat = WindowTuning.parkedRemnantWidth,
                       setPosition: (CGPoint) -> Bool, readFrame: () -> CGRect?) -> Bool {
        guard Self.valid(frame), Self.valid(bounds), let containingDisplay = displays.max(by: {
            $0.overlapArea(with: bounds) < $1.overlapArea(with: bounds)
        }), displays.allSatisfy(Self.valid) else { return false }
        let neighbors = displays.filter { $0 != containingDisplay }
        remnantWidth = Self.clampedRemnantWidth(requestedRemnantWidth)
        let isReparking = restoreFrame != nil
        if isReparking {
            if let actual = readFrame(), Self.valid(actual),
               acceptablyParked(actual, bounds: bounds, neighbors: neighbors) {
                isParked = true
                parkingBounds = bounds
                parkedFrame = actual
                return true
            }
            isParked = false
        } else {
            restoreFrame = acceptablyParked(frame, bounds: bounds, neighbors: neighbors)
                ? Self.onscreen(frame, within: bounds) : frame
        }
        parkingBounds = bounds
        if acceptablyParked(frame, bounds: bounds, neighbors: neighbors) {
            isParked = true
            parkedFrame = frame
            return true
        }
        let right = CGPoint(x: bounds.maxX - 1, y: frame.minY)
        let left = CGPoint(x: bounds.minX + 1 - frame.width, y: frame.minY)
        let destinations = preferredSide == .left ? [left, right] : [right, left]
        var attempted = false
        for destination in destinations {
            let proposed = CGRect(origin: destination, size: frame.size)
            guard neighbors.allSatisfy({ !$0.intersects(proposed) }) else { continue }
            attempted = true
            _ = setPosition(destination)
            guard let actual = readFrame(), Self.valid(actual),
                  abs(actual.width - frame.width) <= 1, abs(actual.height - frame.height) <= 1,
                  neighbors.allSatisfy({ !$0.intersects(actual) }) else { continue }
            if acceptablyParked(actual, bounds: bounds, neighbors: neighbors) {
                isParked = true
                parkedFrame = actual
                return true
            }
        }
        if !attempted {
            if !isReparking {
                restoreFrame = nil
                parkingBounds = nil
                parkedFrame = nil
            }
            return false
        }
        if isReparking { return false }
        _ = setPosition(frame.origin)
        if let actual = readFrame(), Self.samePosition(actual, frame) {
            restoreFrame = nil
            parkingBounds = nil
            parkedFrame = nil
        }
        return false
    }

    mutating func restore(to destination: CGRect? = nil, setFrame: (CGRect) -> Bool, readFrame: () -> CGRect?) -> Bool {
        guard let savedFrame = restoreFrame else { return true }
        let target = destination ?? savedFrame
        guard Self.valid(target) else { return false }
        isParked = false
        _ = setFrame(target)
        guard let actual = readFrame(), Self.valid(actual) else { return false }
        if destination != nil {
            guard let parkingBounds, actual.intersects(parkingBounds) else { return false }
            if let parkedFrame, Self.samePosition(actual, parkedFrame),
               !Self.samePosition(actual, target) { return false }
            if atParkingSide(actual, bounds: parkingBounds) {
                parkedFrame = actual
                return true
            }
        } else {
            guard Self.samePosition(actual, target) else { return false }
        }
        self.restoreFrame = nil
        parkingBounds = nil
        parkedFrame = nil
        return true
    }

    private static func valid(_ frame: CGRect) -> Bool {
        frame.minX.isFinite && frame.minY.isFinite && frame.width.isFinite && frame.height.isFinite &&
            frame.width > 0 && frame.height > 0
    }

    private static func samePosition(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        valid(lhs) && abs(lhs.minX - rhs.minX) <= 1 && abs(lhs.minY - rhs.minY) <= 1
    }

    static func clampedRemnantWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return WindowTuning.parkedRemnantWidth }
        return min(max(width, WindowTuning.parkedRemnantWidth), WindowTuning.maximumParkedRemnantWidth)
    }

    private func atSide(_ frame: CGRect, bounds: CGRect) -> Bool {
        frame.minX >= bounds.maxX - remnantWidth || frame.maxX <= bounds.minX + remnantWidth
    }

    private func atParkingSide(_ frame: CGRect, bounds: CGRect) -> Bool {
        guard atSide(frame, bounds: bounds) else { return false }
        let remnant = frame.intersection(bounds)
        return remnant.isNull || remnant.width <= remnantWidth
    }

    private func acceptablyParked(_ frame: CGRect, bounds: CGRect, neighbors: [CGRect]) -> Bool {
        atParkingSide(frame, bounds: bounds) && neighbors.allSatisfy { !$0.intersects(frame) }
    }

    private static func onscreen(_ frame: CGRect, within bounds: CGRect) -> CGRect {
        var restored = frame
        restored.origin.x = frame.width >= bounds.width
            ? bounds.minX
            : min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
        return restored
    }
}

public extension CGRect {
    func overlapArea(with other: CGRect) -> CGFloat {
        let overlap = intersection(other)
        return overlap.isNull ? 0 : overlap.width * overlap.height
    }
}
