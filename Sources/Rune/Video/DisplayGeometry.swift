/// Maximum coded or presented side in pixels.
public let MAX_FRAME_DIMENSION: UInt32 = 16_384

public enum FrameError: Error, Equatable, CustomStringConvertible {
    case invalidCodedSize
    case oddBiplanarDimensions(format: SurfacePixelFormat, width: UInt32, height: UInt32)
    case planeLengthMismatch(plane: Int, expected: Int, actual: Int)
    case invalidCrop
    case invalidOrient
    case codedSizeMismatch
    case sourceMismatch
    case invalidSampleAspect(num: UInt32, den: UInt32)
    case handleInspectionFailed(String)

    /// Keep the NativeSurface API's original errors while exposing a single
    /// error domain for CPU and GPU frame builders.
    internal static func fromSource(_ error: any Error, format: SurfacePixelFormat) -> Self {
        switch error {
        case let frame as Self: frame
        case NativeSurfaceError.oddNv12Dimensions(let width, let height),
             NativeSurfaceError.oddP010Dimensions(let width, let height):
            .oddBiplanarDimensions(format: format, width: width, height: height)
        case NativeSurfaceError.wrongPlaneByteCount(let plane, let expected, let actual):
            .planeLengthMismatch(plane: plane, expected: expected, actual: actual)
        case NativeSurfaceError.zeroDimensions, NativeSurfaceError.dimensionsOutOfRange:
            .invalidCodedSize
        default: .handleInspectionFailed(String(describing: error))
        }
    }

    public var description: String {
        switch self {
        case .invalidCodedSize: "video frame dimensions must be within 1...\(MAX_FRAME_DIMENSION)"
        case .oddBiplanarDimensions(let format, let width, let height):
            "\(format) requires even coded dimensions, got \(width)x\(height)"
        case .planeLengthMismatch(let plane, let expected, let actual):
            "video plane \(plane) length \(actual) does not match expected \(expected)"
        case .invalidCrop: "display crop is empty or extends outside the coded frame"
        case .invalidOrient: "invalid video orientation matrix"
        case .codedSizeMismatch: "display geometry coded size does not match frame buffer size"
        case .sourceMismatch: "video frame format or dimensions do not match the source"
        case .invalidSampleAspect(let num, let den):
            "sample aspect ratio \(num):\(den) must have non-zero numerator and denominator"
        case .handleInspectionFailed(let message): message
        }
    }
}

/// Clean aperture in coded pixels before orientation and pixel aspect correction.
public struct CropRect: Sendable, Hashable {
    public let x, y, width, height: UInt32

    public init(x: UInt32 = 0, y: UInt32 = 0, width: UInt32, height: UInt32) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(codedSize: (UInt32, UInt32), left: UInt32, top: UInt32, right: UInt32, bottom: UInt32) throws {
        try DisplayGeometry.validate(codedSize)
        guard left < codedSize.0, right < codedSize.0 - left,
              top < codedSize.1, bottom < codedSize.1 - top else { throw FrameError.invalidCrop }
        self.init(x: left, y: top, width: codedSize.0 - left - right, height: codedSize.1 - top - bottom)
    }

    public static func full(_ size: (UInt32, UInt32)) -> Self {
        Self(width: size.0, height: size.1)
    }

    public var origin: (UInt32, UInt32) { (x, y) }
    public var size: (UInt32, UInt32) { (width, height) }

    public func isFull(_ codedSize: (UInt32, UInt32)) -> Bool { self == .full(codedSize) }

    public func validateWithin(_ codedSize: (UInt32, UInt32)) throws {
        guard x < codedSize.0, y < codedSize.1, width > 0, height > 0,
              width <= codedSize.0 - x, height <= codedSize.1 - y else { throw FrameError.invalidCrop }
    }

    public var pixelRect: SIMD4<Float> { SIMD4(Float(x), Float(y), Float(width), Float(height)) }
}

