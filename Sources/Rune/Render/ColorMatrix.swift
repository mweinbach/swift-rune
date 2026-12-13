import RuneRef

extension ColorMatrix {
    public func apply(_ color: Color) -> Color {
        let value = applyLinear(SIMD4(color.r, color.g, color.b, color.a))
        return Color(r: value.x, g: value.y, b: value.z, a: value.w)
    }
}

/// A single shared composed matrix for each authored filter. Carry a reference
/// through paint contexts to keep unfiltered nodes small.
final class InheritedColorMatrix: Sendable {
    let matrix: ColorMatrix

    private let exempt: Bool

    private init(_ matrix: ColorMatrix, exempt: Bool) {
        self.matrix = matrix
        self.exempt = exempt
    }

    static func resolve(_ own: ColorMatrix?, parent: InheritedColorMatrix?,
                        smartInvert: Bool? = nil) -> InheritedColorMatrix? {
        let inherited = parent?.exempt ?? false
        let exempt = smartInvert ?? inherited
        guard own != nil || inherited != exempt else { return parent }
        var combined = parent?.matrix ?? .identity
        if let own { combined = own.then(combined) }
        // Flip exactly once when entering or leaving an exempt subtree.
        if inherited != exempt { combined = combined.then(.invert(1)) }
        guard combined.isFinite, exempt || !combined.isIdentity else { return nil }
        return InheritedColorMatrix(combined, exempt: exempt)
    }
}
