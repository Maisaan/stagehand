import AppKit
import QuartzCore
import StagehandCore
import StagehandPlatform

@MainActor
final class RibbonMotion {
    private struct Animation {
        let from: [String: CGRect]
        let to: [String: CGRect]
        let start: TimeInterval
        let duration: TimeInterval
        let curve: RibbonAnimationCurve
        let update: ([String: CGRect]) -> Void
        let cancellation: () -> Void
        let completion: () -> Void
    }

    private let frameDriver: RibbonFrameDriving
    private let currentTime: () -> TimeInterval
    private var animation: Animation?
    private var followingFrames: (() -> [String: CGRect])?
    private var followingUpdate: (([String: CGRect]) -> Void)?
    private var generation: UInt64 = 0
    private var watchdog: Task<Void, Never>?
    private(set) var frames: [String: CGRect] = [:]
    var isRunning: Bool { animation != nil || followingUpdate != nil }
    var isAnimating: Bool { animation != nil }
    var watchdogGrace: Duration = .seconds(1)
    var onStall: (() -> Void)?
    var onFrameTiming: ((_ timestamp: TimeInterval, _ work: TimeInterval) -> Void)?
    var onFollowStarted: (() -> Void)?
    var onFollowEnded: ((RibbonFollowSummary) -> Void)?
    private var followMeter: RibbonFollowMeter?

    init(frameDriver: RibbonFrameDriving = SystemRibbonFrameDriver(),
         currentTime: @escaping () -> TimeInterval = CACurrentMediaTime) {
        self.frameDriver = frameDriver
        self.currentTime = currentTime
    }

    static func dragFrames(state: WorkspaceState, from: [String: CGRect], availableFrame: CGRect,
                           gap: CGFloat, paneGap: CGFloat = 8, displacement: Double,
                           configuration: RibbonAnimationConfiguration = .default) -> [String: CGRect] {
        guard displacement.isFinite, displacement != 0 else { return from }
        guard let transition = horizontalTransition(state: state, from: from, availableFrame: availableFrame,
                                                    gap: gap, paneGap: paneGap, displacement: displacement) else {
            let travel = CGFloat(displacement) * availableFrame.width * configuration.tracking
            let resistance = travel / (1 + abs(travel) / configuration.edgeResistance)
            return from.mapValues { $0.offsetBy(dx: resistance, dy: 0) }
        }
        let progress = transitionProgress(displacement: displacement, distance: transition.distance,
                                          availableWidth: availableFrame.width,
                                          tracking: configuration.tracking)
        var frames = from
        for (id, target) in transition.frames {
            guard let start = from[id] else { continue }
            frames[id] = start.offsetBy(dx: (target.minX - start.minX) * progress, dy: 0)
        }
        return frames
    }

    static func horizontalCompletionAction(state: WorkspaceState, from: [String: CGRect], availableFrame: CGRect,
                                           gap: CGFloat, paneGap: CGFloat = 8, displacement: Double,
                                           velocity: Double, linkedRibbons: Bool = false,
                                           configuration: RibbonAnimationConfiguration = .default) -> NavigationAction? {
        guard displacement.isFinite, velocity.isFinite, displacement != 0 else { return nil }
        let action: NavigationAction = displacement < 0 ? .focusNext : .focusPrevious
        let distance: CGFloat
        if let transition = horizontalTransition(state: state, from: from, availableFrame: availableFrame,
                                                 gap: gap, paneGap: paneGap, displacement: displacement) {
            distance = transition.distance
        } else {
            var destination = state
            guard linkedRibbons, destination.stepRibbon(by: displacement < 0 ? 1 : -1, linked: true) else { return nil }
            distance = 0
        }
        let progress = transitionProgress(displacement: displacement, distance: distance,
                                          availableWidth: availableFrame.width,
                                          tracking: configuration.tracking)
        let flick = abs(displacement) >= configuration.flickDistance
            && abs(velocity) >= configuration.flickVelocity
            && displacement * velocity > 0
        return progress >= configuration.commitProgress || flick ? action : nil
    }

