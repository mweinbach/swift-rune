/// The origin used by an outside-press catcher's click-through rectangles.
/// Edge bands always use the catcher's frame.
public enum OutsideHoleFrame: Sendable, Hashable {
    case catcher, overlay
}

/// Geometry of a layer role, in compositor logical coordinates. A fresh
/// configure overrides the requested size for as long as that axis keeps
/// the same size request. Stretched axes always use the starting margin.
public struct OverlayFrameLayout: Sendable, Hashable {
    public private(set) var anchor = LayerShellPlacement.Anchor.all
    public private(set) var margins = LayerShellPlacement.Margins.zero
    public private(set) var requestedSize = SIMD2<UInt32>.zero
    public private(set) var configuredSize = SIMD2<UInt32>.zero

    public init() {}

    public mutating func recordPlace(_ geometry: LayerShellPlacement.Geometry) {
        if requestedSize.x != geometry.width { configuredSize.x = 0 }
        if requestedSize.y != geometry.height { configuredSize.y = 0 }
        requestedSize = SIMD2(geometry.width, geometry.height)
        anchor = geometry.anchor
        margins = geometry.margins
    }

    public mutating func recordConfigure(width: UInt32, height: UInt32) {
        configuredSize = SIMD2(width, height)
    }

    public var effectiveSize: SIMD2<UInt32> {
        SIMD2(configuredSize.x == 0 ? requestedSize.x : configuredSize.x,
              configuredSize.y == 0 ? requestedSize.y : configuredSize.y)
    }

    public func originInCatcher(_ size: (UInt32, UInt32)) -> SIMD2<Double> {
        func axis(_ start: Bool, _ end: Bool, _ first: Int32, _ last: Int32,
                  _ length: UInt32, _ available: UInt32) -> Double {
            if start { return Double(first) }
            let space = Double(available) - Double(length)
            return end ? space - Double(last) : space / 2
        }
        let logical = effectiveSize
        return SIMD2(axis(anchor.left, anchor.right, margins.left, margins.right, logical.x, size.0),
                     axis(anchor.top, anchor.bottom, margins.top, margins.bottom, logical.y, size.1))
    }
}

/// A reserving layer has a different layout box from its catcher. The
/// compositor does not expose their relative offset in that case.
public struct CatcherHoleContext: Sendable, Hashable {
    public var frame: OutsideHoleFrame
    public var layout: OverlayFrameLayout
    public var overlayExclusiveZone: Int32
    public var overlayOutput: UInt32?

    public init(frame: OutsideHoleFrame = .catcher, layout: OverlayFrameLayout = .init(),
                overlayExclusiveZone: Int32 = 0, overlayOutput: UInt32? = nil) {
        self.frame = frame
        self.layout = layout
        self.overlayExclusiveZone = overlayExclusiveZone
        self.overlayOutput = overlayOutput
    }

    public func originFor(targetOutput: UInt32, catcherSize: (UInt32, UInt32)) -> SIMD2<Double>? {
        guard overlayOutput == targetOutput else { return nil }
        guard frame == .overlay else { return .zero }
        return overlayExclusiveZone > 0 ? nil : layout.originInCatcher(catcherSize)
    }

    public func takeReserveWarning(_ warned: inout Bool, holes: [[Float]]) -> Bool {
        guard !warned, frame == .overlay, overlayExclusiveZone > 0, !holes.isEmpty else { return false }
        warned = true
        return true
    }
}

extension LayerShellOutside {
    public struct AreaRef: Sendable, Equatable {
        public var holes: [[Float]]
        public var bands: SIMD4<Float>
        public var holeOrigin: SIMD2<Double>

        public init(holes: [[Float]] = [], bands: SIMD4<Float> = .zero, holeOrigin: SIMD2<Double> = .zero) {
            self.holes = holes
            self.bands = bands
            self.holeOrigin = holeOrigin
        }
    }

    public static func catcherExclusiveZone(_ zone: Int32) -> Int32 { zone < 0 ? -1 : 0 }

    public static func catcherLayer(_ owner: WaylandLayer, override: WaylandLayer?) -> WaylandLayer {
        override ?? owner
    }

    public static func targetOutputs(allOutputs: Bool, overlayOutput: UInt32?,
                                     connectedOutputs: [UInt32]) -> [UInt32] {
        if !allOutputs { return overlayOutput.map { [$0] } ?? [] }
        return Set(connectedOutputs).sorted()
    }

    public static func areaForCatcher(_ area: OutsideArea, context: CatcherHoleContext,
                                      targetOutput: UInt32, catcherSize: (UInt32, UInt32)) -> AreaRef {
        guard let origin = context.originFor(targetOutput: targetOutput, catcherSize: catcherSize) else {
            return AreaRef(bands: area.bands)
        }
        return AreaRef(holes: area.holes, bands: area.bands, holeOrigin: origin)
    }

    public static func growBands(_ bands: SIMD4<Float>, bounds: (UInt32, UInt32)) -> [IRect?] {
        guard bounds.0 != 0 && bounds.1 != 0 else { return Array(repeating: nil, count: 4) }
        let width = Int32(clamping: bounds.0), height = Int32(clamping: bounds.1)
        func band(_ value: Float, limit: Int32) -> Int32? {
            guard value.isFinite && value > 0 else { return nil }
            return Int32(min(Double(value).rounded(.up), Double(limit)))
        }
        return [
            band(bands.x, limit: height).map { [0, 0, width, $0] },
            band(bands.y, limit: width).map { [width - $0, 0, $0, height] },
            band(bands.z, limit: height).map { [0, height - $0, width, $0] },
            band(bands.w, limit: width).map { [0, 0, $0, height] },
        ]
    }

    public static func normalizeArea(bounds: (UInt32, UInt32), area: AreaRef) -> [IRect] {
        var result = growBands(area.bands, bounds: bounds).compactMap { $0 }
        result.reserveCapacity(result.count + area.holes.count)
        for hole in area.holes {
            if let rect = growHoleAt(hole, origin: area.holeOrigin, bounds: bounds) { result.append(rect) }
        }
        return result
    }
}

extension ConfiguredOverlay {
    /// Catch presses across connected displays. Holes remain local to the
    /// overlay's output, while bands apply on each display.
    public func outsideAllOutputs(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.options.outsideAllOutputs = enabled
        return copy
    }

    /// Pin the catcher to a layer, or pass nil to follow the overlay.
    public func outsideLayer(_ layer: WaylandLayer?) -> Self {
        var copy = self
        copy.options.outsideLayer = layer
        return copy
    }

    public func outsideHoleFrame(_ frame: OutsideHoleFrame) -> Self {
        var copy = self
        copy.options.outsideHoleFrame = frame
        return copy
    }
}

extension OverlaySpec {
    public func outside(_ namespace: String, onPress: @escaping (inout State, PointerButton, inout Tx) -> Void)
        -> ConfiguredOverlay<State> {
        configured(options).outside(namespace, onPress: onPress)
    }

    public func outsideAllOutputs(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.options.outsideAllOutputs = enabled
        return copy
    }

    public func outsideLayer(_ layer: WaylandLayer?) -> Self {
        var copy = self
        copy.options.outsideLayer = layer
        return copy
    }

    public func outsideHoleFrame(_ frame: OutsideHoleFrame) -> Self {
        var copy = self
        copy.options.outsideHoleFrame = frame
        return copy
    }
}
