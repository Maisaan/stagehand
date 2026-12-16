import AppKit
import QuartzCore
import StagehandPlatform

@MainActor
protocol RibbonFrameDriving: AnyObject {
    func start(display: CGDirectDisplayID, onFrame: @escaping (TimeInterval) -> Void) -> Bool
    func stop()
    var frameInterval: TimeInterval? { get }
}

extension RibbonFrameDriving {
    var frameInterval: TimeInterval? { nil }
}

func preferredRibbonFrameRate(maximum: Int) -> Float {
    Float(min(60, max(1, maximum)))
}

@MainActor
final class SystemRibbonFrameDriver: NSObject, RibbonFrameDriving {
    private var displayLink: CADisplayLink?
    private var onFrame: ((TimeInterval) -> Void)?
    private(set) var frameInterval: TimeInterval?

    func start(display: CGDirectDisplayID, onFrame: @escaping (TimeInterval) -> Void) -> Bool {
        stop()
        guard let screen = NSScreen.screen(displayNumber: display) else { return false }
        let displayLink = MainThreadActivity.during("displayLink create") {
            screen.displayLink(target: self, selector: #selector(displayFrame(_:)))
        }
        self.onFrame = onFrame
        self.displayLink = displayLink
        let preferred = preferredRibbonFrameRate(maximum: screen.maximumFramesPerSecond)
        displayLink.preferredFrameRateRange = CAFrameRateRange(
            minimum: preferred,
            maximum: preferred,
            preferred: preferred
        )
        displayLink.add(to: .main, forMode: .common)
        return true
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        onFrame = nil
    }

    @objc private func displayFrame(_ displayLink: CADisplayLink) {
        frameInterval = displayLink.targetTimestamp - displayLink.timestamp
        onFrame?(displayLink.targetTimestamp)
    }
}