public struct SampleAspect: Sendable, Hashable, CustomStringConvertible {
    public let num, den: UInt32
    public static let square = Self(1, 1)!

    public init?(_ num: UInt32, _ den: UInt32) {
        guard num != 0, den != 0 else { return nil }
        let gcd = mediaGCD(num, den)
        self.num = num / gcd
        self.den = den / gcd
    }

    public init(num: UInt32, den: UInt32) throws {
        guard let ratio = Self(num, den) else { throw FrameError.invalidSampleAspect(num: num, den: den) }
        self = ratio
    }

    public var description: String { "\(num):\(den)" }
    public var isSquare: Bool { self == .square }
    public var doubleValue: Double { Double(num) / Double(den) }
    public var floatValue: Float { Float(doubleValue) }

    public func applyToSize(_ size: (UInt32, UInt32)) -> (UInt32, UInt32) {
        guard !isSquare else { return size }
        let product = UInt64(size.0) * UInt64(num)
        let rounded = (product + UInt64(den) / 2) / UInt64(den)
        return (UInt32(min(max(1, rounded), UInt64(MAX_FRAME_DIMENSION))), size.1)
    }
}

public enum Rotation: Int, CaseIterable, Sendable {
    case deg0 = 0, deg90 = 90, deg180 = 180, deg270 = 270

    public init?(degreesCW: Int) { self.init(rawValue: (degreesCW % 360 + 360) % 360) }
    public init?(degreesCCW: Int) { self.init(degreesCW: -(degreesCCW % 360)) }
    public var degreesCW: Int { rawValue }
    public var swapsAxes: Bool { self == .deg90 || self == .deg270 }

    public var orient: Orient {
        switch self {
        case .deg0: .up
        case .deg90: .rotate90CW
        case .deg180: .rotate180
        case .deg270: .rotate270CW
        }
    }

    public func withFlip(_ flip: Flip) -> Orient { orient.then(flip.orient) }
}

public enum Flip: Sendable, CaseIterable {
    case none, horizontal, vertical, both

    public var orient: Orient {
        switch self {
        case .none: .up
        case .horizontal: .flipH
        case .vertical: .flipV
        case .both: .rotate180
        }
    }
}

public extension Orient {
    static let rotate90CW = Self(m00: 0, m01: 1, m10: -1, m11: 0)
    static let rotate180 = Self(m00: -1, m01: 0, m10: 0, m11: -1)
    static let rotate270CW = Self(m00: 0, m01: -1, m10: 1, m11: 0)
    static let flipH = Self(m00: -1, m01: 0, m10: 0, m11: 1)
    static let flipV = Self(m00: 1, m01: 0, m10: 0, m11: -1)
    static let transpose = Self(m00: 0, m01: 1, m10: 1, m11: 0)
    static let transverse = Self(m00: 0, m01: -1, m10: -1, m11: 0)

    var isValid: Bool {
        (abs(m00) == 1 && abs(m11) == 1 && m01 == 0 && m10 == 0)
            || (abs(m01) == 1 && abs(m10) == 1 && m00 == 0 && m11 == 0)
    }

    var inverse: Self { Self(m00: m00, m01: m10, m10: m01, m11: m11) }

    func then(_ next: Self) -> Self {
        Self(m00: m00 * next.m00 + m01 * next.m10, m01: m00 * next.m01 + m01 * next.m11,
             m10: m10 * next.m00 + m11 * next.m10, m11: m10 * next.m01 + m11 * next.m11)
    }

    static func fromRotationFlip(_ rotation: Rotation, _ flip: Flip) -> Self {
        rotation.withFlip(flip)
    }

    static func fromExif(_ tag: UInt8) -> Self? {
        switch tag {
        case 1: .up
        case 2: .flipH
        case 3: .rotate180
        case 4: .flipV
        case 5: .transpose
        case 6: .rotate90CW
        case 7: .transverse
        case 8: .rotate270CW
        default: nil
        }
    }

