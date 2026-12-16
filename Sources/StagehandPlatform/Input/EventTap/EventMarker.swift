import Carbon

enum EventMarker {
    static let hotKeySignature: OSType = 0x53544748
    /// Stamped into `eventSourceUserData` on replayed events so the tap passes them through ("STGHAND").
    static let replayedKeyEvent: Int64 = 0x53544748414E44
    /// Marks pointer events Stagehand posts, so the input tap does not count them as real.
    static let syntheticPointer: Int64 = 0x5354_4844 // "STHD"
}