    private static func horizontalTransition(state: WorkspaceState, from: [String: CGRect],
                                             availableFrame: CGRect, gap: CGFloat, paneGap: CGFloat,
                                             displacement: Double) -> (frames: [String: CGRect], distance: CGFloat)? {
        var destination = state
        guard destination.apply(displacement < 0 ? .focusNext : .focusPrevious) else { return nil }
        var observedWidths: [String: CGFloat] = [:]
        var observedHeights: [String: CGFloat] = [:]
        observedWidths.reserveCapacity(from.count)
        observedHeights.reserveCapacity(from.count)
        for (id, frame) in from {
            observedWidths[id] = frame.width
            observedHeights[id] = frame.height
        }
        let placements = WindowLayout.placements(
            for: destination.currentSpace,
            availableFrame: availableFrame,
            tileGap: gap,
            paneGap: paneGap,
            observedWidths: observedWidths,
            observedHeights: observedHeights
        )
        var frames: [String: CGRect] = [:]
        frames.reserveCapacity(placements.count)
        var distance: CGFloat = 0
        for placement in placements {
            frames[placement.windowID] = placement.frame
            if let start = from[placement.windowID] {
                distance = max(distance, abs(placement.frame.minX - start.minX))
            }
        }
        return (frames, distance)
    }

    private static func transitionProgress(displacement: Double, distance: CGFloat,
                                           availableWidth: CGFloat, tracking: Double) -> CGFloat {
        if abs(displacement) >= 0.25 { return 1 }
        guard distance > 0, availableWidth.isFinite, availableWidth > 0 else {
            return min(1, CGFloat(abs(displacement) / 0.25))
        }
        let travel = CGFloat(abs(displacement)) * availableWidth * tracking
        return min(1, travel / distance)
    }

    func cancel() {
        let cancellation = animation?.cancellation
        generation &+= 1
        watchdog?.cancel()
        watchdog = nil
        frameDriver.stop()
        animation = nil
        followingFrames = nil
        followingUpdate = nil
        endFollowMeasurement(handedToAnimation: false)
        cancellation?()
    }

    private func endFollowMeasurement(handedToAnimation: Bool) {
        guard let meter = followMeter else { return }
        followMeter = nil
        onFollowEnded?(meter.summary(ended: currentTime(), handedToAnimation: handedToAnimation))
    }

    func follow(on display: CGDirectDisplayID?, frames: @escaping () -> [String: CGRect],
                update: @escaping ([String: CGRect]) -> Void) {
        if animation != nil { cancel() }
        let wasFollowing = followingUpdate != nil
        followingFrames = frames
        followingUpdate = update
        guard !wasFollowing else { return }
        guard startFrameDriver(display: display) else {
            let frames = frames()
            self.frames = frames
            followingFrames = nil
            followingUpdate = nil
            update(frames)
            return
        }
        followMeter = RibbonFollowMeter(started: currentTime())
        onFollowStarted?()
    }

    func animate(on display: CGDirectDisplayID?, from: [String: CGRect], to: [String: CGRect],
                 configuration: RibbonAnimationConfiguration = .default,
                 update: @escaping ([String: CGRect]) -> Void,
                 cancellation: @escaping () -> Void = {},
                 completion: @escaping () -> Void) {
        endFollowMeasurement(handedToAnimation: true)
        cancel()
        let currentGeneration = generation
        frames = from
        let duration = configuration.duration(from: from, to: to)
        guard duration > 0, from != to else {
            finishImmediately(to: to, generation: currentGeneration, update: update,
                              cancellation: cancellation, completion: completion)
            return
        }
        animation = Animation(
            from: from,
            to: to,
            start: currentTime(),
            duration: duration,
            curve: configuration.curve,
            update: update,
            cancellation: cancellation,
            completion: completion
        )
        guard startFrameDriver(display: display) else {
            animation = nil
            finishImmediately(to: to, generation: currentGeneration, update: update,
                              cancellation: cancellation, completion: completion)
            return
        }
        startWatchdog(generation: currentGeneration,
                      after: .seconds(duration) + watchdogGrace)
    }

