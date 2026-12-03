import Foundation
import RuneMotion

// MARK: - Cross-target file handle drops (`el/drop.rs` `El::on_drop_file_handles`, bf28c3b5a)
//
// `El.onDropFileHandles` takes files dropped from another app on every target as
// platform-neutral `RuneFileHandle` values: desktop hosts wrap each dropped path
// (`RuneFileHandle.fromPath`, so `path` is set); the web wraps the browser `File`. Desktop path
// drops reach both `El.onDropFiles` and `El.onDropFileHandles` of the target (in that order,
// under the same `Tx`): the element's desktop drop callback (`DropSpec.onDropFiles`) is the
// composition of both, kept in step by `onDropFiles` / `onDropFileHandles` whichever order they
// are called in. Handle drops (`Runtime.dropFileHandles`) and opaque handle hovers
// (`Runtime.dragFileHandles`, browser `dragover` with names hidden until the drop) route only to
// handle targets; see `Runtime/DropHandlesRuntime.swift`.

/// `DropSpec`'s cross-target handle callbacks (`DropSpec::on_drop_handles` /
/// `on_reject_handles`), plus the desktop path callbacks they compose with.
public struct DropFileHandlesSpec<State> {
    /// `El.onDropFileHandles` (`DropSpec::on_drop_handles`).
    public var onDropFileHandles: ((inout State, [RuneFileHandle], inout Tx) -> Void)?
    /// `El.onDropRejectedFileHandles` (`DropSpec::on_reject_handles`).
    public var onDropRejectedFileHandles: ((inout State, [RuneFileHandle], inout Tx) -> Void)?
    /// The element's own `El.onDropFiles` callback, composed into `DropSpec.onDropFiles`.
    internal var pathDrop: ((inout State, [URL], inout Tx) -> Void)?
    /// The element's own `El.onDropRejected` callback, composed into `DropSpec.onDropRejected`.
    internal var pathReject: ((inout State, [URL], inout Tx) -> Void)?

    public init(
        onDropFileHandles: ((inout State, [RuneFileHandle], inout Tx) -> Void)? = nil,
        onDropRejectedFileHandles: ((inout State, [RuneFileHandle], inout Tx) -> Void)? = nil
    ) {
        self.onDropFileHandles = onDropFileHandles
        self.onDropRejectedFileHandles = onDropRejectedFileHandles
    }

    /// Whether this element accepts cross-target `RuneFileHandle` drops (`takes_handle_drop`).
    public var takesHandleDrop: Bool { onDropFileHandles != nil }

    /// It stops a handle/web drop it takes none of, rather than passing it to an ancestor or a
    /// focused text field (`claims_rejects_handles`).
    public func claimsRejectsHandles(_ drop: DropSpec<State>?) -> Bool {
        onDropRejectedFileHandles != nil || (onDropFileHandles != nil && drop?.onDropRejectedHover != nil)
    }

    /// The files of `handles` this element takes, when it registers `El.onDropFileHandles`, and
    /// the rest (`split_handles`). `El.acceptsFiles` / `El.acceptsExtensions` judge each handle's
    /// path when present, or its file name otherwise.
    public func splitHandles(_ handles: [RuneFileHandle], accepts: ((URL) -> Bool)?) -> (accepted: [RuneFileHandle], rejected: [RuneFileHandle]) {
        if handles.isEmpty { return ([], []) }
        guard takesHandleDrop else { return ([], handles) }
        var accepted: [RuneFileHandle] = []
        var rejected: [RuneFileHandle] = []
        for handle in handles {
            let url = URL(fileURLWithPath: handle.path ?? handle.name)
            if accepts?(url) ?? true { accepted.append(handle) } else { rejected.append(handle) }
        }
        return (accepted, rejected)
    }
}

