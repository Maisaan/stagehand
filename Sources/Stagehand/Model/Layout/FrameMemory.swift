import CoreGraphics
import StagehandCore

struct FrameMemory {
    var lastApplied: [String: CGRect] = [:]
    var known: [String: CGRect] = [:]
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
