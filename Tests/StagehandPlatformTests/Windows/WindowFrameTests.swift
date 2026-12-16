import ApplicationServices
import Foundation
import CoreGraphics
import Testing
import StagehandCore
@testable import StagehandPlatform

@MainActor
struct WindowFrameTests {
    @Test func aDialogFollowsItsOwnerWithoutMovingTwiceWhenAppKitAlreadyMovedIt() {
        let ownerBefore = CGPoint(x: 100, y: 100)
        let ownerAfter = CGPoint(x: 500, y: 150)
        let dialogBefore = CGPoint(x: 180, y: 130)

        #expect(WindowSystem.ownedWindowPosition(
            ownerBefore: ownerBefore, ownerAfter: ownerAfter,
            childBefore: dialogBefore, childAfter: dialogBefore
        ) == CGPoint(x: 580, y: 180))
        #expect(WindowSystem.ownedWindowPosition(
            ownerBefore: ownerBefore, ownerAfter: ownerAfter,
            childBefore: dialogBefore, childAfter: CGPoint(x: 580, y: 180)
        ) == nil)
        #expect(WindowSystem.ownedWindowPosition(
            ownerBefore: ownerBefore, ownerAfter: ownerBefore,
            childBefore: dialogBefore, childAfter: CGPoint(x: 200, y: 150)
        ) == nil)
    }

    @Test func aSheetStaysCenteredBelowTheTitleBarWhenItsWindowMovesOrResizes() {
        let placement = SheetPlacement(
            sheet: CGRect(x: 150, y: 128, width: 400, height: 700),
            owner: CGRect(x: 100, y: 100, width: 500, height: 300)
        )
        #expect(placement.frame(over: CGRect(x: 1_000, y: 50, width: 800, height: 300))
            == CGRect(x: 1_200, y: 78, width: 400, height: 700))
    }

    @Test(arguments: [NavigationAction.focusPrevious, .goToSpace(index: 1)], [CGFloat(0), 1])
    func returningToAParkedSharedWindowDoesNotResizeIt(action: NavigationAction, extraWidth: CGFloat) throws {
        let viewport = CGRect(x: 0, y: 40, width: 1000, height: 700)
        var state = WorkspaceState(spaces: [
            SpaceState(windowIDs: ["shared", "other"], focusedWindowID: "shared")
        ])
        #expect(state.apply(.shareToSpace(index: 1)) == true)
        let original = try #require(WindowLayout.placements(for: state, availableFrame: viewport)
            .first { $0.windowID == "shared" }).frame
        var actual = original
        actual.size.width += extraWidth
        var parking = WindowParking()
        #expect(parking.park(frame: actual, bounds: viewport, displays: [viewport],
                             setPosition: { actual.origin = $0; return true }, readFrame: { actual }) == true)
        #expect(actual.minY == original.minY)

        #expect(state.apply(.focusNext) == true)
        #expect(state.apply(action) == true)
        let destination = try #require(WindowLayout.placements(for: state, availableFrame: viewport)
            .first { $0.windowID == "shared" && $0.isFocused && $0.isVisible }).frame
        var sizeWrites: [CGSize] = []
        var positionWrites: [CGPoint] = []
        let restored = parking.restore(to: destination, setFrame: { frame in
            FrameWriteResult.write(frame: frame, resizeFirst: false, readFrame: { actual }, setSize: { size in
                sizeWrites.append(size)
                actual.size = size
                return true
            }, setPosition: { position in
                positionWrites.append(position)
                actual.origin = position
                return true
            }) == .matched
        }, readFrame: { actual })

        #expect(restored)
        #expect(actual.origin == destination.origin)
        #expect(actual.width == destination.width + extraWidth)
        #expect(actual.height == destination.height)
        #expect(sizeWrites.isEmpty)
        #expect(positionWrites == [destination.origin])
        #expect(parking.restoreFrame == nil)
    }

    @Test func anUnchangedVisibleSharedWindowNeedsNoFrameWrites() throws {
        let viewport = CGRect(x: 0, y: 40, width: 1000, height: 700)
        var state = WorkspaceState(spaces: [SpaceState(windowIDs: ["shared"])])
        #expect(state.apply(.shareToSpace(index: 1)) == true)
        let original = try #require(WindowLayout.placements(for: state, availableFrame: viewport).first).frame
        #expect(state.apply(.goToSpace(index: 1)) == true)
        let destination = try #require(WindowLayout.placements(for: state, availableFrame: viewport).first).frame
        #expect(destination == original)
        var writes = 0

        #expect(FrameWriteResult.write(frame: destination, readFrame: { original },
                                        setSize: { _ in writes += 1; return true },
                                        setPosition: { _ in writes += 1; return true }) == .matched)
        #expect(writes == 0)
    }

    @Test func resizingRetriesTheRequestedSizeAfterMoving() {
        var actual = CGRect(x: 0, y: 40, width: 600, height: 400)
        let destination = CGRect(x: 1000, y: 40, width: 1000, height: 700)
        let success = FrameWriteResult.write(frame: destination, readFrame: { actual }, setSize: { size in
            // The original display constrains the first size request.
            actual.size = CGSize(width: actual.minX == 0 ? min(size.width, 600) : size.width,
                                 height: size.height)
            return true
        }, setPosition: { position in
            actual.origin = position
            return true
        }) == .matched

        #expect(success)
        #expect(actual == destination)
    }

    @Test func restoringADifferentSharedWidthMovesBeforeResizing() throws {
        let viewport = CGRect(x: 0, y: 40, width: 1000, height: 700)
        var state = WorkspaceState(spaces: [
            SpaceState(windowIDs: ["shared"], widthFractions: ["shared": 0.9]),
            SpaceState(windowIDs: ["shared"], widthFractions: ["shared": 0.5])
        ])
        var actual = try #require(WindowLayout.placements(for: state, availableFrame: viewport).first).frame
        var parking = WindowParking()
        #expect(parking.park(frame: actual, bounds: viewport, displays: [viewport],
                             setPosition: { actual.origin = $0; return true }, readFrame: { actual }) == true)
        #expect(state.apply(.goToSpace(index: 1)) == true)
        let destination = try #require(WindowLayout.placements(for: state, availableFrame: viewport).first).frame
        var resizePositions: [CGPoint] = []
        let restored = parking.restore(to: destination, setFrame: { frame in
            FrameWriteResult.write(frame: frame, resizeFirst: false, readFrame: { actual }, setSize: { size in
                resizePositions.append(actual.origin)
                actual.size = size
                return true
            }, setPosition: { position in
                actual.origin = position
                return true
            }) == .matched
        }, readFrame: { actual })

        #expect(restored)
        #expect(actual == destination)
        #expect(resizePositions == [destination.origin])
        #expect(parking.restoreFrame == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func aPositionWriteSucceedsOnlyWhenTheWindowIsSeenToMove(setterReportsSuccess: Bool, windowMoves: Bool) {
        var actual = CGRect(x: 1000, y: 692, width: 900, height: 700)
        let destination = CGRect(x: 0, y: 40, width: 900, height: 700)
        let success = FrameWriteResult.write(frame: destination, readFrame: { actual }, setSize: { _ in true },
                                              setPosition: { position in
            if windowMoves { actual.origin = position }
            return setterReportsSuccess
        }) == .matched
        #expect(success == windowMoves)
    }

    @Test func aFailedRestorePositionDoesNotResizeAtTheParkingSide() {
        let original = CGRect(x: 1000, y: 692, width: 600, height: 700)
        let destination = CGRect(x: 0, y: 40, width: 900, height: 700)
        var sizeWrites = 0
        let success = FrameWriteResult.write(frame: destination, resizeFirst: false, readFrame: { original },
                                              setSize: { _ in sizeWrites += 1; return true },
                                              setPosition: { _ in false }) == .matched
        #expect(!success)
        #expect(sizeWrites == 0)
    }

    @Test(arguments: [false, true], [false, true])
    func aRefusedSizeWriteUsesObservedSize(sizeChanged: Bool, resizeFirst: Bool) {
        var actual = CGRect(x: 1000, y: 692, width: 600, height: 700)
        let destination = CGRect(x: 0, y: 40, width: 900, height: 700)
        let success = FrameWriteResult.write(frame: destination, resizeFirst: resizeFirst, readFrame: { actual }, setSize: { size in
            if sizeChanged { actual.size = size }
            return false
        }, setPosition: { position in
            actual.origin = position
            return true
        }) == .matched

        #expect(actual.origin == destination.origin)
        #expect(success == sizeChanged)
    }

    /// 2026-11-12: Chrome opened a window 1800 wide at x=322 on an 1800-wide screen. Resizing it
    /// there through AX stops at the screen edge, so every recovery read 1478 and blocked Start.
    @Test(arguments: [CGRect(x: 1660, y: 39, width: 900, height: 1130),
                      CGRect(x: 322, y: 123, width: 1478, height: 1130)])
    func aRecordedFramePastTheScreenEdgeReturnsTheWindowAtTheSizeTheAppKeeps(start: CGRect) {
        let screenMaxX: CGFloat = 1800
        let recorded = CGRect(x: 322, y: 123, width: 1800, height: 1130)
        var actual = start
        let clampAtScreenEdge: (CGSize) -> Bool = { size in
            actual.size = CGSize(width: min(size.width, screenMaxX - actual.minX), height: size.height)
            return true
        }
        let moveTo: (CGPoint) -> Bool = { actual.origin = $0; return true }

        let result = FrameWriteResult.write(frame: recorded, readFrame: { actual },
                                                   setSize: clampAtScreenEdge, setPosition: moveTo)

        #expect(result == .sizeChosenByApp)
        #expect(result.returnsWindowToOrigin)
        #expect(actual == CGRect(x: 322, y: 123, width: 1478, height: 1130))
        #expect(FrameWriteResult.write(frame: recorded, readFrame: { actual },
                                         setSize: clampAtScreenEdge, setPosition: moveTo) != .matched)
    }

    @Test func aSizeWriteTheAppDidNotAnswerKeepsTheWindowPendingRecovery() {
        var actual = CGRect(x: 1660, y: 39, width: 900, height: 1130)
        let recorded = CGRect(x: 322, y: 123, width: 1200, height: 900)
        let result = FrameWriteResult.write(frame: recorded, readFrame: { actual },
                                                   setSize: { _ in false },
                                                   setPosition: { actual.origin = $0; return true })

        #expect(actual.origin == recorded.origin)
        #expect(result == .failed)
        #expect(!result.returnsWindowToOrigin)
    }

    @Test func aWindowLeftAtTheParkingSideIsNeverReturnedWhateverItsSize() {
        var actual = CGRect(x: 1736, y: 123, width: 900, height: 1130)
        let recorded = CGRect(x: 322, y: 123, width: 1200, height: 1130)
        let result = FrameWriteResult.write(frame: recorded, readFrame: { actual },
                                                   setSize: { actual.size = $0; return true },
                                                   setPosition: { _ in false })

        #expect(result == .failed)
        #expect(!result.returnsWindowToOrigin)
    }
}

