import Foundation

/// The UI still draws a clip while the decoder primes its swap chain. Promotion
/// takes effect only after DirectComposition has committed the matching visual.
enum WindowsVideoPromotion: Equatable {
    typealias Size = SIMD2<UInt32>
    typealias Point = SIMD2<Int32>

    case drawn
    case placing(Size)
    case layered(Size, Point)

    enum Effect: Equatable {
        case ask(Size?)
        case show(Point)
        case punch
    }

    var wantsPictures: Bool {
        if case .drawn = self { return false }
        return true
    }

    func needsFrame(showing: Bool) -> Bool {
        switch self {
        case .drawn: false
        case .placing: true
        case .layered: !showing
        }
    }

    mutating func step(still: Bool, ready: Bool, showing: Bool, size: Size, at: Point) -> Effect {
        guard still && ready else {
            self = .drawn
            return .ask(nil)
        }
        switch self {
        case .drawn:
            self = .placing(size)
            return .ask(size)
        case .placing(size):
            guard showing else { return .ask(size) }
            self = .layered(size, at)
            return .show(at)
        case .layered(size, at) where showing:
            return .punch
        default:
            self = .drawn
            return .ask(nil)
        }
    }
}

/// Alpha is immutable on a DXGI swap chain. Queue the switch for the next
/// acquire and avoid rebuilding the chain between short, successive clips.
struct WindowsVideoLayerAlpha {
    enum Opaque: Equatable {
        case idle, at(Double), owed
    }

    private(set) var pending: Bool?
    private(set) var refused = false
    private var unusedSince: Double?
    private var hold = false
    private var opaque = Opaque.idle
    static let opaqueAfter = 2.0

    var needsFrame: Bool { pending != nil || opaque == .owed }
    var opaqueDeadline: Double? {
        if case .at(let time) = opaque { return time }
        return nil
    }

    @discardableResult
    mutating func opaqueDue(at time: Double) -> Bool {
        guard let deadline = opaqueDeadline, time >= deadline else { return false }
        opaque = .owed
        return true
    }

    mutating func release() { opaque = .idle }

    mutating func holdPremultiplied(_ on: Bool) {
        hold = on
        if on {
            refused = false
            unusedSince = nil
            if pending == false { pending = nil }
            opaque = .idle
        }
    }

    mutating func takeAlpha() -> Bool? {
        defer { pending = nil }
        return pending
    }

    mutating func failed(premultiplied: Bool) {
        if premultiplied {
            hold = false
            refused = true
        } else {
            unusedSince = nil
        }
    }

    /// Pass a monotonic timestamp only for frames drawn on a committed visual.
    @discardableResult
    mutating func finishFrame(wanted: Bool, premultiplied: Bool, fixedAlpha: Bool, handed: Double?) -> Bool {
        opaque = .idle
        if fixedAlpha {
            pending = nil
            unusedSince = nil
            return false
        }
        if let now = handed {
            if wanted || hold {
                unusedSince = nil
                if !premultiplied && !refused { pending = true }
            } else {
                let since = unusedSince ?? now
                unusedSince = since
                if premultiplied {
                    if now - since >= Self.opaqueAfter {
                        pending = false
                    } else {
                        opaque = .at(since + Self.opaqueAfter)
                    }
                }
            }
        }
        return pending != nil
    }
}
