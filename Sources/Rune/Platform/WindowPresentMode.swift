/// Swap scheduling and telemetry for native window surfaces.
enum WindowPresentMode: Sendable, Equatable, CaseIterable {
    case autoVsync, autoNoVsync, fifo, fifoRelaxed, mailbox, immediate

    static var allowsNoVsync: Bool {
        #if os(macOS) || os(Windows) || os(Linux) || os(FreeBSD)
        true
        #else
        false
        #endif
    }

    static func select(_ offered: [Self], frameCallbackPaced: Bool,
                       vsync: Bool = true, allowNoVsync: Bool = Self.allowsNoVsync) -> Self {
        if !vsync && allowNoVsync { return .autoNoVsync }
        if frameCallbackPaced && offered.contains(.mailbox) { return .mailbox }
        return .autoVsync
    }

    var tracksFifoDrain: Bool { self == .fifo || self == .autoVsync }

    func pacing(moving: Bool) -> Pacing {
        if !moving { return .idle }
        return self == .autoNoVsync || self == .immediate ? .unpaced : .vsync
    }

    /// Explicit macOS latency chooses two or three drawables. Even at
    /// 60 Hz, keep the platform default when there was no request.
    static func frameLatency(requested: UInt32?, macOS: Bool, fallback: UInt32) -> UInt32 {
        guard macOS, let requested else { return fallback }
        return min(max(requested, 1), 2)
    }
}
