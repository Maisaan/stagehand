@testable import StagehandCore

extension SpaceState {
    func widthFraction(for windowID: String) -> Double { tileWidthFraction(containing: windowID) }
}
