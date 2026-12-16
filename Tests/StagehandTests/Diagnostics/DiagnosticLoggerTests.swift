import Foundation
import Testing
@testable import Stagehand

@MainActor
private struct LogFixture {
    let directory: URL
    let logURL: URL

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        logURL = directory.appendingPathComponent("stagehand.log")
    }

    func contents() -> String {
        (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    }

    func fileNumber() throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: logURL.path)[.systemFileNumber] as? Int)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private let day: TimeInterval = 24 * 60 * 60

/// Writes are plain appends. Pruning is a separate pass.
@MainActor
@Test func recordingAppendsWithoutRewritingAndPruningRemovesOnlyExpiredEntries() async throws {
    let fixture = LogFixture()
    defer { fixture.remove() }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let logger = DiagnosticLogger(logURL: fixture.logURL, enabled: true, now: { now },
                                  uptime: { 12.345_678_9 }, session: "s1")

    for _ in 0..<60 {
        logger.record("lastMonth")
        now += 1
    }
    now += 30 * day - 60
    logger.flush()
    let before = try fixture.fileNumber()
    for _ in 0..<60 {
        logger.record("today")
        now += 1
        logger.flush()
        #expect(try fixture.fileNumber() == before)
    }

    now += 2 * 60 * 60
    await logger.pruneExpiredEntries()
    var contents = fixture.contents()
    #expect(!contents.contains("\"lastMonth\""))
    #expect(contents.contains("\"today\""))
    #expect(contents.split(separator: "\n").count == 60)

    // The handle reopens after the swap and keeps appending.
    logger.record("later")
    logger.flush()
    contents = fixture.contents()
    #expect(contents.hasSuffix("\"event\":\"later\",\"session\":\"s1\",\"timestamp\":\"\(now.ISO8601Format(.init(includingFractionalSeconds: true)))\",\"uptimeMs\":12345.679}\n"))
    #expect(contents.split(separator: "\n").count == 61)
}

@MainActor
@Test func pruningRunsOnATimerWithoutNewRecords() async throws {
    let fixture = LogFixture()
    defer { fixture.remove() }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let logger = DiagnosticLogger(logURL: fixture.logURL, enabled: true, now: { now },
                                  pruneInterval: .milliseconds(20))
    logger.record("old")
    logger.flush()
    #expect(fixture.contents().contains("\"old\""))
    now += 31 * day

    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while fixture.contents().contains("\"old\""), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!fixture.contents().contains("\"old\""))
    _ = logger
}

@MainActor
@Test func turningLoggingOffPrunesTheLog() {
    let fixture = LogFixture()
    defer { fixture.remove() }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let logger = DiagnosticLogger(logURL: fixture.logURL, enabled: true, now: { now })
    logger.record("old")
    now += 31 * day

    logger.isEnabled = false
    logger.flush()
    #expect(!fixture.contents().contains("\"old\""))
    logger.record("ignored")
    logger.flush()
    #expect(!fixture.contents().contains("\"ignored\""))
}

@MainActor
@Test func theLogRotatesAtTheSizeLimitAndAnAgedRotationIsRemoved() async throws {
    let fixture = LogFixture()
    defer { fixture.remove() }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let logger = DiagnosticLogger(logURL: fixture.logURL, enabled: true, now: { now },
                                  rotationSize: 600, archiveCount: 2)
    logger.record("expired")
    now += day
    let large = String(repeating: "x", count: 600)
    logger.record("recent", details: ["value": large])
    logger.record("newer", details: ["value": large])
    logger.record("current")
    logger.flush()
    let older = fixture.directory.appendingPathComponent("stagehand.2.log")
    #expect(try String(contentsOf: older, encoding: .utf8).contains("\"expired\""))
    #expect(fixture.contents().contains("\"current\""))
    let currentSize = try #require(FileManager.default.attributesOfItem(atPath: fixture.logURL.path)[.size] as? Int)
    #expect(currentSize < 600)

    now += 29 * day
    await logger.pruneExpiredEntries()
    let retained = try [older, logger.rotatedLogURL, fixture.logURL]
        .map { try String(contentsOf: $0, encoding: .utf8) }.joined()
    #expect(!retained.contains("\"expired\""))
    #expect(retained.contains("\"recent\""))
    #expect(retained.split(separator: "\n").count == 3)

    now += day
    await logger.pruneExpiredEntries()
    #expect(!FileManager.default.fileExists(atPath: older.path))
    #expect(!FileManager.default.fileExists(atPath: logger.rotatedLogURL.path))
}

@MainActor
@Test func theLogFileIsPrivateToTheUser() throws {
    let fixture = LogFixture()
    defer { fixture.remove() }
    let logger = DiagnosticLogger(logURL: fixture.logURL, enabled: true)
    logger.record("first")
    logger.flush()
    let permissions = try #require(FileManager.default.attributesOfItem(atPath: fixture.logURL.path)[.posixPermissions] as? Int)
    #expect(permissions == 0o600)
}

