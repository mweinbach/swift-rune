#if os(Linux)
import CRuneNotify
import Dispatch
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Talks to the session's freedesktop notification service (or XDG Notification portal inside
/// Flatpak) and receives its action signals.
final class NativeLinuxNotifications: NotificationBackend, @unchecked Sendable {
    static let shared = NativeLinuxNotifications()
    private init() {}

    private typealias ServerID = LinuxNotificationServerID
    private typealias ClickHandler = @Sendable (NotificationClick) -> Void

    // Only snapshots and callbacks cross thread boundaries. No D-Bus work
    // runs under this lock or on an application's event thread.
    private struct Control: Sendable {
        var started = false
        var permission: NotificationPermission?
        var waiters: [NotificationPermissionHandler] = []
        var permissionHandler: NotificationPermissionHandler?
        var identity: NotificationIdentity?
        var handler: ClickHandler?
        var lastActionToken: String?
    }
    private let control = NotifyLock(initialState: Control())

    private struct Session {
        var client: OpaquePointer?
        var fdo = LinuxFdoShown()
        var portalShown = LinuxPortalShown()
        var portalPendingTokens: [String: String] = [:]
        var backoffSeconds = 2
    }

    /// All session data, including the native client's lifetime, belongs to
    /// this serial worker. GDBus signals enqueue copies of their arguments.
    private var session = Session()
    private let worker = DispatchQueue(label: "dev.rune.notifications.bus", qos: .utility)
    private let deliveryQueue = DispatchQueue(label: "dev.rune.notifications.actions")

    var isAvailable: Bool {
        prepare()
        return control.withLock { $0.permission == .allowed }
    }

    var isAppFocused: Bool { rune_notify_linux_app_focused() != 0 }

    func prepare() {
        let start = control.withLock { state in
            guard !state.started else { return false }
            state.started = true
            return true
        }
        if start { worker.async { self.connect() } }
    }

    func permission(_ completion: @escaping NotificationPermissionHandler) {
        let cached = control.withLock { state -> NotificationPermission? in
            if let value = state.permission { return value }
            state.waiters.append(completion)
            return nil
        }
        if let cached { completion(cached) } else { prepare() }
    }

    func requestPermission(_ completion: @escaping NotificationPermissionHandler) {
        permission(completion)
    }

    func setPermissionChangeHandler(_ handler: NotificationPermissionHandler?) {
        let old = control.withLock { state in
            let old = state.permissionHandler
            state.permissionHandler = handler
            return old
        }
        withExtendedLifetime(old) {}
        if handler != nil { prepare() }
    }

    private func publish(_ permission: NotificationPermission) {
        let (changed, callbacks) = control.withLock { state in
            let changed = state.permission != permission
            state.permission = permission
            let waiters = state.waiters
            state.waiters.removeAll()
            return (changed, waiters)
        }
        guard changed || !callbacks.isEmpty else { return }
        deliveryQueue.async { [self] in
            for callback in callbacks { callback(permission) }
            if changed { control.withLock { $0.permissionHandler }?(permission) }
        }
    }

    private func connect() {
        session.client = rune_notify_linux_connect { origin, kind, owner, number, value in
            guard let owner, let origin else { return }
            let source = UInt(bitPattern: origin)
            let id = ServerID(owner: String(cString: owner), number: number)
            let data = value.map(String.init(cString:)) ?? ""
            let backend = NativeLinuxNotifications.shared
            backend.worker.async {
                backend.receive(from: source, kind: kind, serverID: id, value: data)
            }
        }
        guard let client = session.client, rune_notify_linux_connected(client) != 0 else {
            reconnect()
            return
        }
        session.backoffSeconds = 2
        probe(client, tryPortal: true)
    }

    private func reconnect() {
        let client = session.client
        let delay = session.backoffSeconds
        session = Session()
        session.backoffSeconds = min(delay * 2, 60)
        publish(.unavailable)
        if let client { rune_notify_linux_disconnect(client) }
        worker.asyncAfter(deadline: .now() + .seconds(delay)) { self.connect() }
    }

    private func probe(_ client: OpaquePointer, tryPortal: Bool) {
        switch rune_notify_linux_probe(client, tryPortal ? 1 : 0) {
        case 1: publish(.allowed)
        case -1: publish(.denied)
        default: publish(.unavailable)
        }
    }

    private func noteRPCFailure(_ client: OpaquePointer) {
        switch rune_notify_linux_status(client) {
        case -1: publish(.denied)
        case 0: publish(.unavailable)
        default: break // a transient failure does not change permission
        }
    }

    func bringToFront() {
        let token = control.withLock { state in
            let token = state.lastActionToken
            state.lastActionToken = nil
            return token
        }
        rune_notify_linux_bring_to_front(token)
    }

