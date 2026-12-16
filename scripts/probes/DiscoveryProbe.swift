import AppKit

enum DiscoveryProbeTiming {
    static let windowDelayMilliseconds = 700
    static let settlingDelayMilliseconds = 350
    static let lifetimeSeconds = 10
}

enum DiscoveryProbeArguments {
    static let flags: Set<String> = ["--standalone-dialog", "--settling-window"]
    static let usage = """
    Usage: DiscoveryProbe [--standalone-dialog | --settling-window]

    A disposable app for Stagehand's --diagnose-discovery. Its window appears \(DiscoveryProbeTiming.windowDelayMilliseconds) ms after
    launch, after the workspace launch and activation notifications, and it quits after \(DiscoveryProbeTiming.lifetimeSeconds) s.
      --standalone-dialog  shows an app-modal alert with no other window instead
      --settling-window    opens the window at 1×1 points and gives it its size \(DiscoveryProbeTiming.settlingDelayMilliseconds) ms later
    """

    static func firstUnknownOption(in arguments: [String]) -> String? {
        arguments.first { $0.hasPrefix("--") && !flags.contains($0) }
    }
}

@MainActor
final class DiscoveryProbeDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(DiscoveryProbeTiming.windowDelayMilliseconds))
            if ProcessInfo.processInfo.arguments.contains("--standalone-dialog") {
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(DiscoveryProbeTiming.lifetimeSeconds)) { exit(0) }
                NSApp.activate()
                let alert = NSAlert()
                alert.messageText = "Stagehand discovery probe"
                alert.informativeText = "A standalone dialog with no owning window."
                alert.runModal()
                NSApp.terminate(nil)
                return
            }
            let window = NSWindow(contentRect: NSRect(x: 180, y: 220, width: 620, height: 420),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = "Stagehand discovery probe"
            window.isReleasedWhenClosed = false
            self.window = window
            let settling = ProcessInfo.processInfo.arguments.contains("--settling-window")
            if settling {
                window.setFrame(NSRect(x: 180, y: 220, width: 1, height: 1), display: false)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            if settling {
                try? await Task.sleep(for: .milliseconds(DiscoveryProbeTiming.settlingDelayMilliseconds))
                window.setFrame(NSRect(x: 180, y: 220, width: 620, height: 420), display: true)
            }
            try? await Task.sleep(for: .seconds(DiscoveryProbeTiming.lifetimeSeconds))
            NSApp.terminate(nil)
        }
    }
}

let probeArguments = Array(CommandLine.arguments.dropFirst())
if probeArguments.contains("--help") {
    print(DiscoveryProbeArguments.usage)
    exit(0)
}
if let unknown = DiscoveryProbeArguments.firstUnknownOption(in: probeArguments) {
    FileHandle.standardError.write(Data("Unknown option \(unknown)\n\n\(DiscoveryProbeArguments.usage)\n".utf8))
    exit(2)
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = DiscoveryProbeDelegate()
    application.setActivationPolicy(.regular)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
