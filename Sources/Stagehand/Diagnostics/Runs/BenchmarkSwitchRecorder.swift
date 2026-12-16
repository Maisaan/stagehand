import Foundation
import QuartzCore
import StagehandCore
import StagehandPlatform

@MainActor
final class BenchmarkSwitchRecorder {
    private var current: BenchmarkRecord.Switch?
    private var began = 0.0
    private var lastTick: Double?
    private var events: [(uptime: Double, name: String)] = []
    private var traces: [EndedChangeTrace] = []
    private var expectedChangeID: Int?

    func begin(at uptime: Double) {
        current = BenchmarkRecord.Switch()
        began = uptime
        lastTick = nil
        expectedChangeID = nil
    }

    /// The change the switch queued; nil when it queued none.
    func expectChange(_ id: Int?) {
        expectedChangeID = id
    }

    func observe(_ ended: EndedChangeTrace) {
        traces.append(ended)
        if ended.changeID == expectedChangeID { current?.note(ended) }
    }

    func changeStep(at uptime: Double) -> String? {
        traces.last { $0.trace.queued <= uptime && uptime <= ($0.trace.ended ?? .infinity) }?.trace.step(at: uptime)
    }

    func finish() -> BenchmarkRecord.Switch {
        defer { current = nil }
        return current ?? BenchmarkRecord.Switch()
    }

    func observe(_ event: String) {
        let now = CACurrentMediaTime()
        events.append((now, event))
        let elapsed = (now - began) * 1_000
        switch event {
        case "ribbon_animation_started" where current?.motionScheduledMs == nil:
            current?.motionScheduledMs = elapsed
        case "navigation_focus_succeeded" where current?.focusMs == nil:
            current?.focusMs = elapsed
        case "navigation_focus_rejected":
            current?.focusRejected = true
        default: break
        }
    }

    func frame(at timestamp: Double, work: Double, interval: Double) {
        guard current != nil else { return }
        current?.frameWorkMs.append(work * 1_000)
        if let lastTick {
            current?.droppedFrames += max(0, Int(((timestamp - lastTick) / interval).rounded()) - 1)
        }
        lastTick = timestamp
    }

    func lastEvent(atOrBefore uptime: Double) -> String? {
        events.last { $0.uptime <= uptime }?.name
    }
}
