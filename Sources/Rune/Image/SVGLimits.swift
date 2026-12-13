/// Limits for restricted SVG icons and their bounded SMIL animations.
/// General raster SVGs have separate rendering and expansion budgets.
public struct SVGLimits: Equatable, Sendable {
    public static let maxSVGBytes: Int = 32 * 1024
    public static let maxOutputBytes: Int = 64 * 1024
    public static let maxDepth: Int = 16
    public static let maxElements: Int = 128
    public static let maxShapes: Int = 64
    public static let maxLayers: Int = 8
    public static let maxAnimations: Int = 16
    public static let maxAttrsPerTag: Int = 32
    public static let maxPathBytes: Int = 16 * 1024
    public static let maxPathCommands: Int = 1024
    public static let maxPointsNumbers: Int = 1024
    public static let maxKeyframes: Int = 64
    public static let maxDashEntries: Int = 32
    public static let minDashSum: Float = 0.5
    public static let maxTransformOps: Int = 8
    public static let minViewDim: Float = 1.0
    public static let maxViewDim: Float = 4096.0
    public static let minDurSecs: Float = 0.016
    public static let maxClockSecs: Float = 3600.0
    public static let maxRepeatCount: Float = 10_000.0
    public static let maxCoord: Float = 4096.0
    public static let maxStrokeWidth: Float = 256.0
    public static let maxScale: Float = 64.0
    public static let maxSkewDeg: Float = 85.0
    public static let minSplineY: Float = -4.0
    public static let maxSplineY: Float = 5.0

    public static let defaultIcon = SVGLimits()

    public var maxSVGBytes: Int
    public var maxOutputBytes: Int
    public var maxDepth: Int
    public var maxElements: Int
    public var maxShapes: Int
    public var maxLayers: Int
    public var maxAnimations: Int
    public var maxAttrsPerTag: Int
    public var maxPathBytes: Int
    public var maxPathCommands: Int
    public var maxPointsNumbers: Int
    public var maxKeyframes: Int
    public var maxDashEntries: Int
    public var minDashSum: Float
    public var maxTransformOps: Int
    public var minViewDim: Float
    public var maxViewDim: Float
    public var minDurSecs: Float
    public var maxClockSecs: Float
    public var maxRepeatCount: Float
    public var maxCoord: Float
    public var maxStrokeWidth: Float
    public var maxScale: Float
    public var maxSkewDeg: Float
    public var minSplineY: Float
    public var maxSplineY: Float

    public init(
        maxSVGBytes: Int = SVGLimits.maxSVGBytes,
        maxOutputBytes: Int = SVGLimits.maxOutputBytes,
        maxDepth: Int = SVGLimits.maxDepth,
        maxElements: Int = SVGLimits.maxElements,
        maxShapes: Int = SVGLimits.maxShapes,
        maxLayers: Int = SVGLimits.maxLayers,
        maxAnimations: Int = SVGLimits.maxAnimations,
        maxAttrsPerTag: Int = SVGLimits.maxAttrsPerTag,
        maxPathBytes: Int = SVGLimits.maxPathBytes,
        maxPathCommands: Int = SVGLimits.maxPathCommands,
        maxPointsNumbers: Int = SVGLimits.maxPointsNumbers,
        maxKeyframes: Int = SVGLimits.maxKeyframes,
        maxDashEntries: Int = SVGLimits.maxDashEntries,
        minDashSum: Float = SVGLimits.minDashSum,
        maxTransformOps: Int = SVGLimits.maxTransformOps,
        minViewDim: Float = SVGLimits.minViewDim,
        maxViewDim: Float = SVGLimits.maxViewDim,
        minDurSecs: Float = SVGLimits.minDurSecs,
        maxClockSecs: Float = SVGLimits.maxClockSecs,
        maxRepeatCount: Float = SVGLimits.maxRepeatCount,
        maxCoord: Float = SVGLimits.maxCoord,
        maxStrokeWidth: Float = SVGLimits.maxStrokeWidth,
        maxScale: Float = SVGLimits.maxScale,
        maxSkewDeg: Float = SVGLimits.maxSkewDeg,
        minSplineY: Float = SVGLimits.minSplineY,
        maxSplineY: Float = SVGLimits.maxSplineY
    ) {
        self.maxSVGBytes = maxSVGBytes
        self.maxOutputBytes = maxOutputBytes
        self.maxDepth = maxDepth
        self.maxElements = maxElements
        self.maxShapes = maxShapes
        self.maxLayers = maxLayers
        self.maxAnimations = maxAnimations
        self.maxAttrsPerTag = maxAttrsPerTag
        self.maxPathBytes = maxPathBytes
        self.maxPathCommands = maxPathCommands
        self.maxPointsNumbers = maxPointsNumbers
        self.maxKeyframes = maxKeyframes
        self.maxDashEntries = maxDashEntries
        self.minDashSum = minDashSum
        self.maxTransformOps = maxTransformOps
        self.minViewDim = minViewDim
        self.maxViewDim = maxViewDim
        self.minDurSecs = minDurSecs
        self.maxClockSecs = maxClockSecs
        self.maxRepeatCount = maxRepeatCount
        self.maxCoord = maxCoord
        self.maxStrokeWidth = maxStrokeWidth
        self.maxScale = maxScale
        self.maxSkewDeg = maxSkewDeg
        self.minSplineY = minSplineY
        self.maxSplineY = maxSplineY
    }
}

/// Canonical inner geometry of a restricted icon on a square canvas.
public struct SanitizedSVG: Equatable, Sendable {
    public let view: Float
    public let body: String
    public let animated: Bool
    public let isColor: Bool
}

/// Categories of restricted icon admission failures.
public enum SVGDiagnosticKind: Equatable, Hashable, Sendable {
    case empty
    case limitExceeded
    case malformedXML
    case disallowedProlog
    case disallowedElement
    case disallowedAttribute
    case disallowedReference
    case disallowedEntity
    case disallowedCSSProperty
    case invalidValue

    public static var malformedXml: Self { .malformedXML }
    public static var disallowedCssProperty: Self { .disallowedCSSProperty }
}

/// A rejected SVG may identify the offending element and attribute.
public struct SVGDiagnostic: Error, Equatable, Sendable, CustomStringConvertible {
    public let kind: SVGDiagnosticKind
    public let message: String
    public let element: String?
    public let attribute: String?
    public var description: String { message }

    public init(_ kind: SVGDiagnosticKind, _ message: String, element: String? = nil, attribute: String? = nil) {
        self.kind = kind
        self.message = message
        self.element = element
        self.attribute = attribute
    }
}

public typealias SvgLimits = SVGLimits
public typealias SanitizedSvg = SanitizedSVG
public typealias SvgDiagnosticKind = SVGDiagnosticKind
public typealias SvgDiagnostic = SVGDiagnostic
