import CoreGraphics
import StagehandCore

struct FrameMemory {
    var lastApplied: [String: CGRect] = [:]
    /// Where each window is as far as Stagehand knows: the frame its last layout
    /// wrote and verified, or the last scan reported. A slide starts from these
    /// instead of reading every window's frame again from its app.
    var known: [String: CGRect] = [:]
    /// The frames last written for each other display's shown space, by display.
    var otherDisplays: [DisplayID: [String: CGRect]] = [:]

    mutating func forgetAll() {
        lastApplied.removeAll()
        known.removeAll()
        otherDisplays.removeAll()
    }

    mutating func forget(_ windowIDs: Set<String>) {
        lastApplied = lastApplied.filter { !windowIDs.contains($0.key) }
        known = known.filter { !windowIDs.contains($0.key) }
    }
}
