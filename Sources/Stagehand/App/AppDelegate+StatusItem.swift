import AppKit
import StagehandCore
import StagehandPlatform

extension AppDelegate {
    func installStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            if let url = Bundle.main.url(forResource: "StagehandMenuBar", withExtension: "svg"),
               let image = NSImage(contentsOf: url) {
                image.size = NSSize(width: 18, height: 10)
                image.isTemplate = true
                image.accessibilityDescription = "Stagehand"
                button.image = image
            } else if let symbol = NSImage(systemSymbolName: "rectangle.3.group",
                                           accessibilityDescription: "Stagehand") {
                // A binary run outside the bundle (.build) has no resource; a
                // blank status item would hide the only way to pause or quit.
                button.image = symbol
            } else {
                button.title = "SH"
            }
            button.imageScaling = .scaleProportionallyDown
            button.toolTip = "Stagehand"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        switch statusItemClick(for: NSApp.currentEvent?.type) {
        case .showControls:
            toggleQuickControls(relativeTo: sender)
        case .showMenu:
            closeQuickControls()
            guard let menu = statusMenu else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
        }
    }

    func makeApplicationMenu() -> NSMenu {
        let main = NSMenu()
        let appMenu = NSMenu(title: "Stagehand")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        main.addItem(appItem)
        let settings = appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(.separator())
        let quit = appMenu.addItem(
            withTitle: "Quit Stagehand",
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quit.target = self
        let editMenu = NSMenu(title: "Edit")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = editMenu
        main.addItem(editItem)
        for (title, selector, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        return main
    }

    func makeStatusMenu(state: StatusMenuState) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let open = NSMenuItem(title: "Open Settings…", action: #selector(openSettings), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        let toggle = NSMenuItem(
            title: state.isRunning ? "Pause Stagehand" : "Start Stagehand",
            action: #selector(toggleRunning),
            keyEquivalent: ""
        )
        toggle.target = self
        menu.addItem(toggle)

        if state.isRunning {
            menu.addItem(.separator())
            let spaces = NSMenu(title: "Spaces")
            for space in state.spaces {
                let noun = space.windowCount == 1 ? "window" : "windows"
                let item = NSMenuItem(
                    title: "Space \(space.index + 1) (\(space.windowCount) \(noun))",
                    action: #selector(changeSpace(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.tag = space.index
                item.state = space.index == state.activeSpaceIndex ? .on : .off
                item.isEnabled = !state.isSuspended
                spaces.addItem(item)
            }
            let spacesItem = NSMenuItem(title: "Spaces", action: nil, keyEquivalent: "")
            spacesItem.submenu = spaces
            menu.addItem(spacesItem)
        }

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Stagehand", action: #selector(quit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    func updateMenu() {
        MainThreadActivity.during("statusMenu update") { rebuildMenu() }
    }

    private func rebuildMenu() {
        guard let model else { return }
        statusItem?.button?.toolTip = model.isSuspended
            ? "Stagehand: waiting for managed desktop"
            : model.isRunning ? "Stagehand: running" : "Stagehand: paused"
        statusMenu = makeStatusMenu(state: StatusMenuState(
            isRunning: model.isRunning,
            isSuspended: model.isSuspended,
            activeSpaceIndex: model.state.activeSpaceIndex,
            spaces: model.state.displayedSpaceIndices.map {
                (index: $0, windowCount: model.state.spaces[$0].windowIDs.count)
            }
        ))
    }
}

enum StatusItemClick: Equatable {
    case showControls
    case showMenu
}

func statusItemClick(for eventType: NSEvent.EventType?) -> StatusItemClick {
    eventType == .rightMouseUp ? .showMenu : .showControls
}

struct StatusMenuState {
    let isRunning: Bool
    let isSuspended: Bool
    let activeSpaceIndex: Int
    let spaces: [(index: Int, windowCount: Int)]
}
