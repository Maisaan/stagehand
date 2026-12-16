import Foundation

/// A preferences domain that lives in a temporary folder instead of ~/Library/Preferences.
struct TemporaryDefaults {
    let suiteName: String
    let defaults: UserDefaults
    private let directory: URL

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("stagehand-tests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // cfprefsd treats an absolute path as the domain's plist; a named suite leaves an empty plist in ~/Library/Preferences even after removePersistentDomain.
        suiteName = directory.appendingPathComponent("preferences").path
        defaults = UserDefaults(suiteName: suiteName)!
    }

    func remove() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }
}
