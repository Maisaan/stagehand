import CoreGraphics
import Foundation
import Testing
@testable import StagehandPlatform

@Test func aRecordFromAnEarlierProcessIsReplacedOnDiskBeforeTheWindowMoves() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("window-recovery.json")
    let earlierLaunch = Date(timeIntervalSince1970: 1_700_000_000)
    let currentLaunch = earlierLaunch.addingTimeInterval(3_600)
    func record(launchDate: Date, frame: CGRect) -> WindowRecoveryRecord {
        WindowRecoveryRecord(windowID: "42:17", bundleIdentifier: "example.app", pid: 42,
                             launchDate: launchDate, ownerPID: 99, ownerLaunchDate: launchDate,
                             windowNumber: 17, frame: frame)
    }
    let stale = record(launchDate: earlierLaunch, frame: CGRect(x: -900, y: 20, width: 300, height: 200))
    let current = record(launchDate: currentLaunch, frame: CGRect(x: 40, y: 60, width: 500, height: 400))
    let journal = WindowRecoveryJournal(url: url)
    try journal.save(stale)

    try journal.save(current)
    #expect(journal.records[current.windowID] == stale)

    try journal.replace(current)
    #expect(journal.records[current.windowID] == current)
    #expect(WindowRecoveryJournal(url: url).records == [current.windowID: current])
}
