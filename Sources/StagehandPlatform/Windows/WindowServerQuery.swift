import CoreGraphics
import Foundation

struct WindowServerQuery {
    typealias Iterator = CFTypeRef
    private typealias Run = @convention(c) (Int32, CFArray, UInt32) -> Unmanaged<CFTypeRef>?
    private typealias CopyWindows = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private typealias Advance = @convention(c) (CFTypeRef) -> Bool
    private typealias ReadNumber = @convention(c) (CFTypeRef) -> CGWindowID
    private typealias ReadInteger = @convention(c) (CFTypeRef) -> Int32
    private typealias ReadRect = @convention(c) (CFTypeRef) -> CGRect
    private typealias ReadArray = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?

    private let run: Run
    private let copyWindows: CopyWindows
    private let advance: Advance
    private let number: ReadNumber
    private let ownerPID: ReadInteger
    private let level: ReadInteger
    private let screenRect: ReadRect
    private let cornerRadii: ReadArray

    init?() {
        guard let run = SkyLight.function("SLSWindowQueryWindows", as: Run.self),
              let copyWindows = SkyLight.function("SLSWindowQueryResultCopyWindows", as: CopyWindows.self),
              let advance = SkyLight.function("SLSWindowIteratorAdvance", as: Advance.self),
              let number = SkyLight.function("SLSWindowIteratorGetWindowID", as: ReadNumber.self),
              let ownerPID = SkyLight.function("SLSWindowIteratorGetPID", as: ReadInteger.self),
              let level = SkyLight.function("SLSWindowIteratorGetLevel", as: ReadInteger.self),
              let screenRect = SkyLight.function("SLSWindowIteratorGetScreenRect", as: ReadRect.self),
              let cornerRadii = SkyLight.function("SLSWindowIteratorGetCornerRadii", as: ReadArray.self) else { return nil }
        self.run = run
        self.copyWindows = copyWindows
        self.advance = advance
        self.number = number
        self.ownerPID = ownerPID
        self.level = level
        self.screenRect = screenRect
        self.cornerRadii = cornerRadii
    }

    func forEachWindow(numbered numbers: [CGWindowID], on connection: Int32, _ body: (Iterator) -> Void) {
        let ids = numbers.map { NSNumber(value: $0) } as CFArray
        guard let result = run(connection, ids, 0)?.takeRetainedValue() else { return }
        withExtendedLifetime(result) {
            guard let iterator = copyWindows(result)?.takeRetainedValue() else { return }
            while advance(iterator) { body(iterator) }
        }
    }

    func window(at iterator: Iterator) -> WindowServerWindow {
        WindowServerWindow(number: number(iterator), ownerPID: ownerPID(iterator),
                           level: Int(level(iterator)), frame: screenRect(iterator))
    }

    func cornerRadii(at iterator: Iterator) -> [NSNumber] {
        cornerRadii(iterator)?.takeUnretainedValue() as? [NSNumber] ?? []
    }
}
