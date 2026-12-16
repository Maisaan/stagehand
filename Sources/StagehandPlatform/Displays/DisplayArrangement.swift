import AppKit
import StagehandCore

public struct DisplayArrangement: Equatable, Sendable {
    public let displays: [Display]
    public let fallback: DisplayID?

    public init(screens: [ScreenDescription]) {
        guard let primary = screens.first else {
            displays = []
            fallback = nil
            return
        }
        func flipped(_ rect: CGRect) -> CGRect {
            AccessibilityCoordinates.flipped(rect, primaryTop: primary.frame.maxY)
        }
        displays = screens.map { screen in
            Display(id: screen.id, number: screen.number, frame: flipped(screen.frame),
                    visibleFrame: flipped(screen.visibleFrame), isBuiltIn: screen.isBuiltIn,
                    backingScaleFactor: screen.backingScaleFactor,
                    maximumFramesPerSecond: screen.maximumFramesPerSecond)
        }.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        fallback = (screens.first(where: \.isBuiltIn) ?? primary).id
    }

    @MainActor
    public static func current() -> DisplayArrangement {
        DisplayArrangement(screens: NSScreen.screens.compactMap(ScreenDescription.init))
    }

    public var builtIn: Display? { displays.first(where: \.isBuiltIn) }

    public var ids: [DisplayID] { displays.map(\.id) }

    public func display(_ id: DisplayID) -> Display? {
        displays.first { $0.id == id }
    }

    public func neighbor(of id: DisplayID, on side: WindowParkingSide) -> Display? {
        guard let display = display(id) else { return nil }
        let edge = side == .left ? display.frame.minX : display.frame.maxX
        return displays.first { other in
            guard other.id != id,
                  min(display.frame.maxY, other.frame.maxY) - max(display.frame.minY, other.frame.minY) > 0
            else { return false }
            let facingEdge = side == .left ? other.frame.maxX : other.frame.minX
            return abs(facingEdge - edge) <= 1
        }
    }

    public func sharedEdges(of id: DisplayID) -> Set<WindowParkingSide> {
        Set([WindowParkingSide.left, .right].filter { neighbor(of: id, on: $0) != nil })
    }

    public var displayWithoutFreeEdge: Display? {
        displays.first { sharedEdges(of: $0.id).count == 2 }
    }

    public var managedDisplays: ManagedDisplays {
        guard let unsupported = displayWithoutFreeEdge else {
            return ManagedDisplays(ids: ids, fallback: fallback, displayWithoutFreeEdge: nil)
        }
        guard let fallback, sharedEdges(of: fallback).count < 2 else {
            return ManagedDisplays(ids: [], fallback: nil, displayWithoutFreeEdge: unsupported)
        }
        return ManagedDisplays(ids: [fallback], fallback: fallback, displayWithoutFreeEdge: unsupported)
    }
}

public struct ManagedDisplays: Equatable, Sendable {
    public let ids: [DisplayID]
    public let fallback: DisplayID?
    public let displayWithoutFreeEdge: Display?

    public var isManageable: Bool { !ids.isEmpty || displayWithoutFreeEdge == nil }
}
