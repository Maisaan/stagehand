import AppKit
import StagehandCore

struct FileExplorerCorner {
    private let frame: CGRect

    init(screenFrame: CGRect) {
        frame = CGRect(x: screenFrame.minX, y: screenFrame.minY, width: 3, height: 4)
    }

    func matches(_ point: CGPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        frame.contains(point) && modifiers.intersection([.control, .option, .command, .shift]) == [.control, .option]
    }
}

/// AppKit coordinates. On a display without a camera housing, use the same
/// top-center location just below the menu bar.
struct FileExplorerPlacement {
    static let initialSize = CGSize(width: 408, height: 271)
    static let shoulder: CGFloat = 10
    static let rowHeight: CGFloat = 32
    static let rowSpacing: CGFloat = 4
    static let listTop: CGFloat = 6
    static let listBottom: CGFloat = 11
    let notch: CGRect?
    let visibleFrame: CGRect
    private let key: String
    private let defaults: UserDefaults

    init(visibleFrame: CGRect, notch: CGRect?, displayID: DisplayID?, defaults: UserDefaults = .standard) {
        self.visibleFrame = visibleFrame
        self.notch = notch
        self.defaults = defaults
        key = "fileExplorerFrame.\(displayID?.rawValue ?? "default")"
    }

    var headerHeight: CGFloat { max(42, notch?.height ?? 0) }
    var minimumWidth: CGFloat { max(300, (notch?.width ?? 0) + 216) }
    private var singleRowHeight: CGFloat { headerHeight + Self.listTop + Self.rowHeight + Self.listBottom }

    func restoredFrame() -> CGRect {
        // The old floating explorer's height becomes the scrolling limit.
        let saved = defaults.string(forKey: key).map(NSRectFromString)
        return frame(for: saved.flatMap { $0.isEmpty ? nil : $0.size } ?? Self.initialSize)
    }

    func frame(for size: CGSize) -> CGRect {
        let center = notch?.midX ?? visibleFrame.midX
        let top = notch?.maxY ?? visibleFrame.maxY - 6
        let available = 2 * min(center - visibleFrame.minX, visibleFrame.maxX - center)
        let width = min(max(minimumWidth, size.width), available - 2 * Self.shoulder)
        let height = min(max(singleRowHeight, size.height), top - visibleFrame.minY - 10)
        return CGRect(x: center - width / 2 - Self.shoulder, y: top - height,
                      width: width + 2 * Self.shoulder, height: height)
    }

    func fittedFrame(limit: CGRect, itemCount: Int) -> CGRect {
        // Keep one row for the empty state or a folder access message.
        let extraRows = CGFloat(max(0, itemCount - 1))
        let height = min(limit.height, singleRowHeight + extraRows * (Self.rowHeight + Self.rowSpacing))
        return CGRect(x: limit.minX, y: limit.maxY - height, width: limit.width, height: height)
    }

    func saveSize(of frame: CGRect) {
        let content = frame.insetBy(dx: Self.shoulder, dy: 0)
        defaults.set(NSStringFromRect(CGRect(origin: .zero, size: content.size)), forKey: key)
    }
}