    func register(_ identity: NotificationIdentity) -> Result<Void, NotificationError> { adopt(identity) }

    func adopt(_ identity: NotificationIdentity) -> Result<Void, NotificationError> {
        guard !identity.id.isEmpty, !identity.id.utf8.contains(0) else {
            return .failure(.message("Invalid notification application identifier"))
        }
        var registered = identity
        registered.iconPath = LinuxNotificationFormat.fdoAppIcon(
            iconName: identity.iconName, iconPath: identity.iconPath)
        control.withLock { $0.identity = registered }
        return .success(())
    }

    func post(_ note: Notification) -> Bool {
        prepare()
        let (ready, identity) = control.withLock { ($0.permission == .allowed, $0.identity) }
        guard ready else { return false }
        worker.async { [self] in
            guard let client = session.client, control.withLock({ $0.permission == .allowed }) else { return }
            if !post(note, identity: identity, on: client) { noteRPCFailure(client) }
        }
        return true
    }

    private func post(_ note: Notification, identity: NotificationIdentity?, on client: OpaquePointer) -> Bool {
        if rune_notify_linux_is_portal(client) != 0 {
            let version = rune_notify_linux_portal_version(client)
            let payload = LinuxNotificationFormat.portalPayload(for: note, version: version)
            let labels = payload.buttons.map(\.label)
            let actions = payload.buttons.map(\.action)
            let ok = Self.withCStringArray(labels) { labelPtrs in
                Self.withCStringArray(actions) { actionPtrs in
                    rune_notify_linux_portal_post_options(
                        client,
                        payload.id,
                        payload.title,
                        payload.body,
                        payload.defaultAction,
                        labelPtrs,
                        actionPtrs,
                        payload.buttons.count,
                        payload.sound,
                        payload.priority,
                        payload.category
                    ) != 0
                }
            }
            if ok {
                session.portalShown.record(id: note.id, group: note.group, title: note.title, info: note.info)
            }
            return ok
        }

        let title = identity?.name.isEmpty == false ? identity?.name : identity?.id
        let urgency = LinuxNotificationFormat.fdoUrgency(note.urgency)
        let silent: Int32
        let sound: String
        switch LinuxNotificationFormat.fdoSound(for: note.sound, urgency: note.urgency) {
        case .suppress:
            silent = 1
            sound = ""
        case .name(let name):
            silent = 0
            sound = name
        }
        let body = [note.subtitle ?? "", note.body].filter { !$0.isEmpty }.joined(separator: "\n")
        // The hero occupies the image hint. A separate avatar can use app_icon.
        let avatar = note.image == nil ? nil : note.avatar?.localFile()?.path
        guard let request = rune_notify_linux_message(title ?? ProcessInfo.processInfo.processName,
            identity?.id ?? "", avatar ?? identity?.iconPath ?? "", note.title, body, urgency,
            silent, sound, note.group ?? note.categoryIdentifier ?? "") else { return false }
        defer { rune_notify_linux_message_free(request) }
        rune_notify_linux_delivery_options(request, LinuxNotificationFormat.fdoExpireTimeout(note.expiresAfter), note.group)
        switch LinuxNotificationFormat.imageHint(for: note)?.value {
        case .imageData(let width, let height, _, _, _, _, let pixels):
            pixels.withUnsafeBufferPointer {
                rune_notify_linux_image_rgba(request, Int32(width), Int32(height), $0.baseAddress, $0.count)
            }
        case .string(let path):
            rune_notify_linux_image_path(request, path)
        default: break
        }
        for (index, action) in note.actions.enumerated() {
            // Keep caller IDs distinct from the protocol's reserved "default" and "inline-reply".
            let key = "rune-\(index)"
            switch action {
            case .button(_, let label): rune_notify_linux_action(request, key, label, nil)
            case .reply(_, let placeholder, let label): rune_notify_linux_action(request, key, label, placeholder)
            }
        }
        var owner: UnsafeMutablePointer<CChar>?
        let old = session.fdo.server(for: note.id)
        let number = rune_notify_linux_post(client, request, old?.owner, old?.number ?? 0, &owner)
        guard let owner, number != 0 else { return false }
        defer { rune_notify_linux_free_string(owner) }
        let serverID = ServerID(owner: String(cString: owner), number: number)
        session.fdo.record(note, server: serverID)
        return true
    }

    func delivered(_ completion: @escaping @Sendable ([DeliveredNotification]) -> Void) {
        prepare()
        worker.async { [self] in
            let summaries: [DeliveredNotification]
            if let client = session.client, isAvailable {
                summaries = rune_notify_linux_is_portal(client) != 0
                    ? session.portalShown.delivered() : session.fdo.delivered()
            } else {
                summaries = []
            }
            deliveryQueue.async { completion(summaries) }
        }
    }

