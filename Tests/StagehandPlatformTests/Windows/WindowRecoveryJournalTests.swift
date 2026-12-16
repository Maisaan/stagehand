import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import StagehandPlatform

@Test func windowRecoveryJournalKeepsTheFirstFrameAcrossRestarts() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("window-recovery.json")
    let launchDate = Date(timeIntervalSince1970: 1_700_000_000)
    let original = WindowRecoveryRecord(
        windowID: "42:17", bundleIdentifier: "example.app", pid: 42,
        launchDate: launchDate, ownerPID: 99, ownerLaunchDate: launchDate, windowNumber: 17,
        frame: CGRect(x: 10, y: 20, width: 300, height: 200)
    )
    let journal = WindowRecoveryJournal(url: url)
    try journal.save(original)
    let second = WindowRecoveryRecord(
        windowID: "42:18", bundleIdentifier: "example.app", pid: 42,
        launchDate: launchDate, ownerPID: 99, ownerLaunchDate: launchDate, windowNumber: 18,
        frame: CGRect(x: 50, y: 60, width: 400, height: 300)
    )
    try journal.save(second)
    try journal.save(WindowRecoveryRecord(
        windowID: original.windowID, bundleIdentifier: original.bundleIdentifier,
        pid: original.pid, launchDate: launchDate,
        ownerPID: 99, ownerLaunchDate: launchDate, windowNumber: 17,
        frame: CGRect(x: -500, y: 20, width: 300, height: 200)
    ))

    let relaunched = WindowRecoveryJournal(url: url)
    #expect(relaunched.records[original.windowID] == original)
    #expect(original.matchesProcess(bundleIdentifier: "example.app", pid: 42,
                                    launchDate: launchDate))
    #expect(!original.matchesProcess(bundleIdentifier: "example.app", pid: 42,
                                     launchDate: launchDate.addingTimeInterval(1)))
    #expect(!original.matchesProcess(bundleIdentifier: "other.app", pid: 42,
                                     launchDate: launchDate))
    #expect(!original.matchesProcess(bundleIdentifier: "example.app", pid: 43,
                                     launchDate: launchDate))
    #expect(original.isOwnedByProcess(pid: 99, launchDate: launchDate))
    #expect(!original.isOwnedByProcess(pid: 99, launchDate: launchDate.addingTimeInterval(1)))
    try relaunched.remove(windowID: original.windowID)
    #expect(WindowRecoveryJournal(url: url).records == [second.windowID: second])
}

@Test func windowRecoveryJournalRejectsMalformedAndUnidentifiedFrames() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("window-recovery.json")
    try Data("invalid JSON".utf8).write(to: url)
    #expect(WindowRecoveryJournal(url: url).records.isEmpty)

    let invalid = WindowRecoveryRecord(
        windowID: "42:17", bundleIdentifier: "example.app", pid: 42,
        launchDate: Date(), ownerPID: 99, ownerLaunchDate: Date(), windowNumber: 17,
        frame: CGRect(x: 0, y: 0, width: 0, height: 100)
    )
    #expect(throws: WindowRecoveryJournal.JournalError.self) {
        try WindowRecoveryJournal(url: url).save(invalid)
    }
    let otherProcessKey = WindowRecoveryRecord(
        windowID: "43:17", bundleIdentifier: "example.app", pid: 42,
        launchDate: Date(), ownerPID: 99, ownerLaunchDate: Date(), windowNumber: 17,
        frame: CGRect(x: 0, y: 0, width: 100, height: 100)
    )
    #expect(throws: WindowRecoveryJournal.JournalError.self) {
        try WindowRecoveryJournal(url: url).save(otherProcessKey)
    }
    #expect(WindowRecoveryJournal(url: url).records.isEmpty)

    let extreme = WindowRecoveryRecord(
        windowID: "42:17", bundleIdentifier: "example.app", pid: 42,
        launchDate: Date(), ownerPID: 99, ownerLaunchDate: Date(), windowNumber: 17,
        frame: CGRect(x: 1_000_000, y: 0, width: 100, height: 100)
    )
    try JSONEncoder().encode([extreme]).write(to: url)
    #expect(WindowRecoveryJournal(url: url).records.isEmpty)
}

