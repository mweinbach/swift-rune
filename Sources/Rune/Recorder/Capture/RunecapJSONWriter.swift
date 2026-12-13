/// The same writer measures sections and emits bytes. No DOM is built. Array
/// traversal can stop at the caller's budget during the first sizing pass.
struct RunecapJSONWriter {
    private(set) var count = 0
    private(set) var bytes: [UInt8] = []
    private let emit: Bool
    private let limit: Int

    init(capacity: Int? = nil, limit: Int = .max) {
        emit = capacity != nil
        self.limit = limit
        if let capacity { bytes.reserveCapacity(capacity) }
    }

    mutating func raw(_ value: String) {
        count += value.utf8.count
        if emit { bytes.append(contentsOf: value.utf8) }
    }

    private mutating func byte(_ b: UInt8) {
        count += 1
        if emit { bytes.append(b) }
    }

    mutating func string(_ value: String) {
        byte(34)
        if value.utf8.allSatisfy({ $0 >= 32 && $0 != 34 && $0 != 92 }) {
            raw(value)
        } else {
            for b in value.utf8 {
                switch b {
                case 34, 92: byte(92); byte(b)
                case 8: raw("\\b")
                case 9: raw("\\t")
                case 10: raw("\\n")
                case 12: raw("\\f")
                case 13: raw("\\r")
                case 0..<32:
                    raw("\\u00")
                    byte(48 + (b >> 4))
                    let digit = b & 15
                    byte((digit < 10 ? 48 : 87) + digit)
                default: byte(b)
                }
            }
        }
        byte(34)
    }

    mutating func int<I: FixedWidthInteger>(_ n: I) {
        if emit { raw(String(n)); return }
        var m = n.magnitude
        if n < 0 { count += 1 }
        repeat {
            count += 1
            m /= 10
        } while m > 0
    }

    mutating func bool(_ value: Bool) { raw(value ? "true" : "false") }

    mutating func size(_ n: Int) { int(n) }

    mutating func double(_ value: Double) {
        guard value.isFinite else { raw("null"); return }
        let s = String(value)
        // serde_json uses decimal notation through exponent -5 and no
        // leading zero in smaller exponents. This keeps the digest stable.
        if let e = s.firstIndex(of: "e"), let exponent = Int(s[s.index(after: e)...]), exponent < 0 {
            if exponent == -5 {
                raw(value < 0 ? "-0.0000" : "0.0000")
                for b in s[..<e].utf8 where b != 45 && b != 46 { byte(b) }
            } else {
                raw(String(s[...e]))
                int(exponent)
            }
        } else {
            raw(s)
        }
    }

    mutating func float(_ n: Float) { double(Double(n)) }

    mutating func array<T>(_ values: [T], _ append: (inout Self, T) -> Void) {
        byte(91)
        for i in values.indices {
            if count > limit { return }
            if i != 0 { byte(44) }
            append(&self, values[i])
        }
        byte(93)
    }

    mutating func bits(_ value: Runecap.SemanticFlags.Bits) { int(value.rawValue) }
    mutating func reason(_ value: Runecap.TruncationReason) { string(value.rawValue) }

    mutating func viewport(_ v: SIMD2<Float>) {
        byte(91)
        float(v.x)
        byte(44)
        float(v.y)
        byte(93)
    }

    mutating func rect(_ r: SIMD4<Int32>) {
        byte(91)
        for i in 0..<4 {
            if i != 0 { byte(44) }
            int(r[i])
        }
        byte(93)
    }

    mutating func quantized(_ q: Runecap.Quantized, mask: UInt8 = 31) {
        byte(91)
        var first = true
        for i in 0..<5 where mask & (1 << i) != 0 {
            if !first { byte(44) }
            int(q[i])
            first = false
        }
        byte(93)
    }

    mutating func frameInterval(_ interval: Runecap.FrameInterval) {
        byte(91)
        int(interval.frameIndex)
        byte(44)
        float(interval.dtMS)
        byte(93)
    }

    mutating func timelineFrame(_ frame: Runecap.TimelineFrame) {
        byte(91)
        double(frame.relMS)
        byte(44)
        array(frame.deltas) { w, d in
            w.byte(91)
            w.int(d.id)
            w.byte(44)
            w.int(d.mask)
            w.raw(d.jump ? ",1," : ",0,")
            w.quantized(d.values, mask: d.mask)
            w.byte(93)
        }
        byte(93)
    }

    mutating func observedEvent(_ event: Runecap.ObservedEvent) {
        let (tag, a, b): (String, UInt32, UInt32) = switch event.kind {
        case .pointerButton(let pressed): ("ptr_btn", pressed ? 1 : 0, 0)
        case .pointerMove: ("ptr_move", 0, 0)
        case .wheel: ("wheel", 0, 0)
        case .touch: ("touch", 0, 0)
        case .gesture: ("gesture", 0, 0)
        case .focused(let value): ("focused", value ? 1 : 0, 0)
        case .occluded(let value): ("occluded", value ? 1 : 0, 0)
        case .resized(let width, let height): ("resized", width, height)
        case .scaleFactorChanged(let q): ("scale", q, 0)
        case .closeRequested: ("close_req", 0, 0)
        }
        byte(91)
        int(event.frameIndex)
        byte(44)
        string(tag)
        byte(44)
        int(a)
        byte(44)
        int(b)
        byte(93)
    }
}
