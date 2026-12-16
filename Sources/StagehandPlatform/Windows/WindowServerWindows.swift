import CoreGraphics
import Foundation

public struct WindowServerWindow: Equatable, Sendable {
    public let number: CGWindowID
    public let ownerPID: pid_t
    public let level: Int
    public let frame: CGRect
}

public enum WindowServerWindows {
    public static func onScreenFrontToBack() -> [WindowServerWindow] {
        let windows = separateConnection.map { $0.windows(numbered: $0.onScreenNumbers()) }
            ?? publicList([.optionOnScreenOnly, .excludeDesktopElements])
        return windows.filter { $0.level > Int(CGWindowLevelForKey(.desktopIconWindow)) }
    }

    static func all() -> [WindowServerWindow] {
        separateConnection.map { $0.windows(numbered: $0.allNumbers()) } ?? publicList(.optionAll)
    }

    static let separateConnection = SeparateWindowServerConnection()

    static func publicList(_ options: CGWindowListOption) -> [WindowServerWindow] {
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard let number = window[kCGWindowNumber as String] as? CGWindowID,
                  let ownerPID = window[kCGWindowOwnerPID as String] as? pid_t,
                  let level = window[kCGWindowLayer as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return WindowServerWindow(number: number, ownerPID: ownerPID, level: level, frame: frame)
        }
    }
}

struct SeparateWindowServerConnection: Sendable {
    private typealias NewConnection = @convention(c) (Int32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias ListAll = @convention(c) (
        Int32, Int32, Int32, UnsafeMutablePointer<CGWindowID>, UnsafeMutablePointer<Int32>) -> Int32
    private typealias ListTagged = @convention(c) (
        Int32, Int32, Int32, UnsafeMutablePointer<CGWindowID>, UnsafeMutablePointer<Int32>,
        Int32, UnsafePointer<UInt64>, UnsafePointer<UInt64>, Int32) -> Int32

    private static let anyOwner: Int32 = 0
    private static let onScreenOnly: Int32 = 1
    private static let noTags: [UInt64] = [0]
    private static let tagBits: Int32 = 64
    private static let capacity = 4_096

    let connection: Int32
    private let listAll: ListAll
    private let listTagged: ListTagged
    private let query: WindowServerQuery

    init?() {
        guard let main = SkyLight.connection(),
              let newConnection = SkyLight.function("SLSNewConnection", as: NewConnection.self),
              let listAll = SkyLight.function("SLSGetWindowList", as: ListAll.self),
              let listTagged = SkyLight.function("SLSGetWindowListWithTags", as: ListTagged.self),
              let query = WindowServerQuery() else { return nil }
        var connection: Int32 = 0
        guard newConnection(0, &connection) == 0, connection != 0, connection != main else { return nil }
        self.connection = connection
        self.listAll = listAll
        self.listTagged = listTagged
        self.query = query
    }

    func onScreenNumbers() -> [CGWindowID] {
        numbers { ids, count in
            listTagged(connection, Self.anyOwner, Int32(Self.capacity), ids, count,
                       Self.onScreenOnly, Self.noTags, Self.noTags, Self.tagBits)
        }
    }

    func allNumbers() -> [CGWindowID] {
        numbers { ids, count in listAll(connection, Self.anyOwner, Int32(Self.capacity), ids, count) }
    }

    func windows(numbered numbers: [CGWindowID]) -> [WindowServerWindow] {
        var found: [CGWindowID: WindowServerWindow] = [:]
        query.forEachWindow(numbered: numbers, on: connection) { iterator in
            let window = query.window(at: iterator)
            found[window.number] = window
        }
        return numbers.compactMap { found[$0] }
    }

    func cornerRadii(windowNumber: CGWindowID) -> [NSNumber] {
        var radii: [NSNumber] = []
        query.forEachWindow(numbered: [windowNumber], on: connection) { radii = query.cornerRadii(at: $0) }
        return radii
    }

    private func numbers(
        _ list: (UnsafeMutablePointer<CGWindowID>, UnsafeMutablePointer<Int32>) -> Int32
    ) -> [CGWindowID] {
        var ids = [CGWindowID](repeating: 0, count: Self.capacity)
        var count: Int32 = 0
        guard list(&ids, &count) == 0 else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}
