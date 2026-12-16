import CoreGraphics
import StagehandCore
import StagehandPlatform

struct LayoutContext {
    let token: UInt64?
    let request: LayoutRequestPolicy
    let operation: String
    let slideFrom: [String: CGRect]?
    let focusAlongsideSlide: Bool
    let changeID: Int?
    let layoutStart: ContinuousClock.Instant
    let arrangement: DisplayArrangement
    let display: Display
    let availableFrame: CGRect
    let sharedEdges: Set<WindowParkingSide>
}

struct LayoutPass {
    struct ConstraintObservation {
        let pass: Int
        let windowID: String
        let requested: CGRect
        let actual: CGRect
        let axes: String
    }

    var placements: [WindowPlacement] = []
    var snappedBeforeMotion: Set<String> = []
    var heldElsewhere: Set<String> = []
    var observedWidths: [String: CGFloat] = [:]
    var observedHeights: [String: CGFloat] = [:]
    var acceptedFrames: [String: CGRect] = [:]
    var constraintObservations: [ConstraintObservation] = []
    var destinationPID: Int32?
}

enum LayoutPassResult {
    case repeatPass
    case settled
    case ended(LayoutOutcome)
}
