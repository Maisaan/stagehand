extension BinaryFloatingPoint {
    var positiveFinite: Self? {
        isFinite && self > 0 ? self : nil
    }
}
