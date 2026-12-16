import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class FileExplorer: ObservableObject {
    @Published private(set) var path: [URL]
    @Published private(set) var items: [ExplorerItem] = []
    @Published private(set) var message: String?
    @Published var selection: URL?
    @Published var searching = false
    @Published var query = "" { didSet { filter() } }
    private var contents: [ExplorerItem]?
    private var preferredSelection: URL?
    var onDismiss: (() -> Void)?
    var onListingChange: (() -> Void)?

    init(home: URL, desktop: URL) {
        path = [home, desktop]
    }

    var folder: URL { path[path.count - 1] }

    func load() async {
        let directory = folder
        let listing = Task.detached(priority: .userInitiated) { try ExplorerItem.contents(of: directory) }
        do {
            let files = try await withTaskCancellationHandler {
                try await listing.value
            } onCancel: { listing.cancel() }
            guard !Task.isCancelled, directory == folder else { return }
            contents = files
            filter()
            if let preferredSelection, items.contains(where: { $0.url == preferredSelection }) {
                selection = preferredSelection
            }
            preferredSelection = nil
        } catch {
            guard !Task.isCancelled, directory == folder else { return }
            message = (error as? CocoaError)?.code == .fileReadNoPermission
                ? "Allow folder access in System Settings → Privacy & Security → Files and Folders."
                : "Couldn’t read this folder."
            onListingChange?()
        }
    }

    func go(to directory: URL) {
        if let index = path.firstIndex(of: directory) {
            guard index < path.count - 1 else { return }
            preferredSelection = path[index + 1]
            path.removeSubrange((index + 1)...)
        } else {
            preferredSelection = nil
            path.append(directory)
        }
        contents = nil
        items = []
        selection = nil
        searching = false
        query = ""
        message = nil
    }

    func activate(_ item: ExplorerItem) {
        if item.isFolder {
            go(to: item.url)
        } else {
            onDismiss?()
            NSWorkspace.shared.open(item.url)
        }
    }

    func moveSelection(by offset: Int) {
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.url == selection } ?? 0
        selection = items[min(max(index + offset, 0), items.count - 1)].url
    }

    func endSearch() {
        searching = false
        query = ""
    }

    private func filter() {
        // A search during loading or after an access error has no listing to filter.
        guard let contents else { return }
        items = query.isEmpty ? contents : contents.filter { $0.name.localizedStandardContains(query) }
        selection = items.first?.url
        message = items.isEmpty ? (query.isEmpty ? "Empty folder" : "No matching files") : nil
        onListingChange?()
    }
}
