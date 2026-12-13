#if canImport(UIKit) && !os(watchOS) || os(Linux)
import Foundation

@MainActor
protocol RuneViewCommands: AnyObject {
    func wake()
    func pause()
    func resume()
    func setKeyboardInset(_ points: Float)
    func receiveMemoryWarning()
    func scrollToTop()
}

#if canImport(UIKit) && !os(watchOS)
extension RuneIOSView: RuneViewCommands {}
#endif

/// A weak connection to an embedded UIKit host. Keep the handle across
/// SwiftUI updates or obtain it from a RuneIOSViewController.
@MainActor
public final class RuneViewHandle {
    private weak var view: (any RuneViewCommands)?

    public nonisolated init() {}

    func attach(_ view: any RuneViewCommands) {
        self.view = view
    }

    func detach(_ previous: any RuneViewCommands) {
        // SwiftUI can mount the replacement before dismantling the old host.
        if view === previous { view = nil }
    }

    /// Schedule a redraw from any thread.
    public nonisolated func wake() {
        Task { @MainActor [weak self] in self?.view?.wake() }
    }

    public func pause() { view?.pause() }
    public func resume() { view?.resume() }
    public func memoryWarning() { view?.receiveMemoryWarning() }
    public func scrollToTop() { view?.scrollToTop() }

    public func setKeyboardInset(_ points: CGFloat) {
        let inset = Float(points)
        view?.setKeyboardInset(inset.isFinite && inset > 0 ? inset : 0)
    }

    /// Deliver an incoming link to the application's open-URL handler.
    @discardableResult
    public nonisolated static func openURL(_ url: URL) -> Bool {
        openURLString(url.absoluteString)
    }

    @discardableResult
    public nonisolated func openURL(_ url: URL) -> Bool {
        Self.openURL(url)
    }

    @discardableResult
    public nonisolated static func openURLString(_ value: String) -> Bool {
        IOSLinks.handleOpenURL(value)
    }
}

/// Keyboard and view frames are both expressed in screen points.
public enum RuneKeyboardInset {
    public static func overlapPoints(viewFrameInScreen view: CGRect, keyboardEndFrame keyboard: CGRect) -> CGFloat {
        guard view.origin.x.isFinite, view.origin.y.isFinite, view.width.isFinite, view.height.isFinite,
              keyboard.origin.x.isFinite, keyboard.origin.y.isFinite, keyboard.width.isFinite, keyboard.height.isFinite,
              view.height > 0, keyboard.height > 0 else { return 0 }
        let overlap = view.intersection(keyboard)
        guard !overlap.isNull, !overlap.isEmpty else { return 0 }
        let points = view.maxY - overlap.minY
        return points.isFinite && points > 0 ? min(points, view.height) : 0
    }
}
#endif
