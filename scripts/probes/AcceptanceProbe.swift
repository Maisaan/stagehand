import AppKit
import os

// A disposable external app for --acceptance. It opens text windows and mirrors
// each window's text to a report file so the runner can check where typing landed.
// Arguments: --windows <count> --report <directory> --label <name>
// --busy loads the main thread like a heavy app (Chrome, Electron): 6 ms of work
// every 16 ms, and 150 ms on each activation, so Accessibility replies wait.
// --hangable: SIGUSR1 blocks the main thread like a beach-balling app until SIGUSR2,
// and never longer than HangSwitch.longestHold, so a dead runner cannot leave it stuck.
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
            let frameWork = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in Self.spin(milliseconds: 6) }
            RunLoop.main.add(frameWork, forMode: .common)
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                   object: nil, queue: .main) { _ in Self.spin(milliseconds: 150) }
        }
        if arguments.contains("--hangable") { HangSwitch.install() }
        // Never outlive an interrupted runner.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(180))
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

/// The signal handlers run on their own queue, so release works while main is blocked.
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

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AcceptanceProbeDelegate()
    application.setActivationPolicy(.regular)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
