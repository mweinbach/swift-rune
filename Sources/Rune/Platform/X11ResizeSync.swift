/// The EWMH `6.2 counter is signed. Xlib stores each 32-bit half in a
/// native long, which can sign-extend either half on 64-bit Linux.
struct X11SyncCounterValue: Equatable, Hashable, Sendable {
    let hi: Int32
    let lo: UInt32

    init(hi: Int32, lo: UInt32) {
        self.hi = hi
        self.lo = lo
    }
    init(_ value: Int64) {
        self.init(hi: Int32(truncatingIfNeeded: value >> 32), lo: UInt32(truncatingIfNeeded: value))
    }

    var value: Int64 { Int64(hi) << 32 | Int64(lo) }
    var isZero: Bool { hi == 0 && lo == 0 }
}

struct X11SyncRequest: Equatable, Sendable {
    let timestamp: UInt32
    let counter: X11SyncCounterValue

    init?(messageType: UInt32, wmProtocols: UInt32, format: Int32, syncRequest: UInt32,
          data: (Int64, Int64, Int64, Int64, Int64)) {
        guard messageType == wmProtocols, format == 32, UInt32(truncatingIfNeeded: data.0) == syncRequest
        else { return nil }
        timestamp = UInt32(truncatingIfNeeded: data.1)
        counter = X11SyncCounterValue(hi: Int32(truncatingIfNeeded: data.3), lo: UInt32(truncatingIfNeeded: data.2))
        guard !counter.isZero else { return nil }
    }
}

/// One state machine per native window. EWMH pairs each request with its
/// following ConfigureNotify. Coalesced messages replace earlier values,
/// including lower numbers after a window manager restart.
enum X11ResizeSync: Equatable, Sendable {
    case idle
    case pending(X11SyncCounterValue, waitedTurn: Bool)
    case ready(X11SyncCounterValue)

    enum Event {
        case request(X11SyncCounterValue)
        case configureNotify
        case presented
        case turnFinished
    }

    /// Returns a counter to acknowledge. If the WM never sends a configure,
    /// grant it one more turn, then release it even for an occluded window.
    mutating func step(_ event: Event) -> X11SyncCounterValue? {
        switch (self, event) {
        case (_, .request(let value)):
            if !value.isZero { self = .pending(value, waitedTurn: false) }
        case (.pending(let value, _), .configureNotify):
            self = .ready(value)
        case (.ready(let value), .presented), (.ready(let value), .turnFinished),
             (.pending(let value, true), .turnFinished):
            self = .idle
            return value
        case (.pending(let value, false), .turnFinished):
            self = .pending(value, waitedTurn: true)
        default: break
        }
        return nil
    }
}
