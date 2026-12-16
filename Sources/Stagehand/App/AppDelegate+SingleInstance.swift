import AppKit
import StagehandCore
import StagehandPlatform

extension AppDelegate {
    /// Nil when this process may manage windows; otherwise the reason it may not.
    /// Two controllers would park and restore each other's windows. The running
    /// application check covers installed copies; the file lock also covers a
    /// binary run from .build, and the kernel drops it if the holder crashes.
    func claimSingleInstance() -> String? {
        let pid = ProcessInfo.processInfo.processIdentifier
        if let bundleID = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
               .first(where: { $0.processIdentifier != pid && !$0.isTerminated }) {
            return "Another Stagehand (process \(other.processIdentifier)) is already running. Quit it first."
        }
        do {
            instanceLock = try InstanceLock()
            return nil
        } catch InstanceLock.Failure.held {
            let holder = (try? String(contentsOf: InstanceLock.defaultURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
            return "Another Stagehand process (\(holder)) holds \(InstanceLock.defaultURL.path). Quit it first."
        } catch {
            // An unwritable Application Support folder should not block the app.
            NSLog("Stagehand could not take its instance lock: %@", error.localizedDescription)
            return nil
        }
    }
}