    private func startWatchdog(generation watched: UInt64, after delay: Duration) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.generation == watched, self.animation != nil else { return }
            self.onStall?()
            self.cancel()
        }
    }

    private func cancel(ifCurrent watched: UInt64) {
        guard generation == watched, animation != nil else { return }
        cancel()
    }

    private func finishImmediately(to: [String: CGRect], generation currentGeneration: UInt64,
                                   update: ([String: CGRect]) -> Void,
                                   cancellation: () -> Void, completion: () -> Void) {
        frames = to
        update(to)
        if generation == currentGeneration { completion() } else { cancellation() }
    }

    func animate(on display: CGDirectDisplayID?, from: [String: CGRect], to: [String: CGRect],
                 configuration: RibbonAnimationConfiguration = .default,
                 update: @escaping ([String: CGRect]) -> Void) async -> Bool {
        let started = StartedAnimation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                animate(
                    on: display,
                    from: from,
                    to: to,
                    configuration: configuration,
                    update: update,
                    cancellation: { continuation.resume(returning: false) },
                    completion: { continuation.resume(returning: true) }
                )
                started.generation = generation
            }
        } onCancel: {
            Task { @MainActor in
                guard let generation = started.generation else { return }
                self.cancel(ifCurrent: generation)
            }
        }
    }

    @MainActor
    private final class StartedAnimation {
        var generation: UInt64?
    }

    private func startFrameDriver(display: CGDirectDisplayID?) -> Bool {
        guard let display else { return false }
        return frameDriver.start(display: display) { [weak self] timestamp in
            guard let self else { return }
            self.followMeter?.tick(target: timestamp, entered: self.currentTime(), interval: self.frameDriver.frameInterval)
            guard let onFrameTiming = self.onFrameTiming else { return self.advance(to: timestamp) }
            let began = CACurrentMediaTime()
            self.advance(to: timestamp)
            onFrameTiming(began, CACurrentMediaTime() - began)
        }
    }

    private func advance(to timestamp: TimeInterval) {
        if let followingFrames, let followingUpdate {
            frames = followingFrames()
            followingUpdate(frames)
            return
        }
        guard let animation else { return }
        let currentGeneration = generation
        let progress = min(1, max(0, (timestamp - animation.start) / animation.duration))
        frames = Self.interpolate(
            from: animation.from,
            to: animation.to,
            progress: progress,
            curve: animation.curve
        )
        animation.update(frames)
        guard generation == currentGeneration else { return }
        if progress >= 1 {
            self.animation = nil
            watchdog?.cancel()
            watchdog = nil
            frameDriver.stop()
            animation.completion()
        }
    }

    static func interpolate(from: [String: CGRect], to: [String: CGRect], progress: Double,
                            curve: RibbonAnimationCurve = .smoother) -> [String: CGRect] {
        let eased = curve.progress(at: min(1, max(0, progress)))
        var frames: [String: CGRect] = [:]
        frames.reserveCapacity(to.count)
        for (id, target) in to {
            let start = from[id] ?? target
            frames[id] = CGRect(x: start.minX + (target.minX - start.minX) * eased,
                                y: target.minY, width: target.width, height: target.height)
        }
        return frames
    }

    static func pixelAligned(_ position: CGPoint, backingScaleFactor: CGFloat) -> CGPoint {
        let scale = backingScaleFactor.isFinite && backingScaleFactor > 0 ? backingScaleFactor : 1
        return CGPoint(
            x: (position.x * scale).rounded() / scale,
            y: (position.y * scale).rounded() / scale
        )
    }
}
