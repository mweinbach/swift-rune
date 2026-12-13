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

    /// Supported desktop and iOS surfaces keep the default at every refresh
    /// rate unless the app explicitly asks for a smaller swap chain.
    static func frameLatency(requested: UInt32?, honorsRequest: Bool, fallback: UInt32) -> UInt32 {
        guard honorsRequest, let requested else { return fallback }
        return min(max(requested, 1), 2)
    }

    static func drawableCount(frameLatency: UInt32?) -> Int {
        Int(Self.frameLatency(requested: frameLatency, honorsRequest: true, fallback: 2)) + 1
    }
}
