// crates/rune/src/platform/ios/hover.rs
import RuneMotion

/// Optional Pencil channels sent with UIKit hover events. Azimuth by
/// itself is also reported by some mouse devices and cannot identify a pen.
public struct IOSHoverTelemetry: Equatable, Sendable {
    public var id: UInt64
    public var zOffset: Double?
    public var altitude: Double?
    public var azimuth: Double?
    public var roll: Double?

    public init(id: UInt64 = 0, zOffset: Double? = nil, altitude: Double? = nil,
                azimuth: Double? = nil, roll: Double? = nil) {
        self.id = id
        self.zOffset = zOffset
        self.altitude = altitude
        self.azimuth = azimuth
        self.roll = roll
    }

    var sample: PointerTelemetry {
        let pen = (zOffset.map { $0.isFinite && $0 > 0 } ?? false)
            || (altitude.map { $0.isFinite && $0 > 0 } ?? false)
            || (roll.map { $0.isFinite && $0 != 0 } ?? false)
        guard pen else { return PointerTelemetry(id: id) }
        var metrics = PointerMetrics()
        if let altitude, let azimuth, altitude.isFinite, azimuth.isFinite {
            let tilt = PointerMetrics.tilt(altitude: Float(altitude), azimuth: Float(azimuth))
            metrics = metrics.withTilt(tilt.x, tilt.y)
        }
        if let roll, roll.isFinite { metrics = metrics.withTwist(Float(roll) * 180 / .pi) }
        return .pen(id, metrics)
    }
}

struct PointerTarget: Equatable, Sendable {
    var cursor: Cursor = .default
    var targetID: UInt64 = 0
    /// Top-left and size in logical window points.
    var rect: SIMD4<Float>?
    var cornerRadius: Float = 0
    var beamLength: Float?

    func differs(from previous: Self) -> Bool {
        if cursor != previous.cursor || targetID != previous.targetID { return true }
        switch (rect, previous.rect) {
        case let (.some(a), .some(b)):
            if (0..<4).contains(where: { abs(a[$0] - b[$0]) > 0.5 }) { return true }
        case (nil, nil): break
        default: return true
        }
        if abs(cornerRadius - previous.cornerRadius) > 0.25 { return true }
        if cursor == .text {
            switch (beamLength, previous.beamLength) {
            case let (.some(a), .some(b)): return abs(a - b) > 0.5
            case (nil, nil): break
            default: return true
            }
        }
        return false
    }

    enum Style: Equatable {
        case system
        case beam(Float)
        case rounded(SIMD4<Float>, Float)
        case hidden
    }

    func style(at p: Vec2) -> Style {
        switch cursor {
        case .text:
            if let beamLength, beamLength.isFinite && beamLength > 0 {
                return .beam(min(44, max(12, beamLength)))
            }
            return .beam(20)
        case .pointer:
            if let r = rect, r.x.isFinite && r.y.isFinite && r.z.isFinite && r.w.isFinite,
               r.z >= 1 && r.w >= 1 {
                let radius = cornerRadius.isFinite ? min(min(r.z, r.w) / 2, max(0, cornerRadius)) : 0
                return .rounded(r, radius)
            }
            return .rounded([(p.x.isFinite ? p.x : 0) - 12, (p.y.isFinite ? p.y : 0) - 12, 24, 24], 8)
        case .hidden: return .hidden
        default: return .system
        }
    }

    static func scaled(_ r: SIMD4<Float>, radius: Float, zoom: Float) -> (SIMD4<Float>, Float)? {
        guard zoom.isFinite, zoom > 0 else { return nil }
        let scaled = r * zoom
        guard scaled.x.isFinite, scaled.y.isFinite, scaled.z.isFinite, scaled.w.isFinite,
              scaled.z > 0, scaled.w > 0 else { return nil }
        let raw = radius.isFinite && radius > 0 ? radius * zoom : 0
        return (scaled, min(raw, min(scaled.z, scaled.w) * 0.5))
    }
}

/// UIKit may request the region for B before it asks for the style of A.
/// Store the exact target used for each outstanding response.
struct IOSPointerRegions {
    struct Entry {
        var id: UInt64
        var target: PointerTarget
        var location: Vec2
    }

    static let capacity = 16
    private var entries: [Entry] = []
    private var nextID: UInt64 = 1
    private var writeIndex = 0
    private static let prefix = "rune:ptr:"

    mutating func record(_ target: PointerTarget, at location: Vec2) -> String {
        let entry = Entry(id: nextID, target: target, location: location)
        nextID &+= 1
        if nextID == 0 { nextID = 1 }
        if entries.count < Self.capacity { entries.append(entry) }
        else { entries[writeIndex] = entry }
        writeIndex = (writeIndex + 1) % Self.capacity
        return Self.prefix + String(entry.id)
    }

    func lookup(_ identifier: String) -> Entry? {
        guard identifier.hasPrefix(Self.prefix),
              let id = UInt64(identifier.dropFirst(Self.prefix.count)), id != 0 else { return nil }
        return entries.first { $0.id == id }
    }
}

extension PointerTarget {
    func region(at point: Vec2) -> SIMD4<Float>? {
        switch style(at: point) {
        case .system: return nil
        case .rounded(let rect, _): return rect
        case .beam, .hidden:
            var rounded = self
            rounded.cursor = .pointer
            return rounded.region(at: point)
        }
    }
}

#if canImport(UIKit) && os(iOS)
import UIKit

/// The interaction retains its delegate weakly. RuneIOSView owns this
/// adapter, and each lookup holds the owning view only for the query.
@MainActor
final class IOSPointerDelegate: NSObject, UIPointerInteractionDelegate {
    private var regions = IOSPointerRegions()
    private var lastTarget = PointerTarget()
    private var query: ((Vec2?) -> PointerTarget?)?
    private weak var interaction: UIPointerInteraction?

    func attach<State>(to view: RuneIOSView<State>) {
        query = { [weak view] location in
            guard let view, view.lifetime.isWakeAlive, view.window != nil else { return nil }
            return view.readHost {
                if let location {
                    guard let p = view.runtime.mapWindowPoint(location) else { return nil }
                    return view.runtime.pointerTarget(at: p)
                }
                return view.runtime.currentPointerTarget()
            }
        }
        let pointer = UIPointerInteraction(delegate: self)
        view.addInteraction(pointer)
        interaction = pointer
    }

    func refresh() {
        guard let next = query?(nil), next.differs(from: lastTarget) else { return }
        lastTarget = next
        interaction?.invalidate()
    }

    private func rect(_ r: SIMD4<Float>) -> CGRect {
        CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.z), height: CGFloat(r.w))
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest,
                            defaultRegion: UIPointerRegion) -> UIPointerRegion? {
        let location = Vec2(Float(request.location.x), Float(request.location.y))
        let target = query?(location) ?? PointerTarget()
        lastTarget = target
        guard let box = target.region(at: location) else { return nil }
        return UIPointerRegion(rect: rect(box), identifier: regions.record(target, at: location) as NSString)
    }

    func pointerInteraction(_ interaction: UIPointerInteraction,
                            styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard let id = region.identifier as? String, let entry = regions.lookup(id) else { return nil }
        switch entry.target.style(at: entry.location) {
        case .system: return nil
        case .hidden: return .hidden()
        case .beam(let length):
            return UIPointerStyle(shape: .beam(withPreferredLength: CGFloat(length), axis: .vertical))
        case .rounded(let box, let radius):
            return UIPointerStyle(shape: .roundedRect(rect(box), radius: CGFloat(radius)))
        }
    }
}
#endif
