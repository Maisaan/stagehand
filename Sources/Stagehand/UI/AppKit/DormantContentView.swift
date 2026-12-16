import AppKit

@MainActor
struct DormantContentView {
    private var view: NSView?

    mutating func detach(from window: NSWindow) {
        guard let contentView = window.contentView else { return }
        view = contentView
        window.contentView = nil
    }

    @discardableResult
    mutating func reattach(to window: NSWindow) -> Bool {
        guard let view else { return false }
        window.contentView = view
        self.view = nil
        return true
    }
}
