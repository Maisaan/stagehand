import Foundation

struct BenchmarkOptions: Equatable {
    var busy = false
    var logging = true
    var measuresStacking = false
    var arrangesTile = false
    var drivesGestures = false
    var probeWindowTotal: Int?
    var rawOutput: URL?
}
