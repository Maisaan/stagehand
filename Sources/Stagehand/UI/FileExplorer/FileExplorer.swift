import AppKit
import QuickLookThumbnailing
import SwiftUI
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

struct FileExplorerView: View {
    @ObservedObject var explorer: FileExplorer
    let notchWidth: CGFloat
    let headerHeight: CGFloat
    @FocusState private var editing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: headerHeight)
                .overlay(alignment: .bottom) { Color.white.opacity(0.08).frame(height: 1) }
                .padding(.horizontal, 12)
            if let message = explorer.message {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                rows
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .task(id: explorer.folder) { await explorer.load() }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Group {
                if explorer.searching {
                    TextField("Search", text: $explorer.query)
                        .textFieldStyle(.plain)
                        .focused($editing)
                        .onAppear { editing = true }
                } else {
                    HStack(spacing: 3) {
                        if let parent = explorer.path.dropLast().last {
                            Button { explorer.go(to: parent) } label: {
                                Image(systemName: explorer.path.count == 2 ? "house.fill" : "chevron.left")
                                    .frame(width: 22, height: 28)
                            }
                            .help("Back to \(parent.lastPathComponent)")
                            if explorer.path.count == 2 {
                                PhosphorIcon(.caretRight).frame(width: 10, height: 10).opacity(0.6)
                            }
                        }
                        Text(explorer.folder.lastPathComponent)
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.white).fontWeight(.semibold)
                            .help(explorer.folder.path)
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            // Keep the physical camera clear. Both wings have equal widths.
            Color.clear.frame(width: notchWidth)
            HStack(spacing: 5) {
                Button {
                    if explorer.searching { explorer.endSearch() } else { explorer.searching = true }
                } label: {
                    Image(systemName: explorer.searching ? "xmark" : "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .help(explorer.searching ? "Close search" : "Search this folder")
                Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 13)
                Button { explorer.onDismiss?() } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .help("Collapse file explorer")
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        }
        .buttonStyle(ResponsiveButtonStyle(reduceMotion: reduceMotion, configuration: .default))
        .font(.system(size: 12.5))
        .foregroundStyle(.white.opacity(0.75))
    }

    private var rows: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: FileExplorerPlacement.rowSpacing) {
                    ForEach(explorer.items) { item in
                        ExplorerRow(item: item, explorer: explorer)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: explorer.selection) { _, selection in
                if let selection { reader.scrollTo(selection) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, FileExplorerPlacement.listTop)
        .padding(.bottom, FileExplorerPlacement.listBottom)
    }
}

private struct ExplorerRow: View {
    let item: ExplorerItem
    @ObservedObject var explorer: FileExplorer
    @State private var icon: NSImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        HStack(spacing: 9) {
            Color.clear.frame(width: 24, height: 24)
                .overlay {
                    if let icon { Image(nsImage: icon).resizable().scaledToFit() }
                }
                .task {
                    icon = NSWorkspace.shared.icon(forFile: item.url.path)
                    guard item.isImage else { return }
                    let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 24, height: 24),
                                                              scale: scale, representationTypes: .thumbnail)
                    if let preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                        icon = preview.nsImage
                    }
                }
            Text(item.name).lineLimit(1).truncationMode(.middle)
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.91))
            Spacer(minLength: 0)
            if item.isFolder {
                PhosphorIcon(.caretRight).frame(width: 10, height: 10)
            } else {
                Text(item.age(at: Date())).font(.system(size: 11))
            }
        }
        .foregroundStyle(.white.opacity(0.46))
        .padding(.leading, 6).padding(.trailing, 11)
        .frame(height: FileExplorerPlacement.rowHeight)
        .background(explorer.selection == item.url ? StagehandStyle.selectedFill : .clear,
                    in: RoundedRectangle(cornerRadius: StagehandStyle.Corner.card, style: .continuous))
        .overlay {
            FileDragSource(url: item.url) { clicks in
                explorer.selection = item.url
                if item.isFolder || clicks == 2 { explorer.activate(item) }
            }
        }
        .onHover { if $0 { explorer.selection = item.url } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { explorer.activate(item) }
    }
}