/// Batched Accessibility reads replace three round trips per frame. Each attribute
/// keeps its own result, and a busy app must not trigger slower individual reads.
@Test func batchedAttributeReadsKeepPerAttributeErrorsAndNeverRetryABusyApp() throws {
    var point = CGPoint(x: 12, y: 34)
    var error = AXError.noValue
    let position = try #require(AXValueCreate(.cgPoint, &point))
    let missing = try #require(AXValueCreate(.axError, &error))

    let decoded = try #require(AccessibilityValues.batchedAttributes(
        status: .success, values: [position, missing, NSNull()], count: 3
    ))
    #expect(AccessibilityValues.point(decoded[0].value) == point)
    #expect(decoded[0].error == .success)
    #expect(decoded[1].value == nil && decoded[1].error == .noValue)
    #expect(decoded[2].value == nil && decoded[2].error == .noValue)

    let busy = try #require(AccessibilityValues.batchedAttributes(status: .cannotComplete, values: nil, count: 2))
    #expect(busy.allSatisfy { $0.value == nil && $0.error == .cannotComplete })
    // Only an app that rejects batching falls back to individual reads.
    #expect(AccessibilityValues.batchedAttributes(status: .attributeUnsupported, values: nil, count: 2) == nil)
    #expect(AccessibilityValues.batchedAttributes(status: .success, values: [position], count: 2) == nil)
}

