import AppKit
import Carbon
import Testing
@testable import Stagehand
import StagehandCore
import StagehandPlatform

@MainActor
@Test func fileExplorerBrowsesAndFiltersWithoutChangingFiles() async throws {
    let manager = FileManager.default
    let home = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? manager.removeItem(at: home) }
    let desktop = home.appending(path: "Desktop", directoryHint: .isDirectory)
    let folder = desktop.appending(path: "Work", directoryHint: .isDirectory)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: desktop.appending(path: ".hidden"))
    for name in ["image10.png", "image2.png", "Notes.txt"] {
        let url = desktop.appending(path: name)
        try Data().write(to: url)
        let timestamp = Date(timeIntervalSince1970: name == "Notes.txt" ? 100 : 50)
        try manager.setAttributes([.modificationDate: timestamp], ofItemAtPath: url.path)
    }

    let explorer = FileExplorer(home: home, desktop: desktop)
    await explorer.load()
    #expect(explorer.path == [home, desktop])
    #expect(explorer.items.map(\.name) == ["Work", "Notes.txt", "image2.png", "image10.png"])
    let work = try #require(explorer.items.first)
    #expect(work.isFolder)
    #expect(explorer.selection == work.url)
    explorer.searching = true
    explorer.query = "IMAGE"
    #expect(explorer.items.map(\.name) == ["image2.png", "image10.png"])
    #expect(explorer.items.allSatisfy { $0.isImage && !$0.isFolder })
    explorer.moveSelection(by: 1)
    explorer.moveSelection(by: 1)
    #expect(explorer.selection?.lastPathComponent == "image10.png")
    explorer.query = "absent"
    #expect(explorer.items.isEmpty && explorer.selection == nil)
    #expect(explorer.message == "No matching files")
    explorer.endSearch()
    explorer.moveSelection(by: -1)
    #expect(explorer.selection == work.url)

    explorer.activate(work)
    #expect(explorer.folder == work.url)
    #expect(explorer.items.isEmpty && explorer.query.isEmpty)
    await explorer.load()
    #expect(explorer.message == "Empty folder")
    explorer.go(to: home)
    await explorer.load()
    #expect(explorer.path == [home])
    #expect(explorer.selection?.lastPathComponent == "Desktop")
    #expect(try manager.contentsOfDirectory(atPath: desktop.path).count == 5)
}

@MainActor
@Test func fileExplorerCanLeaveAnUnavailableFolder() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let explorer = FileExplorer(home: home, desktop: home.appending(path: "Missing"))
    await explorer.load()
    explorer.searching = true
    explorer.query = "lost"
    explorer.endSearch()
    #expect(explorer.message == "Couldn’t read this folder.")
    explorer.go(to: home)
    await explorer.load()
    #expect(explorer.message == "Empty folder")
}

@Test func fileExplorerCornerRequiresControlOptionAtTheBottomLeft() {
    for origin in [CGPoint.zero, CGPoint(x: -1920, y: -200)] {
        let screen = CGRect(origin: origin, size: CGSize(width: 1920, height: 1080))
        let corner = FileExplorerCorner(screenFrame: screen)
        #expect(corner.matches(origin, modifiers: [.control, .option]))
        #expect(corner.matches(CGPoint(x: origin.x + 1, y: origin.y + 1), modifiers: [.control, .option, .capsLock]))
        #expect(!corner.matches(origin, modifiers: []))
        #expect(!corner.matches(origin, modifiers: .control))
        #expect(!corner.matches(origin, modifiers: .option))
        #expect(!corner.matches(origin, modifiers: [.control, .option, .command]))
        #expect(!corner.matches(CGPoint(x: screen.maxX - 1, y: screen.maxY - 1), modifiers: [.control, .option]))
        #expect(!corner.matches(CGPoint(x: screen.midX, y: screen.minY), modifiers: [.control, .option]))
    }
}

@MainActor
@Test func fileExplorerCornerChecksForPresentationOnTheTriggeringEvent() throws {
    let screen = try #require(NSScreen.screens.first)
    let number = try #require(screen.displayNumber)
    var pressed = false
    let overlays = NavigationOverlays(pointerLocation: { screen.frame.origin }, pointerPressed: { pressed })
    defer { overlays.hide() }
    overlays.navigationDisplays = {
        [NavigationDisplay(id: DisplayID(rawValue: "test"), number: number, spaceIndex: 0, isFocused: true)]
    }
    var requests = 0
    overlays.canRevealNavigation = {
        requests += 1
        return false  // Stop before presenting a panel or reading the Desktop.
    }
    overlays.fileExplorerHotCornerEnabled = true
    overlays.updateNavigation(state: WorkspaceState(), windows: [])
    let keys: NSEvent.ModifierFlags = [.control, .option]
    overlays.pointerMoved(.mouseMoved, modifiers: keys)
    #expect(requests == 1)
    overlays.pointerMoved(.flagsChanged, modifiers: [])
    overlays.pointerMoved(.flagsChanged, modifiers: keys)
    #expect(requests == 2)

    pressed = true
    overlays.pointerMoved(.flagsChanged, modifiers: keys)
    overlays.pointerMoved(.leftMouseDragged, modifiers: keys)
    pressed = false
    overlays.pointerMoved(.leftMouseUp, modifiers: keys)
    #expect(requests == 2)
}

