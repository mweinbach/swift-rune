extension WindowBackdrop {
    /// Stable host values are independent of Swift's string-based Codable representation.
    internal var hostTag: UInt8 {
        switch self {
        case .none: 0
        case .mica: 1
        case .micaAlt: 2
        case .acrylic: 3
        case .blur: 4
        }
    }

    internal var supportBit: UInt8 {
        let tag = hostTag
        return tag == 0 ? 0 : 1 << (tag - 1)
    }

    /// Swift also allows a backdrop on the portable options passed to a window.
    internal func resolvingFallback(_ option: WindowBackdrop) -> WindowBackdrop {
        isActive ? self : option
    }
}

/// Stored on Runtime and Cx, copied into memo inputs on every frame. Disabling
/// a backdrop is always available and never changes the host's support bits.
internal struct WindowBackdropSupport: Hashable, Sendable, ExpressibleByArrayLiteral {
    private(set) var bits: UInt8 = 0

    init(_ supported: some Sequence<WindowBackdrop>) {
        for backdrop in supported { bits |= backdrop.supportBit }
    }

    init(arrayLiteral elements: WindowBackdrop...) {
        self.init(elements)
    }

    var isEmpty: Bool { bits == 0 }

    func contains(_ backdrop: WindowBackdrop) -> Bool {
        let bit = backdrop.supportBit
        return bit == 0 || bits & bit != 0
    }

    mutating func set(_ backdrop: WindowBackdrop, supported: Bool) {
        if supported { bits |= backdrop.supportBit }
        else { bits &= ~backdrop.supportBit }
    }
}
