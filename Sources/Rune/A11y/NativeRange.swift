extension AccessibilityNode {
    /// A mixed slider keeps its spoken value. Numeric interfaces must not
    /// synthesize a zero or serialize an invalid sample to a native bridge.
    internal var nativeRange: A11yRange? {
        guard !isSecure, let range, range.value.isFinite, range.usableBounds() != nil else { return nil }
        return A11yRange(value: range.value, min: range.min, max: range.max, step: range.usableStep())
    }
}
