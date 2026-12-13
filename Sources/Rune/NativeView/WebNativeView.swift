#if os(WASI) && RUNE_BROWSER_TEXT
import CRuneDesktopText

/// A browser-owned container for one native view. JavaScript can use
/// `app.nativeViewElement(id)` to access the same HTML element.
public struct WebNativeViewElement: Sendable {
    public let id: NativeViewId
    public let rawHandle: UInt32

    /// Move a page element into this container. An iframe keeps its existing
    /// sandbox, feature policy and origin restrictions.
    @discardableResult public func attachElement(id elementID: String) -> Bool {
        NativeView.webOperation(.attach, id, elementID) != 0
    }

    /// Detach only a direct child of this container.
    @discardableResult public func detachElement(id elementID: String) -> Bool {
        NativeView.webOperation(.detach, id, elementID) != 0
    }
}

extension NativeView {
    internal enum WebOperation: UInt32 { case create, status, attach, detach, release }

    static func webOperation(_ op: WebOperation, _ id: NativeViewId, _ element: String? = nil) -> UInt32 {
        guard let element else { return rune_browser_native_view(op.rawValue, id.rawValue, nil, 0) }
        guard !element.isEmpty else { return 0 }
        return element.utf8CString.withUnsafeBufferPointer { bytes in
            rune_browser_native_view(op.rawValue, id.rawValue, bytes.baseAddress, bytes.count - 1)
        }
    }

    public func htmlElement() -> WebNativeViewElement? {
        guard webHandle != 0 else { return nil }
        return WebNativeViewElement(id: id, rawHandle: webHandle)
    }

    @discardableResult public func attachElement(id elementID: String) -> Bool {
        htmlElement()?.attachElement(id: elementID) ?? false
    }

    @discardableResult public func detachElement(id elementID: String) -> Bool {
        htmlElement()?.detachElement(id: elementID) ?? false
    }
}
#endif
