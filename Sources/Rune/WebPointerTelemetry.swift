import Foundation
import RuneMotion

extension WebMath {
    /// Decode the ten W3C pointer lanes shared with Rune's browser host.
    /// JSON null represents a missing or non-finite value in the WASI bridge.
    static func decodeWebPointerTelemetry(_ raw: [Double?], zoom: Float) -> PointerTelemetry? {
        guard raw.count == 10, let code = raw[0], code.isFinite else { return nil }
        let kind: PointerKind
        switch code.rounded(.towardZero) {
        case 1: kind = .touch
        case 2: kind = .pen
        default: kind = .mouse
        }
        func unsigned<T: FixedWidthInteger & UnsignedInteger>(_ value: Double?) -> T {
            guard let value, value.isFinite, value > 0 else { return 0 }
            return value >= Double(T.max) ? .max : T(value.rounded(.towardZero))
        }
        let id: UInt64 = unsigned(raw[1])
        guard kind != .mouse else { return .init(id: id) }
        let flags: UInt32 = unsigned(raw[9])
        var metrics = PointerMetrics(
            pressure: raw[2].map(Float.init),
            tiltX: kind == .pen ? Float(raw[3] ?? 0) : 0,
            tiltY: kind == .pen ? Float(raw[4] ?? 0) : 0,
            twist: kind == .pen ? Float(raw[5] ?? 0) : 0,
            tangentialPressure: kind == .pen ? raw[8].map(Float.init) : nil,
            eraser: flags & 1 != 0,
            barrel: kind == .pen && flags & 2 != 0
        )
        if let width = raw[6], let height = raw[7], width > 0, height > 0 {
            metrics = metrics.withContactSize(Float(width), Float(height)).dividingContactSize(by: zoom)
        }
        return .init(kind: kind, id: id, metrics: kind == .pen || !metrics.isEmpty ? metrics : nil)
    }
}
