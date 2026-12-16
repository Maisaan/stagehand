import CoreGraphics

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
