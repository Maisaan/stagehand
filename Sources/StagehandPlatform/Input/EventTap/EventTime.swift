import CoreGraphics
import Darwin
import Foundation

private let machTicksToSeconds: Double = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return Double(info.numer) / Double(info.denom) / 1e9
}()

/// An event's own time on the `systemUptime` clock. `CGEventTimestamp` is documented in
/// nanoseconds but has been mach ticks on Apple silicon; take whichever reading is near now.
func eventUptime(_ timestamp: CGEventTimestamp, now: TimeInterval) -> TimeInterval? {
    guard timestamp != 0 else { return nil }
    let asNanoseconds = Double(timestamp) / 1e9
    let asTicks = Double(timestamp) * machTicksToSeconds
    let best = abs(asNanoseconds - now) < abs(asTicks - now) ? asNanoseconds : asTicks
    return abs(best - now) < 60 ? best : nil
}

/// A touch frame's own time on the `systemUptime` clock. The private framework does not
/// document its clock, so a time more than a minute from `now` is not trusted.
func touchFrameUptime(_ timestamp: Double, now: TimeInterval) -> TimeInterval? {
    guard timestamp.isFinite, abs(timestamp - now) < 60 else { return nil }
    return timestamp
}
