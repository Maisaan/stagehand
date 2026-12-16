import AppKit
import os

enum AcceptanceProbeTiming {
    static let busyFrameWorkMilliseconds = 6
    static let busyActivationWorkMilliseconds = 150
    static let busyFramesPerSecond = 60.0
    static let lifetimeSeconds = 180
}

enum AcceptanceProbeArguments {
    static let valueOptions: Set<String> = ["--windows", "--report", "--label"]
    static let flags: Set<String> = ["--busy", "--hangable"]
    static let usage = """
    Usage: AcceptanceProbe [--windows <count>] [--report <directory>] [--label <name>] [--busy] [--hangable]

    A disposable app for Stagehand's --acceptance and --benchmark runs. It opens <count> text windows
    titled <label>-<index> and mirrors each window's text to <directory>/<title>.txt.
      --busy      loads the main thread like Chrome or an Electron app: \(AcceptanceProbeTiming.busyFrameWorkMilliseconds) ms of work
                  every frame and \(AcceptanceProbeTiming.busyActivationWorkMilliseconds) ms on each activation
      --hangable  SIGUSR1 blocks the main thread until SIGUSR2, for at most \(Int(HangSwitch.longestHold)) s
    It quits by itself after \(AcceptanceProbeTiming.lifetimeSeconds) s.
    """

    static func firstUnknownOption(in arguments: [String]) -> String? {
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            if valueOptions.contains(argument) {
                index += 2
                continue
            }
            if argument.hasPrefix("--"), !flags.contains(argument) { return argument }
            index += 1
        }
        return nil
    }
}

@MainActor
final class AcceptanceProbeDelegate: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private var windows: [NSWindow] = []
    private var reports: [ObjectIdentifier: URL] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = ProcessInfo.processInfo.arguments
        func value(_ name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        let count = value("--windows").flatMap(Int.init) ?? 1
        let report = URL(fileURLWithPath: value("--report") ?? NSTemporaryDirectory())
        let label = value("--label") ?? "probe"
        for index in 0..<count {
            let window = NSWindow(contentRect: NSRect(x: 160 + index * 60, y: 200 + index * 40, width: 640, height: 420),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = "\(label)-\(index)"
            window.isReleasedWhenClosed = false
            let scroll = NSTextView.scrollableTextView()
            let text = scroll.documentView as! NSTextView
            text.delegate = self
            text.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
            window.contentView = scroll
            window.initialFirstResponder = text
            reports[ObjectIdentifier(text)] = report.appendingPathComponent("\(window.title).txt")
            try? Data().write(to: report.appendingPathComponent("\(window.title).txt"))
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(text)
            windows.append(window)
        }
        NSApp.activate()
        if arguments.contains("--busy") {
            let frameWork = Timer(timeInterval: 1 / AcceptanceProbeTiming.busyFramesPerSecond, repeats: true) { _ in Self.spin(milliseconds: Double(AcceptanceProbeTiming.busyFrameWorkMilliseconds)) }
            RunLoop.main.add(frameWork, forMode: .common)
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                   object: nil, queue: .main) { _ in Self.spin(milliseconds: Double(AcceptanceProbeTiming.busyActivationWorkMilliseconds)) }
        }
        if arguments.contains("--hangable") { HangSwitch.install() }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(AcceptanceProbeTiming.lifetimeSeconds))
            NSApp.terminate(nil)
        }
    }

    nonisolated static func spin(milliseconds: Double) {
        let end = CFAbsoluteTimeGetCurrent() + milliseconds / 1_000
        while CFAbsoluteTimeGetCurrent() < end {}
    }

    func textDidChange(_ notification: Notification) {
        guard let text = notification.object as? NSTextView,
              let url = reports[ObjectIdentifier(text)] else { return }
        try? Data(text.string.utf8).write(to: url, options: .atomic)
    }
}

enum HangSwitch {
    static let longestHold: Double = 90
    private static let held = OSAllocatedUnfairLock(initialState: false)
    nonisolated(unsafe) private static var sources: [DispatchSourceSignal] = []

    static func install() {
        let queue = DispatchQueue(label: "probe.hang-switch")
        signal(SIGUSR1, SIG_IGN)
        signal(SIGUSR2, SIG_IGN)
        let hold = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: queue)
        hold.setEventHandler {
            held.withLock { $0 = true }
            DispatchQueue.main.async { blockWhileHeld() }
        }
        let release = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: queue)
        release.setEventHandler { held.withLock { $0 = false } }
        hold.resume()
        release.resume()
        sources = [hold, release]
    }

    private static func blockWhileHeld() {
        let end = CFAbsoluteTimeGetCurrent() + longestHold
        while held.withLock({ $0 }), CFAbsoluteTimeGetCurrent() < end {}
        held.withLock { $0 = false }
    }
}
let probeArguments = Array(CommandLine.arguments.dropFirst())
if probeArguments.contains("--help") {
    print(AcceptanceProbeArguments.usage)
    exit(0)
}
if let unknown = AcceptanceProbeArguments.firstUnknownOption(in: probeArguments) {
    FileHandle.standardError.write(Data("Unknown option \(unknown)\n\n\(AcceptanceProbeArguments.usage)\n".utf8))
    exit(2)
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AcceptanceProbeDelegate()
    application.setActivationPolicy(.regular)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
