import Rune

/// Shared focus-ring geometry for controls that draw an external ring.
public struct FocusRingMetrics: Sendable, Hashable {
    public var width: Float
    public var offset: Float

    public init(width: Float = 2, offset: Float = 2) {
        self.width = width
        self.offset = offset
    }

    public static func kit(_ kit: Kit) -> Self { Self() }
    public static func inset(_ width: Float) -> Self {
        let width = kitNonNeg(width)
        return Self(width: width, offset: -width)
    }
}

public struct RadioLook: Sendable, Hashable {
    public var size: Float
    public var dotSize: Float
    public var sheen: Bool
    public var dotDepth: Bool
    public var borderWidth: Float
    public var uncheckedFill: Color?
    public var uncheckedBorder: Color?
    public var checkedFill: Color?
    public var checkedBorder: Color?
    public var dotFill: Color?

    public init(
        size: Float = 16, dotSize: Float = 6, sheen: Bool = true, dotDepth: Bool = true,
        borderWidth: Float = 0.5, uncheckedFill: Color? = nil, uncheckedBorder: Color? = nil,
        checkedFill: Color? = nil, checkedBorder: Color? = nil, dotFill: Color? = nil
    ) {
        self.size = size
        self.dotSize = dotSize
        self.sheen = sheen
        self.dotDepth = dotDepth
        self.borderWidth = borderWidth
        self.uncheckedFill = uncheckedFill
        self.uncheckedBorder = uncheckedBorder
        self.checkedFill = checkedFill
        self.checkedBorder = checkedBorder
        self.dotFill = dotFill
    }

    public static func kit(_ kit: Kit) -> Self { Self() }
    public static func flat(_ kit: Kit) -> Self { Self(sheen: false, dotDepth: false) }
}

public struct BadgeMetrics: Sendable, Hashable {
    public var height: Float
    public var paddingX: Float
    public var radius: Float
    public var borderWidth: Float

    public init(height: Float = 16, paddingX: Float = 4, radius: Float = 2, borderWidth: Float = 0.5) {
        self.height = height
        self.paddingX = paddingX
        self.radius = radius
        self.borderWidth = borderWidth
    }

    public static func kit(_ kit: Kit) -> Self { Self(radius: kit.radius.xs) }
}

public struct CalloutMetrics: Sendable, Hashable {
    public var paddingX: Float
    public var paddingY: Float
    public var gap: Float
    public var radius: Float
    public var borderWidth: Float
    public var neutralFill: Color?
    public var neutralBorder: Color?

    public init(
        paddingX: Float = 12, paddingY: Float = 10, gap: Float = 10, radius: Float = 6,
        borderWidth: Float = 1, neutralFill: Color? = nil, neutralBorder: Color? = nil
    ) {
        self.paddingX = paddingX
        self.paddingY = paddingY
        self.gap = gap
        self.radius = radius
        self.borderWidth = borderWidth
        self.neutralFill = neutralFill
        self.neutralBorder = neutralBorder
    }

    public static func kit(_ kit: Kit) -> Self { Self(radius: kit.radius.md) }
}

public struct ImageZoomMetrics: Sendable, Hashable {
    public var barRadius: Float
    public var previewBarFill: Color?
    public var stageBackdropFill: Color?
    public var stageBarFill: Color?
    public var stageBarBorderWidth: Float
    public var stageBarBorderColor: Color?

    public init(
        barRadius: Float = 8, previewBarFill: Color? = nil, stageBackdropFill: Color? = nil,
        stageBarFill: Color? = nil, stageBarBorderWidth: Float = 0.5, stageBarBorderColor: Color? = nil
    ) {
        self.barRadius = barRadius
        self.previewBarFill = previewBarFill
        self.stageBackdropFill = stageBackdropFill
        self.stageBarFill = stageBarFill
        self.stageBarBorderWidth = stageBarBorderWidth
        self.stageBarBorderColor = stageBarBorderColor
    }

    public static func kit(_ kit: Kit) -> Self { Self(barRadius: kit.radius.lg) }
}

extension Kit {
    public func focusRingMetrics() -> FocusRingMetrics {
        let m = metrics.focusRing ?? .kit(self)
        return FocusRingMetrics(width: kitNonNeg(m.width), offset: m.offset.isFinite ? m.offset : 0)
    }

    func controlFocusRing<State>(_ element: El<State>, forced: Bool = false) -> El<State> {
        let m = focusRingMetrics()
        return focusRingState(element, m.width, m.offset, forced)
    }

    public func radioLook() -> RadioLook {
        var m = metrics.radioLook ?? .kit(self)
        m.size = kitNonNeg(m.size)
        m.dotSize = min(m.size, kitNonNeg(m.dotSize))
        m.borderWidth = kitNonNeg(m.borderWidth)
        return m
    }

    public func badgeMetrics() -> BadgeMetrics {
        var m = metrics.badge ?? .kit(self)
        m.height = kitNonNeg(m.height)
        m.paddingX = kitNonNeg(m.paddingX)
        m.radius = kitNonNeg(m.radius)
        m.borderWidth = kitNonNeg(m.borderWidth)
        return m
    }

    public func calloutMetrics() -> CalloutMetrics {
        var m = metrics.callout ?? .kit(self)
        m.paddingX = kitNonNeg(m.paddingX)
        m.paddingY = kitNonNeg(m.paddingY)
        m.gap = kitNonNeg(m.gap)
        m.radius = kitNonNeg(m.radius)
        m.borderWidth = kitNonNeg(m.borderWidth)
        return m
    }

    public func imageZoomMetrics() -> ImageZoomMetrics {
        var m = metrics.imageZoom ?? .kit(self)
        m.barRadius = kitNonNeg(m.barRadius)
        m.stageBarBorderWidth = kitNonNeg(m.stageBarBorderWidth)
        return m
    }
}

/// Optional active-state colors for a pressed toggle or expanded disclosure.
public struct IconButtonLook: Sendable, Hashable {
    public var activeFill: Color?
    public var activeHover: Color?
    public var activeInk: Color?

    public init(activeFill: Color? = nil, activeHover: Color? = nil, activeInk: Color? = nil) {
        self.activeFill = activeFill
        self.activeHover = activeHover
        self.activeInk = activeInk
    }

    public static func kit(_ kit: Kit) -> Self { Self() }
}