@Test func windowRecoveryJournalKeepsReadableRecordsAndPreservesAnUnreadableFile() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("window-recovery.json")
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let valid = WindowRecoveryRecord(
        windowID: "42:17", bundleIdentifier: "example.app", pid: 42,
        launchDate: date, ownerPID: 99, ownerLaunchDate: date, windowNumber: 17,
        frame: CGRect(x: 10, y: 20, width: 300, height: 200)
    )
    let validJSON = String(decoding: try JSONEncoder().encode(valid), as: UTF8.self)
    try Data("[\(validJSON), {\"windowID\": \"43:1\", \"futureField\": true}]".utf8).write(to: url)
    #expect(WindowRecoveryJournal(url: url).records == [valid.windowID: valid])

    try Data("{ truncated".utf8).write(to: url)
    let journal = WindowRecoveryJournal(url: url)
    try journal.save(valid)
    let preserved = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        .filter { $0.hasPrefix("window-recovery.unreadable") }
    #expect(preserved.count == 1)
    #expect(WindowRecoveryJournal(url: url).records == [valid.windowID: valid])
}

@Test func windowRecoveryJournalAcceptsAFallbackKeyOnceTheWindowNumberIsKnown() throws {
    let (directory, url, _) = try journalFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let fallback = WindowRecoveryRecord(
        windowID: "42:fallback:3", bundleIdentifier: "example.app", pid: 42,
        launchDate: date, ownerPID: 99, ownerLaunchDate: date, windowNumber: 17,
        frame: CGRect(x: 10, y: 20, width: 300, height: 200)
    )
    try WindowRecoveryJournal(url: url).save(fallback)
    #expect(WindowRecoveryJournal(url: url).records == [fallback.windowID: fallback])
}

@Test func recoveryRecordRequiresEveryIdentityBeforeAWindowIsMoved() {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let frame = CGRect(x: 10, y: 20, width: 300, height: 200)
    let complete = WindowRecoveryRecord.validated(
        windowID: "42:17", bundleIdentifier: "example.app", pid: 42, windowNumber: 17,
        launchDate: date, ownerPID: 99, ownerLaunchDate: date, frame: frame
    )
    #expect(complete?.windowID == "42:17")
    #expect(complete?.isValid == true)
    #expect(WindowRecoveryRecord.validated(
        windowID: "42:fallback:1", bundleIdentifier: "example.app", pid: 42, windowNumber: nil,
        launchDate: date, ownerPID: 99, ownerLaunchDate: date, frame: frame
    ) == nil)
    #expect(WindowRecoveryRecord.validated(
        windowID: "42:17", bundleIdentifier: "example.app", pid: 42, windowNumber: 17,
        launchDate: nil, ownerPID: 99, ownerLaunchDate: date, frame: frame
    ) == nil)
    #expect(WindowRecoveryRecord.validated(
        windowID: "42:17", bundleIdentifier: "example.app", pid: 42, windowNumber: 17,
        launchDate: date, ownerPID: 99, ownerLaunchDate: nil, frame: frame
    ) == nil)
    #expect(WindowRecoveryRecord.validated(
        windowID: "42:17", bundleIdentifier: "", pid: 42, windowNumber: 17,
        launchDate: date, ownerPID: 99, ownerLaunchDate: date, frame: frame
    ) == nil)
    #expect(WindowRecoveryRecord.validated(
        windowID: "42:17", bundleIdentifier: "example.app", pid: 42, windowNumber: 17,
        launchDate: date, ownerPID: 99, ownerLaunchDate: date, frame: CGRect(x: 0, y: 0, width: 0, height: 10)
    ) == nil)
}

@Test func recoverySearchDistinguishesAbsentFromUnidentifiable() {
    let first = AXUIElementCreateApplication(1)
    let second = AXUIElementCreateApplication(2)
    let elements = [first, second]
    switch RecoverySearch.match(elements, numbers: [5, 7], target: 7, identityAvailable: true) {
    case .found(let element): #expect(CFEqual(element, second))
    default: Issue.record("Expected the element whose number matched")
    }
    switch RecoverySearch.match(elements, numbers: [5, 7], target: 9, identityAvailable: true) {
    case .absent: break
    default: Issue.record("A number missing from a readable list means the window closed")
    }
    switch RecoverySearch.match(elements, numbers: [nil, nil], target: 7, identityAvailable: false) {
    case .unavailable: break
    default: Issue.record("Nil identities from a missing symbol must keep the record")
    }
    switch RecoverySearch.match([], numbers: [], target: 7, identityAvailable: false) {
    case .unavailable: break
    default: Issue.record("An empty list is still not evidence without identities")
    }
}

