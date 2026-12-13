import Foundation

/// A canvas has a single set of browser callbacks. Each child still owns its
/// clipboard, dialog and menu queues. Preserve that ownership across focus
/// changes, and never let a late response fall through to a different window.
@MainActor final class InCanvasBrowser {
    enum Channel { case clipboard, dialog, link, menu, share }
    struct Recipient {
        let channel: Channel
        let slot: Int
        let id: UInt64
    }

    private weak var manager: InCanvasManager?
    private var pending: [UInt64: Recipient] = [:]
    private var serial: UInt64 = 1 << 52
    private var popupSerial: UInt64?
    var dropTarget: Int?
    var gestureTarget: Int?

    init(_ manager: InCanvasManager?) { self.manager = manager }

    var focused: WebBrowserSession? { manager?.focusedClient?.session() }
    var drop: WebBrowserSession? { dropTarget.flatMap { session($0) } }

    func session(_ id: Int) -> WebBrowserSession? {
        manager?.slots[id]?.child?.session()
    }

    func sessions(_ action: (WebBrowserSession) -> Void) {
        guard let manager else { return }
        for id in manager.slots.keys.sorted() {
            if let client = session(id) { action(client) }
        }
    }

    /// Keep bridge tokens inside JS Number's exact integer range. A client
    /// can disappear before its asynchronous reply, leaving a retired token.
    private func register(_ channel: Channel, slot: Int, id: UInt64) -> UInt64 {
        repeat {
            serial = serial == (1 << 53) - 1 ? 1 << 52 : serial + 1
        } while pending[serial] != nil
        pending[serial] = Recipient(channel: channel, slot: slot, id: id)
        return serial
    }

    func recipient(_ channel: Channel, id: UInt64, consume: Bool = true) -> Recipient? {
        guard pending[id]?.channel == channel else { return nil }
        return consume ? pending.removeValue(forKey: id) : pending[id]
    }

    func isChildID(_ id: UInt64) -> Bool { id >= 1 << 52 }

    func requests(_ channel: Channel, primary: Data?, child: (WebBrowserSession) -> Data?) -> Data? {
        guard let manager, !manager.slots.isEmpty else {
            pending.removeAll()
            return primary
        }
        pending = pending.filter { manager.slots[$0.value.slot] != nil }
        var batches: [[String: Any]] = []
        for id in manager.slots.keys.sorted() {
            guard let session = session(id), let data = child(session),
                  let batch = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            for var item in batch {
                let local = (item["id"] as? NSNumber)?.uint64Value ?? (item["id"] as? String).flatMap(UInt64.init)
                if let local, local != 0 {
                    let value = register(channel, slot: id, id: local)
                    if channel == .dialog { item["id"] = value } else { item["id"] = String(value) }
                }
                batches.append(item)
            }
        }
        if batches.isEmpty { return primary }
        if let primary, let original = try? JSONSerialization.jsonObject(with: primary) as? [[String: Any]] {
            batches.insert(contentsOf: original, at: 0)
        }
        return try? JSONSerialization.data(withJSONObject: batches)
    }

    func popup(_ primary: () -> Data?) -> Data? {
        if let serial = popupSerial, let prior = pending[serial], prior.slot != manager?.focused {
            _ = session(prior.slot)?.cancelPopups()
            pending.removeValue(forKey: serial)
            popupSerial = nil
            return Data("{}".utf8)
        }
        guard let manager, let id = manager.focused, let slot = manager.slots[id],
              let presenter = slot.child?.session() else { return primary() }
        guard let data = presenter.takePopup(),
              var item = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let prior = popupSerial { pending.removeValue(forKey: prior); popupSerial = nil }
        guard let token = item["token"] as? String, let raw = UInt64(token) else { return data }
        let value = register(.menu, slot: id, id: raw)
        popupSerial = value
        item["token"] = String(value)
        item["x"] = ((item["x"] as? NSNumber)?.floatValue ?? 0) + slot.content.x
        item["y"] = ((item["y"] as? NSNumber)?.floatValue ?? 0) + slot.content.y
        return try? JSONSerialization.data(withJSONObject: item)
    }
}
