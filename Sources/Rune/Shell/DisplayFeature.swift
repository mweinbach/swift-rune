import Foundation

/// Desktop preview variable for foldable windows. Entries are separated by
/// semicolons, e.g. `fold,vertical,half-opened,400,0,0,800`.
public let DISPLAY_FEATURES_ENV = "RUNE_DISPLAY_FEATURES"

public enum DisplayFeatureKind: String, Sendable, Hashable, Codable { case fold, hinge }
public enum DisplayFeatureOrientation: String, Sendable, Hashable, Codable { case vertical, horizontal }
public enum DisplayFeatureState: String, Sendable, Hashable, Codable { case flat, halfOpened }
public enum DisplayFeatureOcclusion: String, Sendable, Hashable, Codable { case none, full }

/// A physical crease or hinge crossing a window. Bounds are x, y, width and
/// height in logical window points. A crease can have zero width or height.
public struct DisplayFeature: Sendable, Hashable, Codable {
    public var bounds: SIMD4<Float>
    public var kind: DisplayFeatureKind
    public var orientation: DisplayFeatureOrientation
    public var state: DisplayFeatureState
    public var occlusion: DisplayFeatureOcclusion
    public var separating: Bool

    public init(
        bounds: SIMD4<Float>, kind: DisplayFeatureKind, orientation: DisplayFeatureOrientation,
        state: DisplayFeatureState
    ) {
        let bounds = Self.clean(bounds)
        self.bounds = bounds
        self.kind = kind
        self.orientation = orientation
        self.state = state
        occlusion = bounds.z == 0 || bounds.w == 0 ? .none : .full
        separating = kind == .hinge || state == .halfOpened
    }

    public static func fold(
        _ bounds: SIMD4<Float>, orientation: DisplayFeatureOrientation, state: DisplayFeatureState
    ) -> Self {
        Self(bounds: bounds, kind: .fold, orientation: orientation, state: state)
    }

    public static func hinge(
        _ bounds: SIMD4<Float>, orientation: DisplayFeatureOrientation, state: DisplayFeatureState
    ) -> Self {
        Self(bounds: bounds, kind: .hinge, orientation: orientation, state: state)
    }

    public static func fromEdges(
        left: Float, top: Float, right: Float, bottom: Float,
        kind: DisplayFeatureKind, state: DisplayFeatureState
    ) -> Self {
        let edges = clean([left, top, right, bottom])
        let width = max(0, edges.z - edges.x), height = max(0, edges.w - edges.y)
        return Self(bounds: [edges.x, edges.y, width, height], kind: kind,
                    orientation: width > height ? .horizontal : .vertical, state: state)
    }

    public func withOcclusion(_ value: DisplayFeatureOcclusion) -> Self {
        var copy = self
        copy.occlusion = value
        return copy
    }

    public func withSeparating(_ value: Bool) -> Self {
        var copy = self
        copy.separating = value
        return copy
    }

    private static func clean(_ value: SIMD4<Float>) -> SIMD4<Float> {
        var result = value
        for index in 0..<4 where !value[index].isFinite || value[index] <= 0 { result[index] = 0 }
        return result
    }

    public func sanitized() -> Self {
        var copy = self
        copy.bounds = Self.clean(bounds)
        return copy
    }

    public var right: Float { bounds.x + bounds.z }
    public var bottom: Float { bounds.y + bounds.w }
    public var isOccluding: Bool { occlusion == .full }
    public var isSeparating: Bool { separating }
    public var isFlat: Bool { state == .flat }
    public var isHalfOpened: Bool { state == .halfOpened }
    public var isVertical: Bool { orientation == .vertical }
    public var isHorizontal: Bool { orientation == .horizontal }
    public var isBook: Bool { isVertical && isHalfOpened }
    public var isTabletop: Bool { isHorizontal && isHalfOpened }

    /// Parse preview entries independently. A malformed entry never
    /// discards a well-formed neighboring fold.
    public static func parseEnv(_ specification: String) -> [Self] {
        specification.split(separator: ";").compactMap { raw in
            let fields = raw.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard fields.count == 7, let kind = DisplayFeatureKind(rawValue: fields[0].lowercased()) else { return nil }
            let orientation: DisplayFeatureOrientation
            switch fields[1].lowercased() {
            case "vertical", "v": orientation = .vertical
            case "horizontal", "h": orientation = .horizontal
            default: return nil
            }
            let state: DisplayFeatureState
            switch fields[2].lowercased() {
            case "flat": state = .flat
            case "half-opened", "half_opened", "halfopened": state = .halfOpened
            default: return nil
            }
            var bounds = SIMD4<Float>.zero
            for i in 0..<4 {
                guard let value = Float(fields[i + 3]), value.isFinite, value >= 0 else { return nil }
                bounds[i] = value
            }
            return Self(bounds: bounds, kind: kind, orientation: orientation, state: state)
        }
    }

    internal static let preview: [Self] = {
        #if os(macOS) || os(Linux) || os(FreeBSD) || os(Windows)
        ProcessInfo.processInfo.environment[DISPLAY_FEATURES_ENV].map(Self.parseEnv) ?? []
        #else
        []
        #endif
    }()
}

extension Cx {
    public func displayFeatures() -> [DisplayFeature] { envState.displayFeatures ?? DisplayFeature.preview }
}

extension Runtime {
    public func displayFeatures() -> [DisplayFeature] { cxSettings.displayFeatures ?? DisplayFeature.preview }

    /// Supply an empty collection to explicitly clear desktop preview features.
    /// A changed list invalidates view and environment-sensitive memo entries.
    @discardableResult
    public func setDisplayFeatures(_ features: some Sequence<DisplayFeature>) -> Bool {
        let clean = features.map { $0.sanitized() }
        guard clean != displayFeatures() else { return false }
        cxSettings.displayFeatures = clean.isEmpty && DisplayFeature.preview.isEmpty ? nil : clean
        cxSettings.languagesGen &+= 1
        markNeedsCommit()
        return true
    }
}