@Test func anUnreadableWindowNumberKeepsTheRecordUnlessWindowServerKnowsNoSuchWindow() {
    let elements = [AXUIElementCreateApplication(1), AXUIElementCreateApplication(2)]
    func search(_ placement: NativeSpaces.Placement) -> RecoverySearch {
        RecoverySearch.match(elements, numbers: [5, nil], target: 9, identityAvailable: true,
                                   targetPlacement: { placement })
    }
    for placement in [NativeSpaces.Placement.currentSpace, .unknown] {
        if case .unavailable = search(placement) {} else { Issue.record("\(placement) must keep the record") }
    }
    if case .absent = search(.nowhere) {} else { Issue.record("WindowServer knows no such window") }
    if case .fullScreen = search(.fullScreen) {} else { Issue.record("Full screen") }
    if case .onOtherSpace = search(.otherSpace) {} else { Issue.record("On another Space") }
}

@MainActor @Test func aWindowMissingFromTheListIsPlacedByItsSpaces() {
    typealias Space = NativeSpaces.Space
    let desktop = Space(id: 1, type: 0), other = Space(id: 7, type: 0)
    let fullScreen = Space(id: 1384, type: NativeSpaces.fullScreenSpaceType)
    #expect(NativeSpaces.placement(of: [fullScreen], currentSpaces: [1]) == .fullScreen)
    #expect(NativeSpaces.placement(of: [desktop], currentSpaces: [1384]) == .otherSpace)
    #expect(NativeSpaces.placement(of: [other, fullScreen], currentSpaces: [1]) == .otherSpace)
    #expect(NativeSpaces.placement(of: [desktop], currentSpaces: [1]) == .currentSpace)
    #expect(NativeSpaces.placement(of: [], currentSpaces: [1]) == .nowhere)
    #expect(NativeSpaces.placement(of: nil, currentSpaces: [1]) == .unknown)
    #expect(NativeSpaces.placement(of: [desktop], currentSpaces: []) == .unknown)
    #expect(NativeSpaces.placement(of: [other], currentSpaces: [1, 7]) == .currentSpace)
    #expect(NativeSpaces.placement(of: [other], currentSpaces: [1, 9]) == .otherSpace)

    let elements = [AXUIElementCreateApplication(1)]
    func search(_ placement: NativeSpaces.Placement) -> RecoverySearch {
        RecoverySearch.match(elements, numbers: [5], target: 9, identityAvailable: true,
                                   targetPlacement: { placement })
    }
    if case .fullScreen = search(.fullScreen) {} else { Issue.record("Full screen") }
    if case .onOtherSpace = search(.otherSpace) {} else { Issue.record("On another Space") }
    for placement in [NativeSpaces.Placement.currentSpace, .nowhere, .unknown] {
        if case .absent = search(placement) {} else { Issue.record("\(placement) stays absent") }
    }
    var asked = false
    _ = RecoverySearch.match(elements, numbers: [9], target: 9, identityAvailable: true,
                                   targetPlacement: { asked = true; return .unknown })
    #expect(!asked)
    #expect(NativeSpaces.placement(of: NativeSpaces.spaces(windowNumber: UInt32.max),
                                   currentSpaces: NativeSpaces.currentSpaces()) != .otherSpace)
}

private func journalFixture() throws -> (directory: URL, url: URL, record: WindowRecoveryRecord) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let record = WindowRecoveryRecord(
        windowID: "42:17", bundleIdentifier: "example.app", pid: 42,
        launchDate: date, ownerPID: 99, ownerLaunchDate: date, windowNumber: 17,
        frame: CGRect(x: 10, y: 20, width: 300, height: 200)
    )
    return (directory, directory.appendingPathComponent("window-recovery.json"), record)
}

@Test func windowRecoveryJournalRefusesToSaveAfterAReadErrorOtherThanMissingFile() throws {
    let (directory, url, record) = try journalFixture()
    defer { try? FileManager.default.removeItem(at: directory) }

    let missing = WindowRecoveryJournal(url: url)
    #expect(missing.failure == nil)
    try missing.save(record)
    #expect(WindowRecoveryJournal(url: url).records == [record.windowID: record])

    let blocked = directory.appendingPathComponent("blocked.json")
    try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
    let journal = WindowRecoveryJournal(url: blocked)
    #expect(journal.failure != nil)
    #expect(throws: WindowRecoveryJournal.JournalError.self) { try journal.save(record) }
    #expect(journal.records.isEmpty)
}