    func removeGroup(_ group: String) {
        guard !group.isEmpty, isAvailable else { return }
        worker.async { [self] in
            guard let client = session.client else { return }
            let ids = rune_notify_linux_is_portal(client) != 0
                ? session.portalShown.groupIDs(group) : session.fdo.groupMembers(group).map(\.id)
            remove(ids: ids, on: client)
        }
    }

    func remove(ids: [String]) {
        guard !ids.isEmpty, isAvailable else { return }
        worker.async { [self] in
            guard let client = session.client else { return }
            remove(ids: ids, on: client)
        }
    }

    private func remove(ids: [String], on client: OpaquePointer) {
        let portal = rune_notify_linux_is_portal(client) != 0
        // Preserve failed members for retry. In particular an owner loss
        // midway through a group must not forget the unattempted members.
        for id in ids {
            if portal {
                if rune_notify_linux_portal_remove(client, id) != 0 {
                    session.portalShown.remove(id: id)
                    session.portalPendingTokens.removeValue(forKey: id)
                    continue
                }
            } else {
                guard let key = session.fdo.server(for: id) else { continue }
                if rune_notify_linux_remove(client, key.owner, key.number) != 0 {
                    session.fdo.remove(key)
                    continue
                }
            }
            noteRPCFailure(client)
            if !isAvailable { break }
        }
    }

    func setClickHandler(_ handler: (@Sendable (NotificationClick) -> Void)?) {
        let old = control.withLock { state in
            let previous = state.handler
            state.handler = handler
            return previous
        }
        withExtendedLifetime(old) {}
    }

    private static func withCStringArray<R>(
        _ strings: [String],
        _ body: (UnsafePointer<UnsafePointer<CChar>?>?) -> R
    ) -> R {
        guard !strings.isEmpty else {
            return body(nil)
        }
        let allocated: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
        defer {
            for ptr in allocated {
                free(ptr)
            }
        }
        let constPtrs: [UnsafePointer<CChar>?] = allocated.map { $0.map { UnsafePointer($0) } }
        return constPtrs.withUnsafeBufferPointer { buffer in
            body(buffer.baseAddress)
        }
    }

    private func receive(from address: UInt, kind: Int32, serverID: ServerID, value: String) {
        guard let client = session.client, UInt(bitPattern: client) == address else { return }
        let portal = rune_notify_linux_is_portal(client) != 0
        switch kind {
        case Int32(RUNE_NOTIFY_BUS_CLOSED.rawValue):
            reconnect()
        case Int32(RUNE_NOTIFY_FDO_OWNER.rawValue):
            guard !portal else { return }
            if !serverID.owner.isEmpty { session.fdo.forget(owner: serverID.owner) }
            if value.isEmpty { publish(.unavailable) }
            else { probe(client, tryPortal: false) }
        case Int32(RUNE_NOTIFY_PORTAL_OWNER.rawValue):
            session.portalPendingTokens.removeAll()
            if value.isEmpty {
                if portal {
                    session.portalShown = LinuxPortalShown()
                    probe(client, tryPortal: false)
                }
            } else {
                session.fdo = LinuxFdoShown()
                probe(client, tryPortal: true)
            }
        case Int32(RUNE_NOTIFY_PORTAL_TOKEN.rawValue) where portal:
            if !value.isEmpty { session.portalPendingTokens[serverID.owner] = value }
        case Int32(RUNE_NOTIFY_PORTAL_ACTION.rawValue) where portal:
            let id = serverID.owner
            let token = session.portalPendingTokens.removeValue(forKey: id)
            deliver(LinuxNotificationFormat.click(for: id, info: session.portalShown.info(for: id),
                key: LinuxNotificationFormat.portalActionUnwire(value), token: token))
        case Int32(RUNE_NOTIFY_CLOSED.rawValue) where !portal:
            session.fdo.remove(serverID)
        case Int32(RUNE_NOTIFY_ACTIVATION_TOKEN.rawValue) where !portal:
            session.fdo.setToken(value, for: serverID)
        case Int32(RUNE_NOTIFY_ACTION.rawValue), Int32(RUNE_NOTIFY_REPLIED.rawValue):
            guard !portal else { return }
            let reply = kind == Int32(RUNE_NOTIFY_REPLIED.rawValue) ? value : nil
            if let click = session.fdo.takeClick(server: serverID, key: value, reply: reply) {
                deliver(click)
            }
        default:
            break
        }
    }

    private func deliver(_ click: NotificationClick) {
        deliveryQueue.async { [self] in
            let handler = control.withLock { state in
                state.lastActionToken = click.activationToken
                return state.handler
            }
            handler?(click)
        }
    }
}
#endif
