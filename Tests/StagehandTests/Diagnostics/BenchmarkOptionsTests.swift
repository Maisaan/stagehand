import Foundation
import Testing
@testable import Stagehand

@Test func benchmarkOptionsComeFromTheLaunchArguments() {
    let options = BenchmarkOptions(arguments: [
        "Stagehand", "--benchmark", "/probe.app", "--busy", "--no-diagnostics", "--stacking", "--tiles",
        "--gestures", "--probe-windows", "12", "--raw-output", "/tmp/raw.json"
    ])
    #expect(options == BenchmarkOptions(busy: true, logging: false, measuresStacking: true, arrangesTile: true,
                                        drivesGestures: true, probeWindowTotal: 12,
                                        rawOutput: URL(fileURLWithPath: "/tmp/raw.json")))
}

@Test func benchmarkOptionsDefaultWithoutFlags() {
    let options = BenchmarkOptions(arguments: ["Stagehand", "--benchmark", "/probe.app", "--probe-windows", "many"])
    #expect(options == BenchmarkOptions())
}
