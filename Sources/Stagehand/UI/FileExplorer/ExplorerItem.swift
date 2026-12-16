import Foundation
import UniformTypeIdentifiers

struct ExplorerItem: Identifiable, Sendable {
    let url: URL
    let isFolder: Bool
    let isImage: Bool
    let modified: Date?
    var id: URL { url }
    var name: String { url.lastPathComponent }

    static func contents(of folder: URL) throws -> [Self] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey,
                                         .contentTypeKey, .ubiquitousItemDownloadingStatusKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        return try urls.map { url in
            try Task.checkCancellation()
            let values = try? url.resourceValues(forKeys: keys)
            return Self(url: url,
                        isFolder: values?.isDirectory == true && values?.isPackage != true,
                        isImage: values?.contentType?.conforms(to: .image) == true &&
                            values?.ubiquitousItemDownloadingStatus != .notDownloaded,
                        modified: values?.contentModificationDate)
        }.sorted {
            if $0.modified != $1.modified { return ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func age(at now: Date) -> String {
        guard let modified else { return "" }
        let seconds = Int(now.timeIntervalSince(modified))
        if seconds < 60 { return "Just now" }
        if Calendar.current.isDate(modified, inSameDayAs: now) {
            return seconds < 3600 ? "\(seconds / 60)m" : "\(seconds / 3600)h"
        }
        if let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now),
           Calendar.current.isDate(modified, inSameDayAs: yesterday) { return "Yesterday" }
        return modified.formatted(.dateTime.month(.abbreviated).day())
    }
}
