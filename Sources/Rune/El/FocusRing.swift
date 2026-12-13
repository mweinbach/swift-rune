extension El {
    /// Lets pointer and programmatic focus draw the explicit ring, including
    /// the ring of a named target or a keyboard-visible group.
    public func focusRingAlways(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().focusRingAlways = enabled
        return copy
    }

    /// Suppresses this group's focus-within ring while the named descendant
    /// or one of its children has focus. Each call adds a distinct exception.
    public func focusWithinRingExcept(_ key: String) -> Self {
        guard !key.isEmpty, _cold?.focusRingExclusions.contains(where: { matchesAuthoredKey($0, key) }) != true
        else { return self }
        var copy = self
        copy.ensureCold().focusRingExclusions.append(key)
        return copy
    }

    /// Positional ring overloads use the same width, offset and color order.
    public func focusRing(_ width: Float, _ offset: Float, _ color: Color) -> Self {
        focusRing(width, offset: offset, color)
    }

    public func focusWithinRing(_ width: Float, _ offset: Float, _ color: Color) -> Self {
        focusWithinRing(color, width: width, offset: offset)
    }

    public func focusWithinRing(_ width: Float, offset: Float, _ color: Color) -> Self {
        focusWithinRing(color, width: width, offset: offset)
    }

    public func focusVisibleWithinRing(_ width: Float, _ offset: Float, _ color: Color) -> Self {
        focusVisibleWithinRing(color, width: width, offset: offset)
    }

    internal var drawsCustomFocusRing: Bool {
        focusRingColor != nil || focusWithinRing != nil || _cold?.focusRingFor != nil
    }

    internal var showsRingForAllInputs: Bool { _cold?.focusRingAlways == true }
}

extension ElColdData {
    internal func matchesFocusRingValues(_ old: ElColdData) -> Bool {
        focusRingColor == old.focusRingColor && focusRingWidth == old.focusRingWidth &&
            focusRingOffset == old.focusRingOffset && focusRingRadius == old.focusRingRadius &&
            focusRingAlways == old.focusRingAlways && focusRingExclusions == old.focusRingExclusions &&
            focusWithinKeyboard == old.focusWithinKeyboard && focusWithinFlat == old.focusWithinFlat &&
            focusWithinRing?.width == old.focusWithinRing?.width && focusWithinRing?.offset == old.focusWithinRing?.offset &&
            focusWithinRing?.color == old.focusWithinRing?.color && noFocusRing == old.noFocusRing &&
            focusRingFor?.key == old.focusRingFor?.key && focusRingFor?.width == old.focusRingFor?.width &&
            focusRingFor?.offset == old.focusRingFor?.offset && focusRingFor?.color == old.focusRingFor?.color
    }
}
