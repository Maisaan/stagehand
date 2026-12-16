import AppKit
import CoreGraphics
import StagehandCore

public enum DesktopRelation: Equatable, Sendable {
    case home
    case away
    case unknown
}

public struct DisplaySpaceSource {
    public var connectedDisplays: () -> [DisplayID]
    public var screensHaveSeparateSpaces: () -> Bool
    public var currentSpace: ((DisplayID) -> UInt64?)?
    public var readerSymbol: String?
    public var managedDisplaySpaces: () -> [String: UInt64]

    public init(connectedDisplays: @escaping () -> [DisplayID],
                screensHaveSeparateSpaces: @escaping () -> Bool,
                currentSpace: ((DisplayID) -> UInt64?)?,
                readerSymbol: String? = nil,
                managedDisplaySpaces: @escaping () -> [String: UInt64] = { [:] }) {
        self.connectedDisplays = connectedDisplays
        self.screensHaveSeparateSpaces = screensHaveSeparateSpaces
        self.currentSpace = currentSpace
        self.readerSymbol = readerSymbol
        self.managedDisplaySpaces = managedDisplaySpaces
    }

    public static var activeSpaceOnly: DisplaySpaceSource {
        DisplaySpaceSource(connectedDisplays: { [] }, screensHaveSeparateSpaces: { true }, currentSpace: nil)
    }

    @MainActor public static let system = DisplaySpaceSource(
        connectedDisplays: { ManagedDisplaySpacesReader.connectedDisplays() },
        screensHaveSeparateSpaces: { NSScreen.screensHaveSeparateSpaces },
        currentSpace: ManagedDisplaySpacesReader.currentSpace,
        readerSymbol: ManagedDisplaySpacesReader.symbol,
        managedDisplaySpaces: { ManagedDisplaySpacesReader.managedDisplaySpaces() })
}

public struct NativeSpaceReadings: Equatable, Sendable {
    public var activeSpace: UInt64?
    public var displaySpaces: [DisplayID: UInt64]
    public var managedDisplaySpaces: [String: UInt64]
    public var screensHaveSeparateSpaces: Bool
    public var readerSymbol: String?
    public var tracksEachDisplay: Bool
}

@MainActor
public final class DesktopScope {
    public private(set) var relation = DesktopRelation.unknown
    public var cacheMaxAge: Duration = .milliseconds(250)
    public var onReadings: ((NativeSpaceReadings) -> Void)?
    private let currentDesktopID: () -> UInt64?
    private let displaySource: DisplaySpaceSource
    private let userSessionIsActive: () -> Bool
    private let now: () -> ContinuousClock.Instant
    private var homeDesktopID: UInt64?
    private var trackedDisplays: [DisplayID] = []
    private var displayHomes: [DisplayID: UInt64] = [:]
    private var screensHaveSeparateSpaces = true
    private var answeredAt: ContinuousClock.Instant?

    public init() {
        currentDesktopID = { SkyLight.activeSpace() }
        displaySource = .system
        userSessionIsActive = { NativeUserSessionReader.isActive() }
        now = { .now }
    }

    public init(currentDesktopID: @escaping () -> UInt64?, displaySource: DisplaySpaceSource = .activeSpaceOnly,
                userSessionIsActive: @escaping () -> Bool = { true },
                now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.currentDesktopID = currentDesktopID
        self.displaySource = displaySource
        self.userSessionIsActive = userSessionIsActive
        self.now = now
    }

    public var connectedDisplays: [DisplayID] { displaySource.connectedDisplays() }

