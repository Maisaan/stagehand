import CoreGraphics

extension CGSize {
    init(along: CGFloat, across: CGFloat, axis: SplitAxis) {
        self = axis == .horizontal ? CGSize(width: along, height: across) : CGSize(width: across, height: along)
    }

    func length(along axis: SplitAxis) -> CGFloat {
        axis == .horizontal ? width : height
    }

    func length(across axis: SplitAxis) -> CGFloat {
        axis == .horizontal ? height : width
    }
}
