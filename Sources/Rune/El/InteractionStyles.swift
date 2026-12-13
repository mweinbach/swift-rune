import RuneMotion

public extension El {
    /// Replace this element’s fill while the nearest ancestor hover group is active.
    /// Transparent is a real replacement. Local hover and press replacements take precedence.
    consuming func groupFill(_ color: Color) -> Self {
        var copy = self
        copy.ensureCold().groupFill = color
        return copy
    }

    /// Replace the existing border color without changing its geometry.
    consuming func groupBorder(_ color: Color) -> Self {
        var copy = self
        copy.ensureCold().groupBorder = color
        return copy
    }

    /// Switch the painted corners, retaining layout, hit bounds and child clipping.
    consuming func hoverRadius(_ points: Float) -> Self {
        var copy = self
        copy.ensureCold().hoverRadius = points.isFinite && points > 0 ? points : 0
        return copy
    }

    /// The ancestor group's painted radius. A direct hover radius, including zero, wins.
    consuming func groupRadius(_ points: Float) -> Self {
        var copy = self
        copy.ensureCold().groupRadius = points.isFinite && points > 0 ? points : 0
        return copy
    }

    /// Multiply the presented scale during hover. Invalid factors remove the modifier.
    consuming func hoverScale(_ factor: Float) -> Self {
        var copy = self
        let value = factor.isFinite && factor > 0 && factor != 1 ? factor : nil
        if value != nil || copy._cold != nil { copy.ensureCold().hoverScale = value }
        return copy
    }

    /// Multiply the presented scale while the enclosing hover group is active.
    consuming func groupScale(_ factor: Float) -> Self {
        var copy = self
        let value = factor.isFinite && factor > 0 && factor != 1 ? factor : nil
        if value != nil || copy._cold != nil { copy.ensureCold().groupScale = value }
        return copy
    }

    @discardableResult mutating func setHover(_ color: Color) -> Self { hoverBg = color; return self }
    @discardableResult mutating func setPress(_ color: Color) -> Self { pressBg = color; return self }
}