@Test func windowRecoveryJournalRefusesToSaveWhenAnUnreadableFileCannotBeSetAside() throws {
    let (directory, url, record) = try journalFixture()
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }
    try Data("{ truncated".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    let journal = WindowRecoveryJournal(url: url)
    #expect(journal.failure != nil)
    #expect(throws: WindowRecoveryJournal.JournalError.self) { try journal.save(record) }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    #expect(try Data(contentsOf: url) == Data("{ truncated".utf8))
}

@Test func windowRecoveryJournalKeepsOnlyTheNewestQuarantinedFiles() throws {
    let (directory, url, record) = try journalFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    for index in 0..<WindowRecoveryJournal.quarantineLimit + 2 {
        let name = "\(WindowRecoveryJournal.quarantinePrefix)\(1_000_000 + index)-old.json"
        try Data("old".utf8).write(to: directory.appendingPathComponent(name))
    }
    try Data("{ truncated".utf8).write(to: url)
    let journal = WindowRecoveryJournal(url: url)
    #expect(journal.failure == nil)
    try journal.save(record)
    let quarantined = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        .filter { $0.hasPrefix(WindowRecoveryJournal.quarantinePrefix) }.sorted()
    #expect(quarantined.count == WindowRecoveryJournal.quarantineLimit)
    let newest = try #require(quarantined.last)
    #expect(try Data(contentsOf: directory.appendingPathComponent(newest)) == Data("{ truncated".utf8))
    #expect(!quarantined.contains("\(WindowRecoveryJournal.quarantinePrefix)1000000-old.json"))
}

@Test func windowRecoveryJournalIsOwnerReadableOnlyAndNeedsApplicationSupport() throws {
    let (directory, url, record) = try journalFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    try WindowRecoveryJournal(url: url).save(record)
    let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
    try WindowRecoveryJournal(url: url).remove(windowID: record.windowID)
    let afterRemove = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(afterRemove == 0o600)

    let unavailable = WindowRecoveryJournal(url: nil)
    #expect(unavailable.failure == .noStorage)
    #expect(throws: WindowRecoveryJournal.JournalError.self) { try unavailable.save(record) }
}

@Test func windowRecoveryJournalWritesHeldRemovalsWhenTheBatchEnds() throws {
    let (directory, url, record) = try journalFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = WindowRecoveryJournal(url: url)
    try journal.save(record)

    journal.writingRemovalsOnce {
        #expect(throws: Never.self) { try journal.remove(windowID: record.windowID) }
        #expect(journal.records.isEmpty)
        #expect(WindowRecoveryJournal(url: url).records == [record.windowID: record])
    }
    #expect(WindowRecoveryJournal(url: url).records.isEmpty)
}

@Test func windowRecoveryJournalKeepsHeldRemovalsThatCouldNotBeWritten() throws {
    let (directory, url, record) = try journalFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = WindowRecoveryJournal(url: url)
    try journal.save(record)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: url.deletingLastPathComponent().path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.deletingLastPathComponent().path) }

    journal.writingRemovalsOnce { try? journal.remove(windowID: record.windowID) }
    #expect(journal.records == [record.windowID: record])
}

@Test func windowRecoveryJournalBatchesMultipleRemovalsIntoOneWrite() throws {
    let (directory, url, first) = try journalFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let second = WindowRecoveryRecord(
        windowID: "42:18", bundleIdentifier: first.bundleIdentifier, pid: first.pid,
        launchDate: first.launchDate, ownerPID: first.ownerPID, ownerLaunchDate: first.ownerLaunchDate,
        windowNumber: 18, frame: first.frame
    )
    let third = WindowRecoveryRecord(
        windowID: "42:19", bundleIdentifier: first.bundleIdentifier, pid: first.pid,
        launchDate: first.launchDate, ownerPID: first.ownerPID, ownerLaunchDate: first.ownerLaunchDate,
        windowNumber: 19, frame: first.frame
    )
    let journal = WindowRecoveryJournal(url: url)
    try journal.save(first)
    try journal.save(second)
    try journal.save(third)

    try journal.remove(windowIDs: [first.windowID, second.windowID, "99:99"])
    #expect(journal.records == [third.windowID: third])
    #expect(WindowRecoveryJournal(url: url).records == [third.windowID: third])
    let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
}