/// A busy app timed out the single unparking attempt, so navigation paused on a window that was still open.
@MainActor @Test func focusRestorationRetriesWhileTheAppIsBusy() async {
    var attempts = 0
    let restoration = await WindowSystem.restoreForFocus(restore: {
        attempts += 1
        return attempts == 3
    }, unavailable: { false })

    #expect(restoration.restored)
    #expect(restoration.attempts == 3)
}

@MainActor @Test func focusRestorationStopsForAMinimizedOrClosedWindow() async {
    let restoration = await WindowSystem.restoreForFocus(restore: { false }, unavailable: { true })

    #expect(!restoration.restored)
    #expect(restoration.attempts == 1)
}

@MainActor @Test func focusRestorationGivesUpAfterTheRecoveryWindow() async {
    let restoration = await WindowSystem.restoreForFocus(budgetMilliseconds: 100, restore: { false },
                                                         unavailable: { false })

    #expect(!restoration.restored)
    #expect(restoration.attempts > 1)
}

@Test func companionPanelCentersOnItsAnchorAndStaysOnScreen() {
    let bounds = CGRect(x: 0, y: 39, width: 1800, height: 1130)
    // A 1024-wide focused window at the ribbon's left edge; the panel lands on its center.
    let anchor = CGRect(x: 0, y: 204, width: 1024, height: 800)
    #expect(CompanionPanelPlacer.companionPanelOrigin(size: CGSize(width: 550, height: 440), over: anchor, within: bounds)
            == CGPoint(x: 237, y: 384))
    // A panel wider than the remaining room is kept inside the bounds.
    let edge = CGRect(x: 1500, y: 39, width: 300, height: 1130)
    #expect(CompanionPanelPlacer.companionPanelOrigin(size: CGSize(width: 550, height: 440), over: edge, within: bounds)
            == CGPoint(x: 1250, y: 384))
    // A panel taller than the bounds pins to the top.
    #expect(CompanionPanelPlacer.companionPanelOrigin(size: CGSize(width: 100, height: 2000), over: anchor, within: bounds).y == 39)
}

