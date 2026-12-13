#if os(Linux) && canImport(CRuneDesktopServices)
import CRuneDesktopServices
import Foundation
import Glibc

/// The portal owns one session for the whole shortcut set. The owner thread
/// serializes bind requests. GLib can report presses or a revoked session on
/// the listener thread while another request is waiting for consent.
final class WaylandShortcutBindings: @unchecked Sendable {
    private typealias Session = WaylandShortcutSession
    private typealias Event = Session.Event<String, Int, Int>
    private typealias Effect = Session.Effect<String, Int, Int>

    private let sink: ShortcutSink
    private let lock = NSLock()
    private var seq = Seq()
    private var state = Session.State<String, Int, Int>.initial

    init(sink: @escaping ShortcutSink) { self.sink = sink }

    private func advance(_ event: Event) -> [Effect] {
        lock.withLock { Session.step(seq: &seq, state: &state, event: event).array }
    }

    func signal(_ session: String, key: String?, phase: UInt8, token: String?) {
        let event: Event
        if let key {
            event = Int(phase) == RUNE_HOTKEY_PRESSED
                ? .activated(session: session, portalId: key, token: token)
                : .deactivated(session: session, portalId: key)
        } else {
            event = .sessionClosed(session: session)
        }
        for effect in advance(event) {
            switch effect {
            case let .activate(id, token): sink(id, .pressed, token)
            case let .deactivate(id): sink(id, .released, nil)
            default: break
            }
        }
    }

    func register(_ manager: UnsafeMutableRawPointer, _ items: [ShortcutRegistration]) -> [Result<Void, ShortcutError>] {
        let entries = items.map { item in
            Session.PortalShortcut(id: item.id, portalId: item.details.portalId(item.shortcut),
                description: item.details.portalDescription(item.shortcut),
                preferredTrigger: item.shortcut.portalTrigger)
        }
        return execute(manager, .register(items: entries, reply: 0))
    }

    func unregister(_ manager: UnsafeMutableRawPointer, id: ShortcutId) -> Result<Void, ShortcutError> {
        execute(manager, .unregister(id: id, reply: 0)).first ?? .failure(.notRunning)
    }

    func close(_ manager: UnsafeMutableRawPointer) {
        _ = execute(manager, .shutdown)
    }

    private func execute(_ manager: UnsafeMutableRawPointer, _ event: Event) -> [Result<Void, ShortcutError>] {
        var actions = advance(event)
        var replies: [Result<Void, ShortcutError>] = []
        var cursor = 0
        while cursor < actions.count {
            let effect = actions[cursor]
            cursor += 1
            switch effect {
            case .closeSession(let session):
                rune_portal_hotkeys_close_set(manager, session)
            case .bind(let attempt, let shortcuts):
                // Never hold the state lock or borrow a callback's data during the RPC.
                let result = bind(manager, items: shortcuts)
                actions += advance(.bindFinished(attempt: attempt, result: result))
            case .replyRegister(_, let results): replies += results
            case .replyUnregister(_, let result): replies.append(result)
            case .cancelBind, .activate, .deactivate: break
            }
        }
        return replies
    }

    private func bind(_ manager: UnsafeMutableRawPointer, items: [Session.PortalShortcut])
        -> Result<Session.BindOutcome<String>, ShortcutError> {
        var strings: [UnsafeMutablePointer<CChar>] = []
        defer { for string in strings { free(string) } }
        func copy(_ value: String) -> UnsafePointer<CChar>? {
            guard !value.utf8.contains(0), let bytes = strdup(value) else { return nil }
            strings.append(bytes)
            return UnsafePointer(bytes)
        }
        var records = items.map {
            RunePortalShortcutItem(key: copy($0.portalId), description: copy($0.description),
                                   preferred_trigger: copy($0.preferredTrigger), bound: 0)
        }
        var session: UnsafeMutablePointer<CChar>?
        let status = rune_portal_hotkeys_bind_set(manager, &records, items.count, &session)
        guard status == RUNE_HOTKEY_OK, let session else {
            return .failure(DesktopShortcutDriver.error(status, id: items.first?.id ?? 0,
                                                        accelerator: items.first?.preferredTrigger ?? ""))
        }
        defer { rune_portal_hotkeys_free(session) }
        let bound = records.indices.compactMap { records[$0].bound != 0 ? items[$0].portalId : nil }
        return .success(.init(session: String(cString: session), boundPortalIds: bound))
    }
}

func receivePortalShortcut(_ context: UnsafeMutableRawPointer?, _ session: UnsafePointer<CChar>?,
                           _ key: UnsafePointer<CChar>?, _ phase: UInt8, _ token: UnsafePointer<CChar>?) {
    guard let context, let session else { return }
    let receiver = Unmanaged<WaylandShortcutBindings>.fromOpaque(context).takeUnretainedValue()
    receiver.signal(String(cString: session), key: key.map { String(cString: $0) },
                    phase: phase, token: token.map { String(cString: $0) })
}
#endif
