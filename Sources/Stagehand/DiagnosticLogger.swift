import Foundation

/// One JSON object per line in ~/Library/Logs/Stagehand/stagehand.log.
///
/// Capture event order and timing on the main actor. One writer owns all files,
/// including rotation and retention, so a prune cannot race a clear or append.
@MainActor
final class DiagnosticLogger {
    static let defaultPruneInterval: Duration = .seconds(60 * 60)
    static let defaultRotationSize = 5 * 1024 * 1024
    private let queue = DispatchQueue(label: "dev.stagehand.diagnostic-log", qos: .utility)
    private let file: DiagnosticLogFile
    var writeFailures: Int { queue.sync { file.writeFailures } }
    var writeAttempts: Int { queue.sync { file.writeAttempts } }
    var rotatedLogURL: URL { file.archives[0] }

    static var defaultLogURL: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return library.appendingPathComponent("Logs/Stagehand/stagehand.log")
    }

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue, !isEnabled else { return }
            let date = now()
            queue.async { [file] in
                file.closeHandle()
                file.prune(at: date)
            }
        }
    }
    let logURL: URL
    /// Joins events of one launch: change IDs restart at 1 in every process.
    let session: String
    private let now: () -> Date
    private let uptime: () -> TimeInterval
    private var pruneTimer: Task<Void, Never>?

    static let launchSession = String(format: "%08x", UInt32.random(in: .min ... .max))

    init(logURL: URL = DiagnosticLogger.defaultLogURL, enabled: Bool, now: @escaping () -> Date = Date.init,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         session: String = DiagnosticLogger.launchSession,
         pruneInterval: Duration = DiagnosticLogger.defaultPruneInterval,
         rotationSize: Int = DiagnosticLogger.defaultRotationSize,
         archiveCount: Int? = nil) {
        self.logURL = logURL
        isEnabled = enabled
        self.now = now
        self.uptime = uptime
        self.session = session
        // A custom --diagnostic-log path only reserves its original .1 sibling.
        let count = archiveCount ?? (logURL == Self.defaultLogURL ? 60 : 1)
        file = DiagnosticLogFile(logURL: logURL, rotationSize: max(1, rotationSize), archiveCount: max(1, count))
        let date = now()
        queue.async { [file] in file.prune(at: date) }
        pruneTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: pruneInterval) } catch { return }
                guard let self else { return }
                await self.pruneExpiredEntries()
            }
        }
    }

    /// Benchmark hook: sees each event name with its uptime, logged or not.
    var eventObserver: ((String) -> Void)?

    /// Benchmark hook for an event that is never written to the log.
    func observe(_ event: String) {
        eventObserver?(event)
    }

    /// The latest event and when it was recorded (system uptime), logged or not.
    /// A main_thread_stall names it as the phase that blocked.
    private(set) var lastEvent: (name: String, uptime: TimeInterval)?

    func record(_ event: String, details: @autoclosure () -> [String: String] = [:]) {
        eventObserver?(event)
        if event != "main_thread_stall" { lastEvent = (event, ProcessInfo.processInfo.systemUptime) }
        guard isEnabled else { return }
        let timestamp = now()
        let entry = DiagnosticLogFile.Entry(
            timestamp: timestamp,
            uptimeMs: (uptime() * 1_000_000).rounded() / 1_000,
            session: session,
            event: event,
            details: details()
        )
        queue.async { [file] in file.append(entry) }
    }

    /// Only for shutdown and consumers that need a complete file immediately.
    func flush() {
        queue.sync {}
    }

    func clear() {
        queue.sync { file.clear() }
    }

    func pruneExpiredEntries() async {
        let date = now()
        await withCheckedContinuation { continuation in
            queue.async { [file] in
                file.prune(at: date)
                continuation.resume()
            }
        }
    }

    /// Geometry of one window operation. Identifies the app by bundle identifier
    /// and PID only; the localized app name and the window title are not recorded.
    func recordWindowGeometry(
        event: String,
        bundleIdentifier: String?,
        pid: Int32?,
        windowID: String,
        requestedFrame: CGRect,
        beforeFrame: CGRect? = nil,
        actualFrame: CGRect?,
        details: @autoclosure () -> [String: String] = [:]
    ) {
        guard isEnabled else { return }
        var context = details()
        context["windowID"] = windowID
        context["requestedX"] = String(Double(requestedFrame.minX))
        context["requestedY"] = String(Double(requestedFrame.minY))
        context["requestedWidth"] = String(Double(requestedFrame.width))
        context["requestedHeight"] = String(Double(requestedFrame.height))
        context["beforeFrameAvailable"] = String(beforeFrame != nil)
        context["actualFrameAvailable"] = String(actualFrame != nil)
        if let bundleIdentifier { context["bundleIdentifier"] = bundleIdentifier }
        if let pid { context["pid"] = String(pid) }
        if let beforeFrame {
            context["beforeX"] = String(Double(beforeFrame.minX))
            context["beforeY"] = String(Double(beforeFrame.minY))
            context["beforeWidth"] = String(Double(beforeFrame.width))
            context["beforeHeight"] = String(Double(beforeFrame.height))
        }
        if let actualFrame {
            context["actualX"] = String(Double(actualFrame.minX))
            context["actualY"] = String(Double(actualFrame.minY))
            context["actualWidth"] = String(Double(actualFrame.width))
            context["actualHeight"] = String(Double(actualFrame.height))
        }
        record(event, details: context)
    }
}

