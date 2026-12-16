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
    #expect(binding.isEnabled && binding.action.isStagehandCommand)
    #expect(binding.key == UInt32(kVK_Space))
    #expect(binding.modifiers == UInt32(controlKey))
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
    #expect(!harness.overlays.fileExplorerRequiresNotchHover)
    harness.model.fileExplorerRequiresNotchHover = true
    harness.model.navigateFromKeyboard(binding.action)
    #expect(harness.overlays.fileExplorerRequiresNotchHover)
    #expect(defaults.bool(forKey: PreferenceKey.fileExplorerRequiresNotchHover))
    #expect(harness.model.state == initial)
    harness.pointer.beginWindowDrag()
    harness.model.navigateFromKeyboard(binding.action)
    #expect(harness.overlays.fileExplorerToggles == 2)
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

@MainActor
@Test func fileExplorerShortcutCanRequireThePointerOverTheNotch() throws {
    let screen = try #require(NSScreen.screens.first)
    let number = try #require(screen.displayNumber)
    var pointer = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
    let overlays = NavigationOverlays(pointerLocation: { pointer }, pointerPressed: { false })
    defer { overlays.hide() }
    overlays.navigationDisplays = {
        [NavigationDisplay(id: DisplayID(rawValue: "test"), number: number, spaceIndex: 0, isFocused: true)]
    }
    overlays.canRevealNavigation = { false }
    overlays.updateNavigation(state: WorkspaceState(), windows: [])
    #expect(overlays.fileExplorerScreen(requiresNotchHover: true) == nil)
    #expect(overlays.fileExplorerScreen(requiresNotchHover: false) === screen)
    pointer = CGPoint(x: screen.frame.midX, y: screen.frame.maxY)
    #expect(overlays.fileExplorerScreen(requiresNotchHover: true) === screen)
    pointer.x = screen.frame.minX + 20
    #expect(overlays.fileExplorerScreen(requiresNotchHover: true) == nil)
}

@Test func fileExplorerRestoresOnlySizeAndKeepsTheCameraCentered() throws {
    let suite = "FileExplorerPlacementTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let visible = CGRect(x: -1800, y: 0, width: 1800, height: 1130)
    let notch = CGRect(x: -1010, y: 1131, width: 220, height: 38)
    defaults.set("{{500, 150}, {370, 594}}", forKey: "fileExplorerFrame.A")
    let placement = FileExplorerPlacement(visibleFrame: visible, notch: notch,
                                           displayID: DisplayID(rawValue: "A"), defaults: defaults)
    let restored = placement.restoredFrame()
    #expect(restored.midX == notch.midX && restored.maxY == notch.maxY)
    #expect(restored.height == 594)
    #expect(restored.width >= notch.width + 200)
    let resized = placement.frame(for: CGSize(width: 580, height: 430))
    #expect(resized.midX == notch.midX && resized.maxY == notch.maxY)
    placement.saveSize(of: resized)
    #expect(placement.restoredFrame() == resized)
    let small = FileExplorerPlacement(visibleFrame: CGRect(x: 0, y: 0, width: 540, height: 370),
                                      notch: nil, displayID: DisplayID(rawValue: "B"), defaults: defaults)
    #expect(small.restoredFrame().height == FileExplorerPlacement.initialSize.height)
    let large = small.frame(for: CGSize(width: 1700, height: 1280))
    #expect(small.visibleFrame.contains(large))
    #expect(large.midX == small.visibleFrame.midX && large.maxY < small.visibleFrame.maxY)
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
    let placement = FileExplorerPlacement(visibleFrame: CGRect(x: 0, y: 0, width: 1800, height: 1130),
                                           notch: CGRect(x: 790, y: 1131, width: 220, height: 38), displayID: nil)
    // SwiftUI forwards hit tests to embedded AppKit views only inside a window.
    let panel = FileExplorerPanel()
    let hosting = FileExplorerSurface(explorer: explorer, placement: placement)
    panel.contentView = hosting
    defer { panel.contentView = nil }
    func target<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let target = view as? T { return target }
        for child in view.subviews {
            if let match = target(type, in: child) { return match }
        }
        return nil
    }
    for size in [CGSize(width: placement.minimumWidth, height: 160), CGSize(width: 560, height: 440)] {
        panel.setFrame(placement.frame(for: size), display: false)
        hosting.layoutSubtreeIfNeeded()
        let row = try #require(target(FileDragSource.DragView.self, in: hosting))
        let fileArea = row.convert(row.bounds, to: hosting)
        #expect(fileArea.width == size.width - 16)
        #expect(row.source.url.lastPathComponent == "Example.txt")
        #expect(fileArea.maxY <= hosting.bounds.maxY - placement.headerHeight)
        #expect(hosting.hitTest(CGPoint(x: hosting.bounds.midX, y: 2)) === hosting)
        #expect(hosting.hitTest(CGPoint(x: hosting.bounds.midX, y: fileArea.midY)) === row)
    }
}

@MainActor
@Test func fileExplorerFitsResultsWithoutLosingTheSavedHeightLimit() async throws {
    let suite = "FileExplorerSizing.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let placement = FileExplorerPlacement(visibleFrame: CGRect(x: 0, y: 0, width: 1800, height: 1130),
                                           notch: CGRect(x: 790, y: 1131, width: 220, height: 38),
                                           displayID: nil, defaults: defaults)
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: folder) }
    for index in 0..<20 { try Data().write(to: folder.appending(path: "File-\(index).txt")) }

    let explorer = FileExplorer(home: folder.deletingLastPathComponent(), desktop: folder)
    let panel = FileExplorerPanel()
    let surface = FileExplorerSurface(explorer: explorer, placement: placement)
    panel.contentView = surface
    defer { panel.contentView = nil }
    func drag(from point: CGPoint, by delta: CGSize) throws {
        func mouse(_ type: NSEvent.EventType, at location: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                            windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                            clickCount: 1, pressure: 1))
        }
        surface.layoutSubtreeIfNeeded()
        surface.mouseDown(with: try mouse(.leftMouseDown, at: point))
        let end = CGPoint(x: point.x + delta.width, y: point.y + delta.height)
        surface.mouseDragged(with: try mouse(.leftMouseDragged, at: end))
        surface.mouseUp(with: try mouse(.leftMouseUp, at: end))
    }
    let limit = placement.restoredFrame()
    panel.setFrame(surface.fittedFrame, display: false)
    await explorer.load()
    #expect(panel.frame == limit)
    try drag(from: CGPoint(x: surface.bounds.midX, y: 2), by: CGSize(width: 0, height: -90))
    let taller = panel.frame
    #expect(taller.height == limit.height + 90)
    explorer.query = "File-0."
    let single = panel.frame
    #expect(single.height < limit.height)
    #expect(single.maxY == limit.maxY && single.midX == limit.midX)
    try drag(from: CGPoint(x: surface.bounds.maxX - 11, y: 20), by: CGSize(width: 40, height: 0))
    #expect(panel.frame.width > single.width && panel.frame.height == single.height)
    #expect(placement.restoredFrame().height == taller.height)
    explorer.query = "absent"
    #expect(panel.frame.height < limit.height)
    explorer.endSearch()
    #expect(panel.frame == placement.restoredFrame())
}
