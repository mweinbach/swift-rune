import RuneTaffy

private func fractionalInset(_ value: Float?) -> LengthPercentageAuto {
    guard let value else { return .auto }
    // Percentages may extend past either edge. Canonicalize signed zero and
    // non-finite values without clamping intentional overhangs.
    return .percent(value.isFinite && value != 0 ? value : 0)
}

extension El {
    /// Place the child at a fraction of the parent's padding box, clearing
    /// the opposite edges. A fraction of one reaches the far edge.
    public consuming func absoluteFrac(_ left: Float, _ top: Float) -> Self {
        pinFrac(left, top, nil, nil)
    }

    public consuming func absoluteFrac(x: Float, y: Float) -> Self {
        absoluteFrac(x, y)
    }

    @discardableResult
    public mutating func setAbsoluteFrac(_ left: Float, _ top: Float) -> Self {
        setPinFrac(left, top, nil, nil)
    }

    /// Fractions are resolved on the corresponding axis of the containing
    /// block. Pin both opposite edges to let an auto-sized child stretch.
    public consuming func pinFrac(_ left: Float?, _ top: Float?, _ right: Float?, _ bottom: Float?) -> Self {
        var result = self
        result.setPinFrac(left, top, right, bottom)
        return result
    }

    public consuming func pinFrac(
        top: Float? = nil, right: Float? = nil, bottom: Float? = nil, left: Float? = nil
    ) -> Self {
        pinFrac(left, top, right, bottom)
    }

    @discardableResult
    public mutating func setPinFrac(_ left: Float?, _ top: Float?, _ right: Float?, _ bottom: Float?) -> Self {
        layout.isAbsolute = true
        layout.insetLeft = fractionalInset(left)
        layout.insetTop = fractionalInset(top)
        layout.insetRight = fractionalInset(right)
        layout.insetBottom = fractionalInset(bottom)
        return self
    }

    @discardableResult
    public mutating func setPinFrac(
        left: Float? = nil, top: Float? = nil, right: Float? = nil, bottom: Float? = nil
    ) -> Self {
        setPinFrac(left, top, right, bottom)
    }

    /// Pin the left edge without changing the other insets.
    public consuming func leftFrac(_ value: Float) -> Self {
        var result = self
        result.setLeftFrac(value)
        return result
    }

    @discardableResult
    public mutating func setLeftFrac(_ value: Float) -> Self {
        layout.isAbsolute = true
        layout.insetLeft = fractionalInset(value)
        return self
    }

    /// Pin the top edge without changing the other insets.
    public consuming func topFrac(_ value: Float) -> Self {
        var result = self
        result.setTopFrac(value)
        return result
    }

    @discardableResult
    public mutating func setTopFrac(_ value: Float) -> Self {
        layout.isAbsolute = true
        layout.insetTop = fractionalInset(value)
        return self
    }

    /// Pin the right edge without changing the other insets.
    public consuming func rightFrac(_ value: Float) -> Self {
        var result = self
        result.setRightFrac(value)
        return result
    }

    @discardableResult
    public mutating func setRightFrac(_ value: Float) -> Self {
        layout.isAbsolute = true
        layout.insetRight = fractionalInset(value)
        return self
    }

    /// Pin the bottom edge without changing the other insets.
    public consuming func bottomFrac(_ value: Float) -> Self {
        var result = self
        result.setBottomFrac(value)
        return result
    }

    @discardableResult
    public mutating func setBottomFrac(_ value: Float) -> Self {
        layout.isAbsolute = true
        layout.insetBottom = fractionalInset(value)
        return self
    }
}
