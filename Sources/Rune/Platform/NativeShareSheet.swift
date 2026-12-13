#if os(macOS) || os(iOS)
import Foundation
import RuneMotion

extension Share {
    /// AppKit displays the title as part of the share body. UIKit supplies
    /// just the content items and gets service-specific titles from them.
    func activityItems(includeTitle: Bool) -> [Any] {
        let body = [includeTitle ? title : nil, text].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: "\n")
        var items: [Any] = []
        if !body.isEmpty { items.append(body) }
        if let url, let link = URL(string: url) { items.append(link) }
        for file in files { items.append(URL(fileURLWithPath: file)) }
        return items
    }
}
#endif

#if os(macOS)
import AppKit

@MainActor protocol AppKitShareRuntime: AnyObject {
    func pumpShare(in view: NSView)
}

extension Runtime: AppKitShareRuntime {
    @MainActor func pumpShare(in view: NSView) {
        guard let shown = takeShare() else { return }
        MacSharePicker.present(shown, in: view)
    }

    func forgetNativeShares() {
        guard let sharing, case .showing(let id) = sharing.phase else { return }
        let replies = sharing.replies
        if Thread.isMainThread {
            MainActor.assumeIsolated { MacSharePicker.forget(replies, id: id) }
        } else {
            DispatchQueue.main.async { MacSharePicker.forget(replies, id: id) }
        }
    }
}

/// NSSharingServicePicker's delegate is weak. Keep it alive through the last
/// delegate call and defer releasing AppKit objects until tracking returns.
@MainActor private final class MacSharePicker: NSObject, NSSharingServicePickerDelegate {
    private static var active: [ObjectIdentifier: MacSharePicker] = [:]
    private static let escaped = NSHashTable<NSWindow>.weakObjects()
    private static var monitor: Any?
    private let picker: NSSharingServicePicker
    private let key: ObjectIdentifier
    private var reply: ShareReply?
    private weak var window: NSWindow?

    private init(_ shown: Shown, window: NSWindow?) {
        self.picker = NSSharingServicePicker(items: shown.content.activityItems(includeTitle: true))
        self.key = ObjectIdentifier(shown.reply.answers)
        self.reply = shown.reply
        self.window = window
        super.init()
        picker.delegate = self
    }

    static func present(_ shown: Shown, in view: NSView) {
        let session = MacSharePicker(shown, window: view.window)
        active[session.key] = session
        DispatchQueue.main.async { [weak view] in
            guard session.reply != nil else { return }
            guard let view, let host = session.window, view.window === host, host.isVisible else {
                session.finish(nil)
                return
            }
            Self.watchEscape()
            let anchor = shown.anchor
            let bounds = view.bounds
            let x = anchor.map { CGFloat($0.x) } ?? bounds.midX
            let top = anchor.map { CGFloat($0.y) } ?? bounds.midY
            let width = CGFloat(anchor?.width ?? 0)
            let height = CGFloat(anchor?.height ?? 0)
            let y = view.isFlipped ? top : bounds.height - top - height
            let rect = NSRect(x: x, y: y, width: max(1, width), height: max(1, height))
            session.picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
        }
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                              didChoose service: NSSharingService?) {
        finish(service?.title)
    }

    private func finish(_ service: String?) {
        guard let reply else { return }
        self.reply = nil
        reply.send(.success(service))
        DispatchQueue.main.async {
            if Self.active[self.key] === self { Self.active.removeValue(forKey: self.key) }
            Self.stopIfIdle()
        }
    }

    static func forget(_ replies: ShareReplies, id: UInt64) {
        let key = ObjectIdentifier(replies)
        guard let session = active[key], session.reply?.id == id else { return }
        active.removeValue(forKey: key)
        session.reply = nil
        DispatchQueue.main.async {
            session.close()
            if let window = session.window, !window.isVisible { escaped.remove(window) }
            stopIfIdle()
        }
    }

    private func close() {
        let selector = NSSelectorFromString("close")
        if picker.responds(to: selector) { _ = picker.perform(selector) }
    }

    private static func watchEscape() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            MainActor.assumeIsolated {
                guard event.keyCode == 53, let window = event.window else { return event }
                let held = escaped.contains(window)
                if event.type == .keyUp {
                    escaped.remove(window)
                    DispatchQueue.main.async { stopIfIdle() }
                    return held ? nil : event
                }
                if event.isARepeat { return held ? nil : event }
                escaped.remove(window)
                let owned = active.values.filter { $0.window === window && $0.reply != nil }
                guard !owned.isEmpty else { return event }
                escaped.add(window)
                for session in owned { session.close() }
                return nil
            }
        }
    }

    private static func stopIfIdle() {
        guard active.isEmpty, escaped.allObjects.isEmpty, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }
}
#endif

#if os(iOS)
import UIKit

extension Runtime {
    @MainActor func pumpShare(in view: UIView) {
        guard let shown = takeShare() else { return }
        guard let presenter = IOSDocumentPickerCoordinator.presentingViewController(for: view) else {
            shown.reply.send(.failure(.failed("the view is on no screen")))
            return
        }
        let items = shown.content.activityItems(includeTitle: false)
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { [reply = shown.reply] activity, completed, _, error in
            if let error { reply.send(.failure(.failed(error.localizedDescription))) }
            else { reply.send(.success(completed ? (activity?.rawValue ?? "") : nil)) }
        }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = view
            if let anchor = shown.anchor {
                popover.sourceRect = CGRect(x: CGFloat(anchor.x), y: CGFloat(anchor.y),
                                            width: CGFloat(anchor.width), height: CGFloat(anchor.height))
            } else {
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
        }
        presenter.present(controller, animated: true)
    }
}
#endif
