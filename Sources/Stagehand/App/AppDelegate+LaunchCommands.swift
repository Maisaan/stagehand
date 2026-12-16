import AppKit
import StagehandCore
import StagehandPlatform

extension AppDelegate {
    func startFocusDiagnostics(_ arguments: [String]) -> Bool {
        if let index = arguments.firstIndex(of: "--diagnose-focus") ?? arguments.firstIndex(of: "--diagnose-parking"),
           arguments.indices.contains(index + 1) {
            Task { @MainActor in
                await FocusDiagnostics.run(bundleIdentifier: arguments[index + 1],
                                           parkBeforeFocus: arguments[index] == "--diagnose-parking")
                NSApp.terminate(nil)
            }
            return true
        }
        return false
    }

    func runLaunchCommand(_ arguments: [String], model: StagehandModel) -> Bool {
        if arguments.contains("--diagnose-permissions") {
            print("Accessibility: \(model.accessibilityGranted)")
            NSApp.terminate(nil)
            return true
        }
        if let index = arguments.firstIndex(of: "--diagnose-discovery"), arguments.indices.contains(index + 1) {
            Task { @MainActor in
                print(await model.diagnoseDiscovery(probeURL: URL(fileURLWithPath: arguments[index + 1]),
                                                    settlingWindow: arguments.contains("--settling-window"),
                                                    standaloneDialog: arguments.contains("--standalone-dialog")))
                NSApp.terminate(nil)
            }
            return true
        }
        if let index = arguments.firstIndex(of: "--acceptance"), arguments.indices.contains(index + 1) {
            Task { @MainActor in
                let report = await model.diagnoseAcceptance(probeURL: URL(fileURLWithPath: arguments[index + 1]),
                                                            systemStage: arguments.contains("--acceptance-system"),
                                                            hangStage: arguments.contains("--acceptance-hang"))
                self.deliverRunReport(report, named: "acceptance", arguments: arguments, model: model)
                NSApp.terminate(nil)
            }
            return true
        }
        if let index = arguments.firstIndex(of: "--benchmark"), arguments.indices.contains(index + 1) {
            Task { @MainActor in
                let report = await model.runBenchmark(probeURL: URL(fileURLWithPath: arguments[index + 1]),
                                                      options: BenchmarkOptions(arguments: arguments))
                self.deliverRunReport(report, named: "benchmark", arguments: arguments, model: model)
                NSApp.terminate(nil)
            }
            return true
        }
        if arguments.contains("--diagnose-last-close") {
            Task { @MainActor in
                print(await model.diagnoseLastClose())
                NSApp.terminate(nil)
            }
            return true
        }
        if arguments.contains("--diagnose-start") || arguments.contains("--diagnose-ribbon") {
            Task { @MainActor in
                print(await model.diagnoseStartup(includeSettings: arguments.contains("--diagnose-ribbon")))
                NSApp.terminate(nil)
            }
            return true
        }
        if let index = arguments.firstIndex(of: "--render-previews"), arguments.indices.contains(index + 1) {
            renderPreviews(directory: arguments[index + 1], model: model)
            return true
        }
        return false
    }

    func refuseToLaunch(_ reason: String, arguments: [String], diagnostic: Bool) {
        NSLog("%@", reason)
        if diagnostic {
            let message = "FAIL: \(reason) No windows were changed."
            print(message)
            if let output = acceptanceOutputPath(in: arguments) {
                try? Data((message + "\n").utf8).write(to: URL(fileURLWithPath: output))
            }
        } else {
            let alert = NSAlert()
            alert.messageText = "Stagehand is already running"
            alert.informativeText = reason
            alert.addButton(withTitle: "Quit")
            NSApp.activate()
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    private func deliverRunReport(_ report: String, named name: String, arguments: [String], model: StagehandModel) {
        print(report)
        // Launched through LaunchServices so macOS checks Stagehand's own
        // Accessibility grant; stdout is not attached then.
        guard let output = acceptanceOutputPath(in: arguments) else { return }
        do {
            try Data((report + "\n").utf8).write(to: URL(fileURLWithPath: output))
        } catch {
            // The runner reads only this file; a silent failure would
            // look like a hung or passing run.
            FileHandle.standardError.write(Data(
                "Stagehand could not write the \(name) report to \(output): \(error.localizedDescription)\n".utf8
            ))
            model.shutDown()
            exit(1)
        }
    }

    private func acceptanceOutputPath(in arguments: [String]) -> String? {
        argumentValue(after: "--acceptance-output", in: arguments)
    }
}