@MainActor
@Test func fileExplorerShortcutAndHotCornerLeaveTheRibbonAlone() async throws {
    let binding = try #require(ShortcutBinding.defaults.first { $0.action == .toggleFileExplorer })
    #expect(!binding.isEnabled && binding.action.isStagehandCommand)
    #expect(binding.key == UInt32(kVK_ANSI_D))
    #expect(binding.modifiers == UInt32(controlKey | optionKey))
    let harness = ModelHarness(windowIDs: ["a", "b"], focused: "b")
    defer { harness.cleanUp() }
    harness.model.navigateFromKeyboard(binding.action)
    #expect(harness.overlays.fileExplorerToggles == 0)
    harness.model.start()
    await harness.settle()
    let initial = harness.model.state
    #expect(harness.overlays.fileExplorerHotCornerEnabled)
    harness.model.fileExplorerHotCornerEnabled = false
    #expect(!harness.overlays.fileExplorerHotCornerEnabled)
    let defaults = try #require(UserDefaults(suiteName: harness.preferencesSuite))
    #expect(defaults.object(forKey: PreferenceKey.fileExplorerHotCornerEnabled) as? Bool == false)
    harness.model.navigateFromKeyboard(binding.action)
    #expect(harness.overlays.fileExplorerToggles == 1)
    #expect(harness.model.state == initial)
    harness.pointer.beginWindowDrag()
    harness.model.navigateFromKeyboard(binding.action)
    #expect(harness.overlays.fileExplorerToggles == 1)
    harness.pointer.release()
}

@MainActor
@Test func fileExplorerDragAllowsSwitchingWindowsWhileCarryingAFile() async {
    let harness = ModelHarness(windowIDs: ["a", "b"], focused: "a")
    defer { harness.cleanUp() }
    harness.model.start()
    await harness.settle()
    harness.pointer.buttonDown = true
    harness.pointer.tracker.pressBegan(in: .fileExplorer)
    #expect(harness.model.pointerHoldsAWindow())
    harness.pointer.dragChangeCount += 1
    #expect(!harness.model.pointerHoldsAWindow())
    harness.model.navigateFromKeyboard(.focusNext)
    await harness.settle()
    #expect(harness.model.state.focusedWindowID == "b")
    #expect(harness.windows.focusedWindowID() == "b")
    harness.pointer.release()
    #expect(harness.events("drag_and_drop_ended").count == 1)
}

@Test func fileExplorerSnapsEachEdgeIndependentlyNearTheBottomLeft() {
    let screen = CGRect(x: -1440, y: 24, width: 1440, height: 850)
    let corner = screen.insetBy(dx: FileExplorerPlacement.inset, dy: FileExplorerPlacement.inset).origin
    func snapped(x: CGFloat, y: CGFloat) -> CGPoint {
        FileExplorerPlacement.snappedOrigin(CGPoint(x: corner.x + x, y: corner.y + y), visibleFrame: screen)
    }
    #expect(snapped(x: -4, y: 6) == corner)
    #expect(snapped(x: 8, y: 70) == CGPoint(x: corner.x, y: corner.y + 70))
    #expect(snapped(x: 120, y: -5) == CGPoint(x: corner.x + 120, y: corner.y))
    #expect(snapped(x: 120, y: 70) == CGPoint(x: corner.x + 120, y: corner.y + 70))
}

@Test func fileExplorerRestoresTheChosenFramePerDisplayAndKeepsItReachable() throws {
    let suite = "FileExplorerPlacementTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let screen = CGRect(x: -1600, y: 24, width: 1600, height: 960)
    func placement(_ id: String, on frame: CGRect) -> FileExplorerPlacement {
        FileExplorerPlacement(visibleFrame: frame, displayID: DisplayID(rawValue: id), defaults: defaults)
    }
    let chosen = CGRect(x: -850, y: 330, width: 620, height: 450)
    placement("A", on: screen).save(chosen)
    #expect(placement("A", on: screen).restoredFrame(atCorner: true) == chosen)
    #expect(placement("A", on: screen).restoredFrame(atCorner: false) == chosen)
    let other = placement("B", on: screen)
    #expect(other.restoredFrame(atCorner: true).origin == other.bounds.origin)
    let moved = placement("A", on: screen.offsetBy(dx: 1600, dy: -24))
    #expect(moved.restoredFrame(atCorner: true) == chosen.offsetBy(dx: 1600, dy: -24))
    let small = placement("A", on: CGRect(x: 0, y: 0, width: 600, height: 420))
    #expect(small.bounds.contains(small.restoredFrame(atCorner: true)))
    #expect(placement("A", on: screen).restoredFrame(atCorner: true) == chosen)
}

@MainActor
@Test func fileExplorerRowsOfferAFullWidthDragTarget() async throws {
    let manager = FileManager.default
    let home = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let folder = home.appending(path: "Desktop", directoryHint: .isDirectory)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: home) }
    try Data().write(to: folder.appending(path: "Example.txt"))
    let explorer = FileExplorer(home: home, desktop: folder)
    await explorer.load()
    let hosting = FirstMouseHostingView(rootView: FileExplorerView(explorer: explorer))
    hosting.sizingOptions = []
    hosting.frame = CGRect(x: 0, y: 0, width: 370, height: 268)
    hosting.layoutSubtreeIfNeeded()
    func target<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let target = view as? T { return target }
        for child in view.subviews {
            if let match = target(type, in: child) { return match }
        }
        return nil
    }
    for size in [FileExplorerPlacement.minimumSize, CGSize(width: 560, height: 440)] {
        hosting.setFrameSize(size)
        hosting.layoutSubtreeIfNeeded()
        let row = try #require(target(FileDragSource.DragView.self, in: hosting))
        let grip = try #require(target(FileExplorerGrip.GripView.self, in: hosting))
        let fileArea = row.convert(row.bounds, to: hosting)
        let gripArea = grip.convert(grip.bounds, to: hosting)
        #expect(fileArea.width == size.width - 16)
        #expect(row.source.url.lastPathComponent == "Example.txt")
        #expect(gripArea.width >= 24 && hosting.bounds.contains(gripArea))
        #expect(!gripArea.intersects(fileArea))
    }
}