@Test func onlyPanelsAboveTheModalLevelCountAsCompanionPanels() {
    // The authentication panel draws at 1000; a launcher's panel at the modal level stays.
    #expect(CompanionPanelPlacer.isCompanionPanel(level: 1000))
    #expect(CompanionPanelPlacer.isCompanionPanel(level: Int(CGWindowLevelForKey(.modalPanelWindow)) + 1))
    #expect(!CompanionPanelPlacer.isCompanionPanel(level: Int(CGWindowLevelForKey(.modalPanelWindow))))
    #expect(!CompanionPanelPlacer.isCompanionPanel(level: 0))
    #expect(!CompanionPanelPlacer.isCompanionPanel(level: nil))
}

@Test(arguments: [CGFloat.nan, .infinity, -.infinity, 1e300])
func geometryAnotherAppReportsIsRejectedWhenItCannotBeAScreenFrame(bad: CGFloat) throws {
    var point = CGPoint(x: bad, y: 10)
    var size = CGSize(width: 800, height: bad)
    let position = try #require(AXValueCreate(.cgPoint, &point))
    let extent = try #require(AXValueCreate(.cgSize, &size))

    #expect(AccessibilityValues.point(position) == nil)
    #expect(AccessibilityValues.size(extent) == nil)
}

@Test func offscreenParkingCoordinatesStillDecode() throws {
    var point = CGPoint(x: -12_000, y: 4_000)
    let position = try #require(AXValueCreate(.cgPoint, &point))

    #expect(AccessibilityValues.point(position) == point)
}

