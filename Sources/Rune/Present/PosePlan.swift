/// The fast path changes only a single content range and at most two fixed
/// scrollbar quads. Prefix and suffix continue to use their static projection.
public let POSE_MAX_CHROME_QUADS = 2
public let POSE_CHROME_QUAD_BYTES = UInt64(MemoryLayout<RenderInstance>.stride)
public let POSE_MAX_ARMED_LAYERS = 1
public let POSE_MAX_RETAINED_INSTANCES = 65_536
public let POSE_PROJECTION_UNIFORM_BYTES: UInt64 = 16
public let POSE_MAX_CAPTURE_OVERSCAN_VP: Float = 8
public let POSE_MIN_CAPTURE_OVERSCAN_PT: Float = 1_024
public let POSE_AXIS_X: UInt8 = 1
public let POSE_AXIS_Y: UInt8 = 2

@inline(__always)
func presentInstanceEqual(_ lhs: RenderInstance, _ rhs: RenderInstance) -> Bool {
    withUnsafeBytes(of: lhs) { a in withUnsafeBytes(of: rhs) { b in a.elementsEqual(b) } }
}

/// One complete, device-pixel rect in the unposed prefix or suffix. Packed
/// float lanes must compare byte-for-byte, including signed zero and NaN bits.
public struct PoseChromeQuad: Equatable, Sendable {
    public var slot: UInt32
    public var instance: RenderInstance

    public init(slot: UInt32 = 0, instance: RenderInstance = .zero) {
        self.slot = slot
        self.instance = instance
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.slot == rhs.slot && presentInstanceEqual(lhs.instance, rhs.instance)
    }
}

/// Counts content projection writes separately from whole-instance chrome updates.
public struct PoseSubmit: Sendable, Equatable {
    public var wroteProjection: Bool
    public var chromeQuadsWritten: UInt32
    public var chromeBytesWritten: UInt64

    public init(wroteProjection: Bool = false, chromeQuadsWritten: UInt32 = 0, chromeBytesWritten: UInt64 = 0) {
        self.wroteProjection = wroteProjection
        self.chromeQuadsWritten = chromeQuadsWritten
        self.chromeBytesWritten = chromeBytesWritten
    }

    public static let projectionOnly = Self(wroteProjection: true)

    public static func withChromeQuads(wroteProjection: Bool, chromeQuadsWritten: UInt32) -> Self {
        Self(wroteProjection: wroteProjection, chromeQuadsWritten: chromeQuadsWritten,
             chromeBytesWritten: UInt64(chromeQuadsWritten) * POSE_CHROME_QUAD_BYTES)
    }
}

/// A prepared frame references the exact snapshot latched for submission.
/// The renderer must not query for a more recent frame while settling it.
public struct PosePlan: Sendable, Equatable {
    public var encodedFrameId: FrameId
    public var layerId: RetainedLayerId
    public var contentKey: LayerContentKey
    public var prefixEnd: UInt32
    public var retainedStart: UInt32
    public var retainedEnd: UInt32
    public var totalInstances: UInt32
    public var projection: SIMD4<Float>
    public var scissorPx: SIMD4<UInt32>
    public var chromeCount: UInt8
    public var chrome: [PoseChromeQuad]

    public init(encodedFrameId: FrameId, layerId: RetainedLayerId, contentKey: LayerContentKey,
                prefixEnd: UInt32, retainedStart: UInt32, retainedEnd: UInt32, totalInstances: UInt32,
                projection: SIMD4<Float>, scissorPx: SIMD4<UInt32>,
                chromeCount: UInt8? = nil, chrome: [PoseChromeQuad] = []) {
        self.encodedFrameId = encodedFrameId
        self.layerId = layerId
        self.contentKey = contentKey
        self.prefixEnd = prefixEnd
        self.retainedStart = retainedStart
        self.retainedEnd = retainedEnd
        self.totalInstances = totalInstances
        self.projection = projection
        self.scissorPx = scissorPx
        self.chromeCount = chromeCount ?? UInt8(clamping: chrome.count)
        self.chrome = chrome
    }

    public func chromeQuads() -> ArraySlice<PoseChromeQuad> {
        chrome.prefix(min(Int(chromeCount), POSE_MAX_CHROME_QUADS))
    }
}