extension El {
    /// Take files dropped on this element from another app on every target (macOS, Windows,
    /// Wayland, X11, and web) as platform-neutral `RuneFileHandle` values
    /// (`El::on_drop_file_handles`).
    ///
    /// On desktop hosts each handle wraps the dropped local path (so `RuneFileHandle.path` is
    /// set). On the web each handle wraps the browser `File` (with `name`, `extension`, `mime`,
    /// `size` and `read()`), and a hit-tested drop target takes precedence over focused text-field
    /// file paste.
    ///
    /// Works with `El.acceptsExtensions`, `El.acceptsFiles`, `El.onDropHover`, `El.onDropMove`,
    /// `El.onDropRejectedFileHandles`, `El.onDropRejectedHover`, `El.onDropHoverWithin`,
    /// `El.onDropMoveWithin`, `El.dropFeedback`, and `Tx.dropPoint`. On the web, browsers hide
    /// file names until `drop`, so targets with `El.acceptsExtensions` optimistically accept
    /// during `dragover` and filter by file name when the drop lands.
    public func onDropFileHandles(_ handler: @escaping (inout State, [RuneFileHandle], inout Tx) -> Void) -> Self {
        var copy = self
        var spec = copy.handlers.dropFileHandles ?? DropFileHandlesSpec<State>()
        spec.onDropFileHandles = handler
        copy.handlers.dropFileHandles = spec
        copy.composeDesktopDropCallbacks()
        return copy
    }

    /// Cross-target counterpart to `El.onDropRejected` delivering rejected files as
    /// `RuneFileHandle` values on both desktop and web (`El::on_drop_rejected_file_handles`).
    /// Stops a drag carrying none of the files this element accepts instead of passing it to an
    /// enclosing target or focused text field.
    public func onDropRejectedFileHandles(_ handler: @escaping (inout State, [RuneFileHandle], inout Tx) -> Void) -> Self {
        var copy = self
        var spec = copy.handlers.dropFileHandles ?? DropFileHandlesSpec<State>()
        spec.onDropRejectedFileHandles = handler
        copy.handlers.dropFileHandles = spec
        copy.composeDesktopDropCallbacks()
        return copy
    }

    /// `El.onDropFiles`'s storage: the element's own desktop path callback, composed with any
    /// `El.onDropFileHandles`.
    internal mutating func setDesktopDropFiles(_ handler: @escaping (inout State, [URL], inout Tx) -> Void) {
        var spec = handlers.dropFileHandles ?? DropFileHandlesSpec<State>()
        spec.pathDrop = handler
        handlers.dropFileHandles = spec
        composeDesktopDropCallbacks()
    }

    /// `El.onDropRejected`'s storage, composed with any `El.onDropRejectedFileHandles`.
    internal mutating func setDesktopDropRejected(_ handler: @escaping (inout State, [URL], inout Tx) -> Void) {
        var spec = handlers.dropFileHandles ?? DropFileHandlesSpec<State>()
        spec.pathReject = handler
        handlers.dropFileHandles = spec
        composeDesktopDropCallbacks()
    }

    /// Desktop path drops deliver to `on_drop` then `on_drop_handles` (and `on_reject` then
    /// `on_reject_handles`) under one drag context, and mark the drop claimed
    /// (`last_drop_claimed`).
    private mutating func composeDesktopDropCallbacks() {
        if handlers.drop == nil { handlers.drop = DropSpec<State>() }
        guard let spec = handlers.dropFileHandles else { return }
        let pathDrop = spec.pathDrop, handleDrop = spec.onDropFileHandles
        if pathDrop != nil || handleDrop != nil {
            handlers.drop?.onDropFiles = { state, urls, tx in
                tx.fileDropClaimedMark = true
                pathDrop?(&state, urls, &tx)
                if let handleDrop { handleDrop(&state, urls.map { RuneFileHandle.fromPath($0) }, &tx) }
            }
        } else {
            handlers.drop?.onDropFiles = nil
        }
        let pathReject = spec.pathReject, handleReject = spec.onDropRejectedFileHandles
        if pathReject != nil || handleReject != nil {
            handlers.drop?.onDropRejected = { state, urls, tx in
                tx.fileDropClaimedMark = true
                pathReject?(&state, urls, &tx)
                if let handleReject { handleReject(&state, urls.map { RuneFileHandle.fromPath($0) }, &tx) }
            }
        } else {
            handlers.drop?.onDropRejected = nil
        }
    }
}
