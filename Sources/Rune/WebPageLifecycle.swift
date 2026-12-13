import Foundation

extension WebMath {
    /// navigator.onLine is the fallback signal on browsers without NetworkInformation.
    public static func networkStatus(online: Bool = true, connection: String? = nil,
                                     saveData: Bool = false) -> NetworkStatus {
        guard online else { return .offline }
        let kind: NetworkKind
        switch connection?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "wifi": kind = .wifi
        case "cellular": kind = .cellular
        case "ethernet": kind = .wired
        case "none": return .offline
        case "bluetooth", "wimax", "other": kind = .other
        default: kind = .unknown
        }
        return NetworkStatus(online: true, expensive: kind == .cellular, constrained: saveData, kind: kind)
    }
}

/// One synchronous save per navigation. Only a back-forward cache restoration
/// re-arms the page. A browser prompt by itself may be cancelled and never flushes.
internal final class WebPageLifecycle {
    private(set) var flushed = false
    private(set) var disposed = false

    @discardableResult
    func flush(_ save: () -> Void) -> Bool {
        guard !disposed, !flushed else { return false }
        flushed = true
        save()
        return true
    }

    func show(persisted: Bool) {
        if !disposed && persisted { flushed = false }
    }

    func dispose() {
        disposed = true
        flushed = true
    }
}

internal struct WebPanicInfo: Encodable {
    let message: String
    let phase: String

    init(_ report: PanicReport) {
        message = report.message
        phase = report.phase.rawValue
    }
}

/// In-canvas clients share the owning canvas's page listeners and WASI buffer.
internal struct WebPageEffects: Encodable {
    var history: [HistoryRequest] = []
    var confirmLeave = false
    var panic: WebPanicInfo?
    var panicked = false

    mutating func include(_ child: Self) {
        history.append(contentsOf: child.history)
        confirmLeave = confirmLeave || child.confirmLeave
        if panic == nil { panic = child.panic }
        panicked = panicked || child.panicked
    }
}
