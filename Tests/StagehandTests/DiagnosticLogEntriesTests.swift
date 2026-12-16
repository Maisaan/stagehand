import Foundation
import Testing
@testable import Stagehand

@MainActor
@Test func entriesSinceARunStartIncludeThoseRotatedOutDuringTheRun() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let logger = DiagnosticLogger(logURL: directory.appendingPathComponent("stagehand.log"), enabled: true,
                                  now: { now }, rotationSize: 400)
    logger.record("before_run")
    now += 10
    let runStart = now.ISO8601Format(.init(includingFractionalSeconds: true))
    logger.record("automatic_pause", details: ["reason": "rotated_out"])
    for _ in 0..<2 {
        now += 1
        logger.record("filler", details: ["padding": String(repeating: "x", count: 80)])
    }
    logger.flush()
    #expect(try String(contentsOf: logger.rotatedLogURL, encoding: .utf8).contains("automatic_pause"))

    let events = try #require(logger.entries(since: runStart)).map(\.event)
    #expect(events.contains("automatic_pause"))
    #expect(!events.contains("before_run"))
}