@Test @MainActor func aCornerRadiusNoNativeWindowHasIsIgnored() {
    #expect(WindowCornerRadius.validatedRadius([16, 16, 16, 16]) == 16)
    #expect(WindowCornerRadius.validatedRadius([1e9, 1e9, 1e9, 1e9]) == nil)
}

@Test func sheetWindowNumberResolutionSkipsOwnerAndAmbiguousMatches() {
    let sheetFrame = CGRect(x: 370, y: 128, width: 260, height: 254)
    #expect(SheetReader.matchingSheetWindowNumber(
        pid: 42,
        ownerNumber: 10,
        frame: sheetFrame,
        windows: [
            (pid: 42, windowNumber: 10, frame: sheetFrame),
            (pid: 42, windowNumber: 11, frame: CGRect(x: 370.5, y: 128, width: 260, height: 254)),
            (pid: 99, windowNumber: 12, frame: sheetFrame),
        ]
    ) == 11)
    #expect(SheetReader.matchingSheetWindowNumber(
        pid: 42,
        ownerNumber: 10,
        frame: sheetFrame,
        windows: [(pid: 42, windowNumber: 10, frame: sheetFrame)]
    ) == nil)
    #expect(SheetReader.matchingSheetWindowNumber(
        pid: 42,
        ownerNumber: 10,
        frame: sheetFrame,
        windows: [
            (pid: 42, windowNumber: 11, frame: sheetFrame),
            (pid: 42, windowNumber: 12, frame: sheetFrame),
        ]
    ) == nil)
}

@Test func protectedPaymentExtensionPathsMatchOnlyPaymentAuthorizationUIExtension() {
    #expect(PaymentSheetGuard.isProtectedPaymentExecutablePath(
        "/System/Library/Frameworks/PassKit.framework/PlugIns/com.apple.PassKit.PaymentAuthorizationUIExtension.appex/Contents/MacOS/com.apple.PassKit.PaymentAuthorizationUIExtension"
    ))
    #expect(!PaymentSheetGuard.isProtectedPaymentExecutablePath("/Applications/Xcode.app/Contents/MacOS/Xcode"))
}

@Test func paymentSheetProtectionRequiresEvidenceBeforeOutliningAnotherSheet() {
    let sheet = CGRect(x: 100, y: 100, width: 300, height: 250)
    let elsewhere = (pid: pid_t(42), windowNumber: CGWindowID(8), frame: sheet.offsetBy(dx: 600, dy: 0))
    let overlap = (pid: pid_t(42), windowNumber: CGWindowID(9), frame: sheet.insetBy(dx: 20, dy: 20))
    #expect(!PaymentSheetGuard.avoidsSheetOverlay(sheetPID: 7, frame: sheet, paymentPIDs: [], windows: []))
    #expect(!PaymentSheetGuard.avoidsSheetOverlay(sheetPID: 7, frame: sheet, paymentPIDs: [42], windows: [elsewhere]))
    #expect(PaymentSheetGuard.avoidsSheetOverlay(sheetPID: 42, frame: sheet, paymentPIDs: [42], windows: [elsewhere]))
    #expect(PaymentSheetGuard.avoidsSheetOverlay(sheetPID: 7, frame: sheet, paymentPIDs: [42], windows: [elsewhere, overlap]))
    #expect(PaymentSheetGuard.avoidsSheetOverlay(sheetPID: 7, frame: sheet, paymentPIDs: [42, 56], windows: [elsewhere]))
    #expect(PaymentSheetGuard.avoidsSheetOverlay(sheetPID: 7, frame: sheet, paymentPIDs: nil, windows: []))
}
