import CoreGraphics

/// Where an attached sheet sits on its window. AppKit centers a sheet below the
/// title bar and moves it with the window, so it is kept relative to the top center.
struct SheetPlacement: Equatable, Sendable {
    let midXOffset: CGFloat
    let minYOffset: CGFloat
    let size: CGSize

    init(sheet: CGRect, owner: CGRect) {
        midXOffset = sheet.midX - owner.midX
        minYOffset = sheet.minY - owner.minY
        size = sheet.size
    }

    func frame(over owner: CGRect) -> CGRect {
        CGRect(x: owner.midX + midXOffset - size.width / 2, y: owner.minY + minYOffset,
               width: size.width, height: size.height)
    }
}
