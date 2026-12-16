import Foundation
import CoreGraphics

struct WindowRecoveryRecord: Codable, Equatable {
    let windowID: String
    let bundleIdentifier: String
    let pid: Int32
    let launchDate: Date
    let ownerPID: Int32
    let ownerLaunchDate: Date
    let windowNumber: UInt32
    let frame: CGRect

    var isValid: Bool {
        pid > 0 && windowNumber > 0 && ownerPID > 0 &&
        (windowID == "\(pid):\(windowNumber)" || windowID.hasPrefix("\(pid):fallback:")) &&
        !bundleIdentifier.isEmpty &&
        AccessibilityValues.isPlausibleCoordinate(frame.minX) && AccessibilityValues.isPlausibleCoordinate(frame.minY) &&
        AccessibilityValues.isPlausibleCoordinate(frame.width) && AccessibilityValues.isPlausibleCoordinate(frame.height) &&
        frame.width > 0 && frame.height > 0
    }

    static func validated(
        windowID: String, bundleIdentifier: String, pid: pid_t, windowNumber: CGWindowID?,
        launchDate: Date?, ownerPID: pid_t, ownerLaunchDate: Date?, frame: CGRect
    ) -> WindowRecoveryRecord? {
        guard let windowNumber, let launchDate, let ownerLaunchDate, !bundleIdentifier.isEmpty else { return nil }
        let record = WindowRecoveryRecord(
            windowID: windowID, bundleIdentifier: bundleIdentifier, pid: pid, launchDate: launchDate,
            ownerPID: ownerPID, ownerLaunchDate: ownerLaunchDate, windowNumber: windowNumber, frame: frame
        )
        return record.isValid ? record : nil
    }

    func matchesProcess(bundleIdentifier: String?, pid: Int32, launchDate: Date?) -> Bool {
        isValid && self.bundleIdentifier == bundleIdentifier && self.pid == pid &&
        self.launchDate == launchDate
    }

    func isOwnedByProcess(pid: Int32, launchDate: Date?) -> Bool {
        ownerPID == pid && ownerLaunchDate == launchDate
    }
}

final class WindowRecoveryJournal {
    enum JournalError: Error, Equatable {
        case invalidRecord
        case unreadable(String)
        case noStorage
    }

    static let quarantineLimit = 5
    static let quarantinePrefix = "window-recovery.unreadable-"

    static var defaultURL: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("Stagehand/window-recovery.json")
    }

    private(set) var records: [String: WindowRecoveryRecord] = [:]
    private(set) var failure: JournalError?
    private var holdsRemovalWrites = false
    private let url: URL?

    convenience init() {
        self.init(url: WindowRecoveryJournal.defaultURL)
    }

    init(url: URL?) {
        self.url = url
        guard let url else {
            failure = .noStorage
            return
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == ENOENT {
            return
        } catch {
            failure = .unreadable(error.localizedDescription)
            return
        }
        guard let decoded = try? JSONDecoder().decode([LossyRecord].self, from: data) else {
            let preserved = url.deletingLastPathComponent().appendingPathComponent(
                "\(Self.quarantinePrefix)\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json"
            )
            do {
                try FileManager.default.moveItem(at: url, to: preserved)
            } catch {
                failure = .unreadable(error.localizedDescription)
                return
            }
            Self.pruneQuarantine(in: url.deletingLastPathComponent())
            return
        }
        for record in decoded.compactMap(\.record) where record.isValid {
            records[record.windowID] = record
        }
    }

    private struct LossyRecord: Decodable {
        let record: WindowRecoveryRecord?
        init(from decoder: any Decoder) throws {
            record = try? WindowRecoveryRecord(from: decoder)
        }
    }

    func save(_ record: WindowRecoveryRecord) throws {
        try checkWritable(record)
        guard records[record.windowID] == nil else { return }
        try store(record)
    }

    func replace(_ record: WindowRecoveryRecord) throws {
        try checkWritable(record)
        try store(record)
    }

    private func checkWritable(_ record: WindowRecoveryRecord) throws {
        guard record.isValid else { throw JournalError.invalidRecord }
        if let failure { throw failure }
    }

    private func store(_ record: WindowRecoveryRecord) throws {
        var updated = records
        updated[record.windowID] = record
        try write(updated)
        records = updated
    }

    func remove(windowID: String) throws {
        try remove(windowIDs: [windowID])
    }

    func remove(windowIDs: Set<String>) throws {
        let present = windowIDs.filter { records[$0] != nil }
        guard !present.isEmpty else { return }
        var updated = records
        for id in present { updated.removeValue(forKey: id) }
        if !holdsRemovalWrites { try write(updated) }
        records = updated
    }

    func writingRemovalsOnce(_ body: () -> Void) {
        let onDisk = records
        holdsRemovalWrites = true
        body()
        holdsRemovalWrites = false
        guard records != onDisk else { return }
        do { try write(records) } catch { records.merge(onDisk) { current, _ in current } }
    }

    private func write(_ records: [String: WindowRecoveryRecord]) throws {
        guard let url else { throw JournalError.noStorage }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(Array(records.values))
        try PrivateFile.replace(url, with: data, temporarySuffix: "journal")
    }

    private static func pruneQuarantine(in directory: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let quarantined = names.filter { $0.hasPrefix(quarantinePrefix) && $0.hasSuffix(".json") }.sorted()
        guard quarantined.count > quarantineLimit else { return }
        for name in quarantined.prefix(quarantined.count - quarantineLimit) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