/// Mutable state is confined to the logger's serial queue.
private final class DiagnosticLogFile: @unchecked Sendable {
    private static let retentionDuration: TimeInterval = 30 * 24 * 60 * 60
    private static let maximumWriteBackoff: TimeInterval = 60
    private let logURL: URL
    /// Newest first. At 5 MiB each this allows about 10 MiB per day for a month.
    let archives: [URL]
    /// Archives never receive appends. Only rescan one when its oldest entry expires.
    private var oldestEntry: [URL: Date] = [:]
    /// Consecutive failed writes. Each one doubles the pause before the next attempt.
    private(set) var writeFailures = 0
    private(set) var writeAttempts = 0

    private let rotationSize: Int
    private let encoder: JSONEncoder
    private var handle: FileHandle?
    private var fileSize = 0
    private var writeSuspendedUntil: Date?

    init(logURL: URL, rotationSize: Int, archiveCount: Int) {
        self.logURL = logURL
        self.rotationSize = rotationSize
        let directory = logURL.deletingLastPathComponent()
        let name = logURL.deletingPathExtension().lastPathComponent
        let suffix = logURL.pathExtension.isEmpty ? "" : ".\(logURL.pathExtension)"
        archives = (1...archiveCount).map { directory.appendingPathComponent("\(name).\($0)\(suffix)") }
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.ISO8601Format(.init(includingFractionalSeconds: true)))
        }
    }

    func append(_ entry: Entry) {
        let timestamp = entry.timestamp
        if let writeSuspendedUntil, timestamp < writeSuspendedUntil { return }
        writeAttempts += 1
        do {
            var data = try encoder.encode(entry)
            data.append(0x0A)
            try appendHandle().write(contentsOf: data)
            fileSize += data.count
            writeFailures = 0
            writeSuspendedUntil = nil
            if fileSize >= rotationSize { rotate() }
        } catch {
            closeHandle()
            writeFailures += 1
            let backoff = min(Self.maximumWriteBackoff, pow(2, Double(writeFailures - 1)))
            writeSuspendedUntil = timestamp.addingTimeInterval(backoff)
            NSLog("Stagehand diagnostic log write failed (%d in a row, retrying in %.0f s): %@",
                  writeFailures, backoff, error.localizedDescription)
        }
    }

    func clear() {
        closeHandle()
        fileSize = 0
        oldestEntry.removeAll()
        for url in [logURL] + archives {
            if unlink(url.path) != 0 && errno != ENOENT {
                NSLog("Stagehand diagnostic log clear failed: %@", Self.posixError().localizedDescription)
            }
        }
    }

    func prune(at date: Date) {
        let cutoff = date.addingTimeInterval(-Self.retentionDuration)
        for url in [logURL] + archives {
            if let oldest = oldestEntry[url], oldest > cutoff { continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: url) else { continue }
            let (retained, oldest) = Self.retainedEntries(in: data, cutoff: cutoff)
            do {
                if url != logURL && retained.isEmpty {
                    if unlink(url.path) != 0 { throw Self.posixError() }
                } else if retained != data {
                    if url == logURL { closeHandle() }
                    try Self.replaceLog(at: url, with: retained)
                    if url == logURL { fileSize = retained.count }
                }
                if url != logURL { oldestEntry[url] = oldest }
            } catch {
                NSLog("Stagehand diagnostic log retention failed: \(error.localizedDescription)")
            }
        }
    }

    private func appendHandle() throws -> FileHandle {
        if let handle { return handle }
        try FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        // O_APPEND makes every write land at the current end even if another
        // handle or a prune touched the file; the mode applies only on creation.
        let descriptor = open(logURL.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.posixError() }
        // Logs written by earlier versions were world-readable.
        _ = fchmod(descriptor, 0o600)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        fileSize = Int((try? handle.seekToEnd()) ?? 0)
        self.handle = handle
        return handle
    }

    func closeHandle() {
        try? handle?.close()
        handle = nil
    }

    private func rotate() {
        closeHandle()
        do {
            // Shift oldest first. rename atomically replaces the oldest archive at the limit.
            for (source, destination) in zip([logURL] + archives, archives).reversed() {
                if rename(source.path, destination.path) != 0 {
                    if errno == ENOENT && source != logURL { continue }
                    throw Self.posixError()
                }
                oldestEntry[destination] = oldestEntry.removeValue(forKey: source)
            }
            fileSize = 0
        } catch {
            NSLog("Stagehand diagnostic log rotation failed: %@", error.localizedDescription)
        }
    }

    /// A previous crash may have left a partial line. Wall time can step backwards.
    private static func retainedEntries(in data: Data, cutoff: Date) -> (Data, Date?) {
        let decoder = JSONDecoder()
        var oldest: Date?
        var retained = Data()
        retained.reserveCapacity(data.count)
        for line in data.split(separator: 0x0A) {
            guard let entry = try? decoder.decode(TimestampedEntry.self, from: line),
                  let timestamp = try? Date(entry.timestamp, strategy: .iso8601),
                  timestamp > cutoff else { continue }
            oldest = min(oldest ?? timestamp, timestamp)
            retained.append(contentsOf: line)
            retained.append(0x0A)
        }
        return (retained, oldest)
    }

    /// Writes to a private temporary file in the same directory, then renames it
    /// over the log so readers never see a half-written file.
    private static func replaceLog(at url: URL, with data: Data) throws {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).prune-\(getpid())")
        unlink(temporary.path)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        guard rename(temporary.path, url.path) == 0 else {
            let error = posixError()
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    nonisolated private static func posixError() -> Error {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    struct Entry: Encodable, Sendable {
        let timestamp: Date
        /// Monotonic (system uptime, paused during sleep): wall time can step.
        let uptimeMs: Double
        let session: String
        let event: String
        let details: [String: String]
    }

    private struct TimestampedEntry: Decodable {
        let timestamp: String
    }
}
