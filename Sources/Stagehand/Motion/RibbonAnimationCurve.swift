import QuartzCore

struct RibbonAnimationCurve: Equatable {
    /// Strong ease-in-out for objects that remain onscreen and move to a new position.
    static let smoother = Self(x1: 0.65, y1: 0, x2: 0.35, y2: 1)
    /// Fast initial response for elements entering or leaving the interface.
    static let easeOut = Self(x1: 0.16, y1: 1, x2: 0.3, y2: 1)
    /// Gentle curve for color, opacity and pressed-state feedback.
    static let ease = Self(x1: 0.25, y1: 0.1, x2: 0.25, y2: 1)
    static let linear = Self(x1: 0, y1: 0, x2: 1, y2: 1)

    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double

    init(x1: Double, y1: Double, x2: Double, y2: Double) {
        self.x1 = Self.unitValue(x1)
        self.y1 = Self.easingValue(y1)
        self.x2 = Self.unitValue(x2)
        self.y2 = Self.easingValue(y2)
    }

    var controlPoints: [Double] { [x1, y1, x2, y2] }

    var diagnosticDescription: String {
        controlPoints.map {
            String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0)
        }.joined(separator: ",")
    }

    func progress(at progress: Double) -> Double {
        let progress = Self.unitValue(progress)
        guard progress > 0, progress < 1 else { return progress }
        if self == .linear { return progress }
        var lower = 0.0
        var upper = 1.0
        for _ in 0 ..< 22 {
            let parameter = (lower + upper) / 2
            let sampledProgress = coordinate(at: parameter, firstControl: x1, secondControl: x2)
            if abs(sampledProgress - progress) < 0.000_000_1 {
                lower = parameter
                upper = parameter
                break
            } else if sampledProgress < progress {
                lower = parameter
            } else {
                upper = parameter
            }
        }
        return coordinate(at: (lower + upper) / 2, firstControl: y1, secondControl: y2)
    }

    private func coordinate(at parameter: Double, firstControl: Double,
                            secondControl: Double) -> Double {
        let inverse = 1 - parameter
        return 3 * inverse * inverse * parameter * firstControl
            + 3 * inverse * parameter * parameter * secondControl
            + parameter * parameter * parameter
    }

    private static func unitValue(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    private static func easingValue(_ value: Double) -> Double {
        value.isFinite ? min(1.5, max(-0.5, value)) : 0
    }
}

extension RibbonAnimationCurve {
    var mediaTimingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(
            controlPoints: Float(x1), Float(y1), Float(x2), Float(y2)
        )
    }
}
