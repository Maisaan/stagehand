import Carbon

enum EventMarker {
    static let hotKeySignature: OSType = 0x53544748
    static let replayedKeyEvent: Int64 = 0x53544748414E44
    static let syntheticPointer: Int64 = 0x5354_4844
}
