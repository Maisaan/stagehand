import AppKit
import StagehandCore
import StagehandPlatform

extension AppDelegate {
    func claimSingleInstance() -> String? {
        let pid = ProcessInfo.processInfo.processIdentifier
        if let bundleID = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
               .first(where: { $0.processIdentifier != pid && ProcessLiveness.isLive($0) }) {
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
            NSLog("Stagehand could not take its instance lock: %@", error.localizedDescription)
            return nil
        }
    }
}