@MainActor
@Test func writeFailuresBackOffInsteadOfRetryingEveryEvent() throws {
    let fixture = LogFixture()
    defer { fixture.remove() }
    // A regular file where the log directory should be makes every open fail.
    try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
    let blocker = fixture.directory.appendingPathComponent("blocked")
    try Data().write(to: blocker)
    var now = Date(timeIntervalSince1970: 1_000_000)
    let logger = DiagnosticLogger(logURL: blocker.appendingPathComponent("stagehand.log"), enabled: true, now: { now })

    logger.record("one")
    logger.record("two")
    logger.record("three")
    #expect(logger.writeAttempts == 1)
    #expect(logger.writeFailures == 1)

    now += 1
    logger.record("four")
    #expect(logger.writeAttempts == 2)
    #expect(logger.writeFailures == 2)
    now += 1
    logger.record("five")
    #expect(logger.writeAttempts == 2)
    now += 1
    logger.record("six")
    #expect(logger.writeAttempts == 3)
}

@MainActor
@Test func windowGeometryIdentifiesTheAppByBundleIdentifierOnly() throws {
    let fixture = LogFixture()
    defer { fixture.remove() }
    let logger = DiagnosticLogger(logURL: fixture.logURL, enabled: true)
    logger.recordWindowGeometry(
        event: "frame_write_constrained",
        bundleIdentifier: "com.example.editor",
        pid: 42,
        windowID: "42:7",
        requestedFrame: CGRect(x: 1, y: 2, width: 300, height: 200),
        actualFrame: CGRect(x: 1, y: 2, width: 320, height: 200)
    )
    logger.flush()
    let line = try #require(fixture.contents().split(separator: "\n").first)
    let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    let details = try #require(object["details"] as? [String: String])
    #expect(details["bundleIdentifier"] == "com.example.editor")
    #expect(details["pid"] == "42")
    #expect(details["actualWidth"] == "320.0")
    #expect(details["appName"] == nil)
    #expect(!line.contains("appName"))
}

@MainActor
@Test func rotationEvictsOnlyTheOldestArchiveAndClearRemovesAllLogs() throws {
    let fixture = LogFixture()
    defer { fixture.remove() }
    let logger = DiagnosticLogger(logURL: fixture.logURL, enabled: true, rotationSize: 600, archiveCount: 2)
    for index in 0..<3 { logger.record("entry\(index)", details: ["value": String(repeating: "x", count: 600)]) }
    logger.record("current")
    logger.flush()
    let older = fixture.directory.appendingPathComponent("stagehand.2.log")
    #expect(try String(contentsOf: older, encoding: .utf8).contains("entry1"))
    #expect(try String(contentsOf: logger.rotatedLogURL, encoding: .utf8).contains("entry2"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).count == 3)
    logger.clear()
    #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    logger.record("after")
    logger.flush()
    #expect(fixture.contents().contains("\"after\""))
}

/// Retention, close, clear and rotation share the append queue. A pending
/// retention pass must never restore old entries or discard later writes.
@MainActor
@Test func queuedRetentionCannotUndoClearOrReplaceAFreshArchive() throws {
    let fixture = LogFixture()
    defer { fixture.remove() }
    var now = Date(timeIntervalSince1970: 1_000_000)
    let logger = DiagnosticLogger(logURL: fixture.logURL, enabled: true, now: { now }, rotationSize: 300)
    for index in 0..<6 { logger.record("early\(index)") }
    now += 31 * day
    logger.isEnabled = false
    logger.clear()
    logger.isEnabled = true
    for index in 0..<8 { logger.record("fresh\(index)") }
    logger.flush()

    let archive = try String(contentsOf: logger.rotatedLogURL, encoding: .utf8)
    #expect(archive.contains("fresh"))
    #expect(!(archive + fixture.contents()).contains("early"))
    #expect((archive + fixture.contents()).contains("fresh7"))
}

/// Change IDs restart at 1 in every launch, so the analyzer joins events by
/// session, and times them by the monotonic uptime because wall time can step.
@MainActor
@Test func everyEventCarriesTheLaunchSessionAndMonotonicUptime() throws {
    let fixture = LogFixture()
    defer { fixture.remove() }
    var uptime: TimeInterval = 100
    let logger = DiagnosticLogger(logURL: fixture.logURL, enabled: true, uptime: { uptime })
    logger.record("first")
    uptime = 100.25
    logger.record("second", details: ["key": "value"])

    logger.flush()
    let entries = try fixture.contents().split(separator: "\n").map {
        try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
    #expect(entries.map { $0["uptimeMs"] as? Double } == [100_000, 100_250])
    #expect(entries.allSatisfy { $0["session"] as? String == DiagnosticLogger.launchSession })
    #expect(DiagnosticLogger.launchSession.count == 8)
    #expect(DiagnosticLogger(logURL: fixture.logURL, enabled: false).session == logger.session)
}
