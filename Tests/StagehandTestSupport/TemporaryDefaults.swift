import Foundation

public struct TemporaryDefaults {
    public let suiteName: String
    public let defaults: UserDefaults
    private let directory: URL

    public init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("stagehand-tests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = directory.appendingPathComponent("preferences").path
        defaults = UserDefaults(suiteName: suiteName)!
    }

    public func remove() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }
}
