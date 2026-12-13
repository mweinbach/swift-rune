#if !os(WASI)
import Foundation

/// A snapshot of host attachment state. An uninitialized Android page
/// participates in the window list without constructing a runtime.
struct MobileInspectionPage {
    let key: String
    let target: (any InspectionTarget)?
    let visible: Bool
    let inputDenied: Bool
    var frame: UInt64?
    var setScheme: ((ColorScheme) -> Void)?
}

/// Owns an opted-in local listener for just the attached lifetime of a
/// mobile view. The socket threads transfer bounded messages to the normal
/// inspector. Only the view thread enters application code.
final class MobileInspectionController {
    static var toolingEnabled: Bool {
        #if DEBUG || RUNE_TOOLING || RUNE_HOT
        true
        #else
        false
        #endif
    }

    private(set) var boundEndpoint: MobileInspectionEndpoint?
    private(set) var session: InspectionSession?
    private let wake: Waker
    private var endpoint: MobileInspectionEndpoint?
    private let deadline = InspectionWakeDeadline()
    private var pumping = false

    static func launch(explicit: String?, intent: String? = nil, wake: Waker,
                       environment: String? = ProcessInfo.processInfo.environment["RUNE_INSPECT_SOCKET"])
        -> MobileInspectionController? {
        do {
            guard let endpoint = try MobileInspectionEndpoint.resolve(devTooling: toolingEnabled, explicit: explicit,
                                                                       intentExtra: intent, environment: environment)
            else { return nil }
            return MobileInspectionController(endpoint: endpoint, wake: wake)
        } catch {
            log("mobile inspect socket refused: \(error)")
            return nil
        }
    }

    private static func log(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data("rune: \(message)\n".utf8))
    }

    private init(endpoint: MobileInspectionEndpoint, wake: Waker) {
        self.endpoint = endpoint
        self.wake = wake
        attach()
    }

    func attach() {
        guard let endpoint, session == nil else { return }
        do {
            let server = try InspectionServer(endpoint: endpoint, wake: wake)
            boundEndpoint = server.boundEndpoint
            session = InspectionSession(server: server, headless: false)
            Self.log("mobile inspect socket listening on \((boundEndpoint ?? endpoint).display)")
        } catch {
            Self.log("mobile inspect socket failed to bind: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func pump(_ pages: [MobileInspectionPage], at now: Double = RuneExecutionContext.hostUptime) -> Bool {
        guard let session, !pumping else { return false }
        pumping = true
        defer { pumping = false }
        session.updateMobilePages(pages, wake: wake)
        session.drain(at: now)
        session.poll(at: now)
        deadline.schedule(session.nextDeadline) { [wake] in wake.wake() }
        return session.open.contains { $0.shown && $0.redraw }
    }

    /// Mobile inspection steps a virtual clock synchronously on command.
    /// Live presentation does not add the wall interval again on that tick.
    func frameTime(key: String, proposed: Double, wall: Double = RuneExecutionContext.hostUptime,
                   scale: Double = 1) -> Double {
        guard let window = session?.window(key) else { return proposed }
        return window.nativeTime(proposed, at: wall, scale: scale)
    }

    func detach() {
        deadline.schedule(nil) {}
        let current = session
        session = nil
        boundEndpoint = nil
        current?.shutdown()
    }

    func shutdown() {
        endpoint = nil
        detach()
    }

    deinit { shutdown() }
}
#endif
