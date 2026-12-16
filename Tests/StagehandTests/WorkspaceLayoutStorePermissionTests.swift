import Foundation
import StagehandCore
import Testing
@testable import Stagehand
@testable import StagehandPlatform

@Test func aSavedLayoutIsPrivateAndReplacesAWorldReadableFileWholesale() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("workspace-layout.json")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])
    try Data("old".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    let oldFile = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
    let window = WindowRecord(id: "a", appName: "App", title: "a", bundleIdentifier: "test.app", pid: 1,
                              frame: CGRect(x: 0, y: 0, width: 100, height: 100), isResizable: true)
    var state = WorkspaceState()
    state.reconcile(windowIDs: ["a"])

    try WorkspaceLayoutStore(url: url, launchDate: { _ in Date(timeIntervalSinceReferenceDate: 1) })
        .save(state, windows: [window])

    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    #expect((attributes[.posixPermissions] as? Int) == 0o600)
    #expect((attributes[.systemFileNumber] as? Int) != oldFile)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["workspace-layout.json"])
}
