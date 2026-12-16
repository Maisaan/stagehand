import AppKit
import StagehandCore
import StagehandPlatform

struct WorkspaceLayoutStore {
    static let currentVersion = 3

    fileprivate struct SavedLayout: Codable, Sendable {
        var version: Int
        var state: WorkspaceState
        var processLaunchDates: [String: Date]
        var preferredHeights: [String: Double]

        init(version: Int, state: WorkspaceState, processLaunchDates: [String: Date],
             preferredHeights: [String: Double]) {
            self.version = version
            self.state = state
            self.processLaunchDates = processLaunchDates
            self.preferredHeights = preferredHeights
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
            state = try container.decode(WorkspaceState.self, forKey: .state)
            processLaunchDates = try container.decode([String: Date].self, forKey: .processLaunchDates)
            preferredHeights = try container.decodeIfPresent([String: Double].self, forKey: .preferredHeights) ?? [:]
        }
    }

    static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Stagehand/workspace-layout.json")
    }

    let url: URL
    let launchDate: (Int32) -> Date?
    private let writer = WorkspaceLayoutWriter()

    init(url: URL = WorkspaceLayoutStore.defaultURL,
         launchDate: @escaping (Int32) -> Date? = { ProcessLaunchDate.launchDate(pid: $0) }) {
        self.url = url
        self.launchDate = launchDate
    }

    func save(_ state: WorkspaceState, windows: [WindowRecord],
              preferredHeights: [String: CGFloat] = [:]) throws {
        let payload = preparedPayload(state, windows: windows, preferredHeights: preferredHeights)
        try writer.writeSynchronously(payload, to: url)
    }

    func saveInBackground(_ state: WorkspaceState, windows: [WindowRecord],
                          preferredHeights: [String: CGFloat] = [:],
                          onError: @escaping @Sendable (any Error) -> Void = { _ in }) {
        let payload = preparedPayload(state, windows: windows, preferredHeights: preferredHeights)
        writer.writeAsynchronously(payload, to: url, onError: onError)
    }

    func flush() {
        writer.flush()
    }

    private func preparedPayload(_ state: WorkspaceState, windows: [WindowRecord],
                                 preferredHeights: [String: CGFloat]) -> SavedLayout {
        var launchDates: [String: Date] = [:]
        for window in windows {
            if let date = launchDate(window.pid) { launchDates[window.id] = date }
        }
        var saved = state
        saved.isPaused = false
        saved.reconcile(windowIDs: saved.spaces.flatMap(\.windowIDs).filter { launchDates[$0] != nil })
        return SavedLayout(
            version: Self.currentVersion,
            state: saved,
            processLaunchDates: launchDates,
            preferredHeights: preferredHeights.filter { launchDates[$0.key] != nil }
                .mapValues(Double.init)
        )
    }

    enum LoadResult: Equatable {
        case restored(WorkspaceState, preferredHeights: [String: CGFloat] = [:])
        case unavailable(reason: String)
    }

    func load(windows: [WindowRecord]) -> LoadResult {
        writer.flush()
        guard let data = try? Data(contentsOf: url) else { return .unavailable(reason: "no_saved_layout") }
        guard let saved = try? JSONDecoder().decode(SavedLayout.self, from: data) else {
            return .unavailable(reason: setAside(because: "unreadable"))
        }
        guard saved.version == Self.currentVersion else {
            return .unavailable(reason: setAside(because: "version_\(saved.version)_unsupported"))
        }
        let pids = Dictionary(windows.map { ($0.id, $0.pid) }, uniquingKeysWith: { first, _ in first })
        let survivingIDs = saved.state.spaces.flatMap(\.windowIDs).filter { id in
            guard let pid = pids[id], let savedDate = saved.processLaunchDates[id] else { return false }
            return launchDate(pid) == savedDate
        }
        guard !survivingIDs.isEmpty else {
            let savedCount = Set(saved.state.spaces.flatMap(\.windowIDs)).count
            let discovered = saved.state.spaces.flatMap(\.windowIDs).filter { pids[$0] != nil }.count
            return .unavailable(reason: "no_surviving_windows saved=\(savedCount) discovered=\(discovered)")
        }
        var state = saved.state
        state.reconcile(windowIDs: survivingIDs)
        let surviving = Set(survivingIDs)
        return .restored(state, preferredHeights: saved.preferredHeights
            .filter { surviving.contains($0.key) && $0.value.isFinite && $0.value > 0 }
            .mapValues { CGFloat($0) })
    }

    func unreadableURL(at date: Date = Date()) -> URL {
        let name = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent()
            .appendingPathComponent("\(name).unreadable-\(Int(date.timeIntervalSince1970)).json")
    }

    private func setAside(because reason: String) -> String {
        let preserved = unreadableURL()
        do {
            try FileManager.default.moveItem(at: url, to: preserved)
            return "\(reason) moved_aside=\(preserved.lastPathComponent)"
        } catch {
            NSLog("Stagehand could not set aside the unreadable layout file: %@", error.localizedDescription)
            return "\(reason) move_aside_failed"
        }
    }
}

private final class WorkspaceLayoutWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.stagehand.layout-store", qos: .utility)
    private let lock = NSLock()
    private var latestGeneration: UInt64 = 0

    func writeSynchronously(_ payload: WorkspaceLayoutStore.SavedLayout, to url: URL) throws {
        lock.withLock { latestGeneration &+= 1 }
        try queue.sync { try Self.write(payload, to: url) }
    }

    func writeAsynchronously(_ payload: WorkspaceLayoutStore.SavedLayout, to url: URL,
                             onError: @escaping @Sendable (any Error) -> Void) {
        let generation: UInt64 = lock.withLock {
            latestGeneration &+= 1
            return latestGeneration
        }
        queue.async {
            guard self.isLatest(generation) else { return }
            do {
                try Self.write(payload, to: url)
            } catch {
                onError(error)
            }
        }
    }

    func flush() {
        queue.sync {}
    }

    private func isLatest(_ generation: UInt64) -> Bool {
        lock.withLock { generation == latestGeneration }
    }

    private static func write(_ payload: WorkspaceLayoutStore.SavedLayout, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(payload)
        try PrivateFile.replace(url, with: data, temporarySuffix: "save")
    }
}