    public func bindToCurrentDesktop() -> Bool {
        if homeDesktopID != nil {
            bind(displays: connectedDisplays)
            return refresh() == .home
        }
        screensHaveSeparateSpaces = displaySource.screensHaveSeparateSpaces()
        let displays = connectedDisplays
        let activeSpace = currentDesktopID().flatMap { $0 == 0 ? nil : $0 }
        let displaySpaces = readDisplaySpaces(displays)
        defer { reportReadings(activeSpace: activeSpace, displaySpaces: displaySpaces) }
        guard let activeSpace else {
            relation = .unknown
            return false
        }
        homeDesktopID = activeSpace
        trackedDisplays = displays
        displayHomes = displaySpaces
        relation = .home
        answeredAt = now()
        return true
    }

    @discardableResult
    public func bind(displays: [DisplayID]) -> Bool {
        guard homeDesktopID != nil, Set(displays) != Set(trackedDisplays) else { return false }
        let wasTrackingEachDisplay = tracksEachDisplay
        let added = displays.filter { !trackedDisplays.contains($0) }
        let addedSpaces = readDisplaySpaces(added)
        trackedDisplays = displays
        displayHomes = displayHomes.filter { displays.contains($0.key) }.merging(addedSpaces) { old, _ in old }
        if wasTrackingEachDisplay, !tracksEachDisplay, displays.count == 1, let home = displayHomes[displays[0]] {
            homeDesktopID = home
        }
        answeredAt = nil
        reportReadings(activeSpace: currentDesktopID().flatMap { $0 == 0 ? nil : $0 },
                       displaySpaces: readDisplaySpaces(displays))
        return true
    }

    @discardableResult
    public func refresh() -> DesktopRelation {
        if let answeredAt, relation != .unknown, now() - answeredAt < cacheMaxAge { return relation }
        guard MainThreadActivity.during("desktopScope session", userSessionIsActive) else {
            relation = .unknown
            answeredAt = nil
            return relation
        }
        guard let homeDesktopID else {
            relation = .unknown
            answeredAt = nil
            return relation
        }
        let home: Bool?
        if tracksEachDisplay, let currentSpace = displaySource.currentSpace {
            let displays = trackedDisplays
            let spaces = MainThreadActivity.during("desktopScope displaySpaces") { displays.map(currentSpace) }
            home = spaces.contains { $0 == nil || $0 == 0 }
                ? nil : zip(displays, spaces).allSatisfy { displayHomes[$0] == $1 }
        } else {
            let id = MainThreadActivity.during("desktopScope activeSpace", currentDesktopID)
            home = id == nil || id == 0 ? nil : id == homeDesktopID
        }
        guard let home else {
            relation = .unknown
            answeredAt = nil
            return relation
        }
        relation = home ? .home : .away
        answeredAt = now()
        return relation
    }

    public func invalidate() {
        answeredAt = nil
    }

    public func reset() {
        homeDesktopID = nil
        trackedDisplays = []
        displayHomes = [:]
        relation = .unknown
        answeredAt = nil
    }

    private var tracksEachDisplay: Bool {
        screensHaveSeparateSpaces && trackedDisplays.count > 1 && displaySource.currentSpace != nil
            && trackedDisplays.allSatisfy { displayHomes[$0] != nil }
    }

    private func readDisplaySpaces(_ displays: [DisplayID]) -> [DisplayID: UInt64] {
        guard let currentSpace = displaySource.currentSpace else { return [:] }
        var spaces: [DisplayID: UInt64] = [:]
        for display in displays {
            if let id = currentSpace(display), id != 0 { spaces[display] = id }
        }
        return spaces
    }

    private func reportReadings(activeSpace: UInt64?, displaySpaces: [DisplayID: UInt64]) {
        guard let onReadings else { return }
        onReadings(NativeSpaceReadings(
            activeSpace: activeSpace, displaySpaces: displaySpaces,
            managedDisplaySpaces: displaySource.managedDisplaySpaces(),
            screensHaveSeparateSpaces: screensHaveSeparateSpaces,
            readerSymbol: displaySource.currentSpace == nil ? nil : displaySource.readerSymbol,
            tracksEachDisplay: tracksEachDisplay))
    }
}

enum NativeUserSessionReader {
    static func isActive() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue != true
    }
}
