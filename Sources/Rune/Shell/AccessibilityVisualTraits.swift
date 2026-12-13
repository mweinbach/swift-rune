/// Window-local presentation preferences that change the view and its memos.
/// A single byte is copied into every nested view's environment.
struct AccessibilityVisualTraits: OptionSet, Hashable, Sendable {
    let rawValue: UInt8
    @TaskLocal static var override: Self? = nil

    static let boldText = Self(rawValue: 1 << 0)
    static let buttonShapes = Self(rawValue: 1 << 1)
    static let differentiateWithoutColor = Self(rawValue: 1 << 2)
    static let invertColors = Self(rawValue: 1 << 3)
    static let largeContentViewerEnabled = Self(rawValue: 1 << 4)
}

extension Cx {
    /// Whether the user prefers heavier text.
    public func boldText() -> Bool { envState.accessibilityTraits.contains(.boldText) }

    /// Whether controls should have emphasized button outlines.
    public func buttonShapes() -> Bool { envState.accessibilityTraits.contains(.buttonShapes) }

    /// Whether indicators should convey distinctions through more than color.
    public func differentiateWithoutColor() -> Bool { envState.accessibilityTraits.contains(.differentiateWithoutColor) }

    /// Whether the platform is applying Smart Invert.
    public func invertColors() -> Bool { envState.accessibilityTraits.contains(.invertColors) }

    /// Whether iOS offers an enlarged preview for fixed-size controls.
    public func largeContentViewerEnabled() -> Bool { envState.accessibilityTraits.contains(.largeContentViewerEnabled) }
}

extension Runtime {
    private func setAccessibilityTrait(_ flag: AccessibilityVisualTraits, _ enabled: Bool) {
        guard cxSettings.accessibilityTraits.contains(flag) != enabled else { return }
        if enabled { cxSettings.accessibilityTraits.insert(flag) }
        else { cxSettings.accessibilityTraits.remove(flag) }
        // This generation participates in the environment hash of all memo scopes.
        cxSettings.languagesGen &+= 1
        markNeedsCommit()
    }

    public func boldText() -> Bool { cxSettings.accessibilityTraits.contains(.boldText) }
    public func setBoldText(_ enabled: Bool) { setAccessibilityTrait(.boldText, enabled) }

    public func buttonShapes() -> Bool { cxSettings.accessibilityTraits.contains(.buttonShapes) }
    public func setButtonShapes(_ enabled: Bool) { setAccessibilityTrait(.buttonShapes, enabled) }

    public func differentiateWithoutColor() -> Bool { cxSettings.accessibilityTraits.contains(.differentiateWithoutColor) }
    public func setDifferentiateWithoutColor(_ enabled: Bool) { setAccessibilityTrait(.differentiateWithoutColor, enabled) }

    public func invertColors() -> Bool { cxSettings.accessibilityTraits.contains(.invertColors) }
    public func setInvertColors(_ enabled: Bool) { setAccessibilityTrait(.invertColors, enabled) }

    public func largeContentViewerEnabled() -> Bool { cxSettings.accessibilityTraits.contains(.largeContentViewerEnabled) }
    public func setLargeContentViewerEnabled(_ enabled: Bool) { setAccessibilityTrait(.largeContentViewerEnabled, enabled) }
}
