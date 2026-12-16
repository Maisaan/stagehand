import Foundation

func argumentValue(after flag: String, in arguments: [String]) -> String? {
    arguments.firstIndex(of: flag).flatMap {
        arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil
    }
}

extension BenchmarkOptions {
    init(arguments: [String]) {
        busy = arguments.contains("--busy")
        logging = !arguments.contains("--no-diagnostics")
        measuresStacking = arguments.contains("--stacking")
        arrangesTile = arguments.contains("--tiles")
        drivesGestures = arguments.contains("--gestures")
        probeWindowTotal = argumentValue(after: "--probe-windows", in: arguments).flatMap { Int($0) }
        rawOutput = argumentValue(after: "--raw-output", in: arguments).map { URL(fileURLWithPath: $0) }
    }
}