    func decompose() -> (rotation: Rotation, flippedHorizontal: Bool) {
        for rotation in Rotation.allCases {
            if self == rotation.orient { return (rotation, false) }
            if self == rotation.withFlip(.horizontal) { return (rotation, true) }
        }
        return (.deg0, false)
    }
}

/// Normalize in coded space, then apply pixel aspect correction and finally orientation.
public struct DisplayGeometry: Sendable, Hashable {
    public let codedWidth, codedHeight: UInt32
    public let crop: CropRect
    public private(set) var sampleAspect: SampleAspect
    public private(set) var orient: Orient

    internal static func validate(_ size: (UInt32, UInt32)) throws {
        guard (1...MAX_FRAME_DIMENSION).contains(size.0),
              (1...MAX_FRAME_DIMENSION).contains(size.1) else { throw FrameError.invalidCodedSize }
    }

    public init(codedSize: (UInt32, UInt32), crop: CropRect? = nil, sampleAspect: SampleAspect = .square,
                orient: Orient = .up) throws {
        try Self.validate(codedSize)
        let (width, height) = codedSize
        let rect = crop ?? .full(codedSize)
        try rect.validateWithin(codedSize)
        guard orient.isValid else { throw FrameError.invalidOrient }
        self.codedWidth = width
        self.codedHeight = height
        self.crop = rect
        self.sampleAspect = sampleAspect
        self.orient = orient
    }

    public func withCrop(_ rect: CropRect) throws -> Self {
        try Self(codedSize: codedSize, crop: rect, sampleAspect: sampleAspect, orient: orient)
    }

    public func withCropInsets(left: UInt32, top: UInt32, right: UInt32, bottom: UInt32) throws -> Self {
        try withCrop(CropRect(codedSize: codedSize, left: left, top: top, right: right, bottom: bottom))
    }

    public func withSampleAspect(_ ratio: SampleAspect) -> Self {
        var result = self
        result.sampleAspect = ratio
        return result
    }

    public func withOrient(_ orient: Orient) throws -> Self {
        guard orient.isValid else { throw FrameError.invalidOrient }
        var result = self
        result.orient = orient
        return result
    }

    public func withRotation(_ rotation: Rotation, flip: Flip = .none) -> Self {
        var result = self
        result.orient = rotation.withFlip(flip)
        return result
    }

    public func withTransform(a: Double, b: Double, c: Double, d: Double) -> Self {
        var result = self
        result.orient = Orient.fromMatrix(a: a, b: b, c: c, d: d)
        return result
    }

    public func composeOrient(_ next: Orient) throws -> Self {
        guard next.isValid else { throw FrameError.invalidOrient }
        return try withOrient(orient.then(next))
    }

    public var rotation: Rotation { orient.decompose().rotation }
    public var isFlippedHorizontal: Bool { orient.decompose().flippedHorizontal }
    public var displayWidth: UInt32 { displaySize.0 }
    public var displayHeight: UInt32 { displaySize.1 }
    public var cropPixelRect: SIMD4<Float> { crop.pixelRect }
    public var codedSize: (UInt32, UInt32) { (codedWidth, codedHeight) }
    public var isCropped: Bool { !crop.isFull(codedSize) }
    public var unrotatedDisplaySize: (UInt32, UInt32) { sampleAspect.applyToSize((crop.width, crop.height)) }
    public var displaySize: (UInt32, UInt32) {
        let (w, h) = unrotatedDisplaySize
        return orient.upright(width: w, height: h)
    }

    /// Preserve the exact aspect ratio here even when display dimensions round to whole pixels.
    public var displayAspect: Double {
        let w = Double(crop.width) * Double(sampleAspect.num)
        let h = Double(crop.height) * Double(sampleAspect.den)
        return orient.swaps ? h / w : w / h
    }

    public var cropUVRect: SIMD4<Float> {
        let w = Float(codedWidth), h = Float(codedHeight)
        return crop.pixelRect / SIMD4(w, h, w, h)
    }
}
