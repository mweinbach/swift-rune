import Foundation
import RuneMotion

// =============================================================================
// Wave 1A Core Tx Read Accessors & Deferred Request Builders
// =============================================================================

extension Tx {
    // MARK: - Handler Context Reads (`el/tx/{press,hover,keys,window}.rs`, `el/drop.rs`)

    /// Bounding rect `[x, y, w, h]` of the link that triggered `onLink` / `onLinkSecondary` (`Tx::link_rect`).
    public func linkRect() -> [Float]? {
        linkRectValue
    }

    /// Whether a pointer button is currently held down (`Tx::pressing`).
    public func pressing() -> Bool {
        pressingValue
    }

    /// Element-local pointer coordinates of the press that triggered this handler (`Tx::press_point`).
    public func pressPoint() -> PointerEvent? {
        pressPointValue
    }

    /// The hovered inline link, nearest authored key, or #n for an
    /// unkeyed hit without a keyed ancestor. Touch does not hover.
    public func hovered() -> String? {
        hoverSnapshotValue?.key ?? hoveredKeyPath
    }

    /// Whether `key` matches any segment in the hovered element's key-path chain (`Tx::is_hovered`).
    public func isHovered(_ key: String) -> Bool {
        if let hoverSnapshotValue { return hoverSnapshotValue.contains(key) }
        if hoveredPathChain.contains(key) { return true }
        guard let path = hoveredKeyPath else { return false }
        return path.split(separator: "/").contains { $0 == key || $0 == "@\(key)" }
    }

    /// The same full path returned by ElementInfo.path. Inline links
    /// report the text host's path here and the link ID from focused().
    public func focusedPath() -> String? { focusedPathValue }

    /// Test an authored key or key path anywhere in the focused ancestry.
    public func focusWithin(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        if focusedPathValue != nil || !focusPathChain.isEmpty {
            return matchesWithin(focusPathChain, selector: key)
        }
        // Keep the raw path form for hand-constructed test transactions.
        guard let path = focusedElementKey else { return false }
        return path.split(separator: "/").contains { $0 == key || $0 == "@\(key)" }
    }

    /// Current display pixel scale (`Tx::scale`).
    public func scale() -> Float {
        scaleValue.isFinite && scaleValue > 0 ? scaleValue : 1
    }

    /// Whether the host window is currently visible / un-occluded (`Tx::window_visible`).
    public func windowVisible() -> Bool {
        windowVisibleValue
    }

    /// Whether the host window is currently maximized (`Tx::window_maximized`).
    public func windowMaximized() -> Bool {
        windowMaximizedValue
    }

    /// Sets this window's programmatic pointer grab and cursor visibility mode (`Tx::set_pointer_mode`, `#2924`).
    /// Idempotent when called with the same mode every frame; last call wins in a single turn.
    public mutating func setPointerMode(_ mode: PointerMode) {
        pointerModeSet = mode
    }

    /// Platform-applied programmatic pointer mode (`Tx::pointer_mode`, `#2924`).
    public var pointerMode: PointerMode {
        pointerModeValue
    }

    /// Drains summed raw relative pointer motion in logical points accumulated while programmatic
    /// pointer mode was taken (`Tx::take_raw_pointer_motion`, `#2924`).
    public mutating func takeRawPointerMotion() -> Vec2 {
        rawPointerBuffer?.takeMotion() ?? .zero
    }

    /// Drains raw mouse button press/release events accumulated while programmatic pointer mode
    /// was taken (`Tx::take_raw_pointer_buttons`, `#2924`).
    public mutating func takeRawPointerButtons() -> [PointerButtonEvent] {
        rawPointerBuffer?.takeButtons() ?? []
    }

    /// File URLs currently being dragged over a drop target (`Tx::drag_paths`).
    public func dragPaths() -> [URL] {
        dragPathsValue
    }

    /// Modifier keys held during the active OS drag (`Tx::drag_mods`).
    public func dragMods() -> Mods {
        dragModsValue
    }

    /// Drag operations offered by the OS drag source (`Tx::drag_operations`).
    public func dragOperations() -> DragOperations {
        dragOperationsValue
    }

    /// Negotiated drop operation for the current drag callback (`Tx::drop_operation`).
    public func dropOperation() -> DragOperation? {
        dropOperationValue
    }

    /// Reading direction of the element handling the current key event (`Tx::key_direction`).
    public func keyDirection() -> Direction {
        keyDirectionValue
    }

    // MARK: - Multi-Element Hit-Testing & Geometry Queries (`el/tx/{pick,elements,rects}.rs`)

    /// Reads every element at window point `(x, y)` from front to back (`Tx::elements_at`).
    public mutating func elementsAt<S>(
        _ x: Float,
        _ y: Float,
        _ body: @escaping (_ state: inout S, _ picked: [Picked], _ tx: inout Tx) -> Void
    ) {
        elementsAtWith(x, y, pick: .default, body)
    }

    /// Reads every element at `(x, y)` with `Pick` options (`Tx::elements_at_with`).
    public mutating func elementsAtWith<S>(
        _ x: Float,
        _ y: Float,
        pick: Pick,
        _ body: @escaping (_ state: inout S, _ picked: [Picked], _ tx: inout Tx) -> Void
    ) {
        enqueueMultiPickRead(within: nil, x: x, y: y, pick: pick, body)
    }

    /// Reads every element at `(x, y)` restricted to `within` (`Tx::elements_at_in`).
    public mutating func elementsAtIn<S>(
        _ within: String,
        x: Float,
        y: Float,
        _ body: @escaping (_ state: inout S, _ picked: [Picked], _ tx: inout Tx) -> Void
    ) {
        elementsAtInWith(within, x: x, y: y, pick: .default, body)
    }

    /// Reads every element at `(x, y)` restricted to `within` with `Pick` options (`Tx::elements_at_in_with`).
    public mutating func elementsAtInWith<S>(
        _ within: String,
        x: Float,
        y: Float,
        pick: Pick,
        _ body: @escaping (_ state: inout S, _ picked: [Picked], _ tx: inout Tx) -> Void
    ) {
        enqueueMultiPickRead(within: within, x: x, y: y, pick: pick, body)
    }

    /// Stateless `elementsAt` (`Tx::elements_at_any`).
    public mutating func elementsAtAny(
        _ x: Float,
        _ y: Float,
        _ body: @escaping (_ picked: [Picked], _ tx: inout Tx) -> Void
    ) {
        elementsAtWithAny(x, y, pick: .default, body)
    }

    /// Stateless `elementsAtWith` (`Tx::elements_at_with_any`).
    public mutating func elementsAtWithAny(
        _ x: Float,
        _ y: Float,
        pick: Pick,
        _ body: @escaping (_ picked: [Picked], _ tx: inout Tx) -> Void
    ) {
        enqueueRead(TxMultiPickRead(within: nil, x: x, y: y, pick: pick) { _, picked, tx in
            body(picked, &tx)
            return true
        })
    }

    /// Stateless `elementsAtIn` (`Tx::elements_at_in_any`).
    public mutating func elementsAtInAny(
        _ within: String,
        x: Float,
        y: Float,
        _ body: @escaping (_ picked: [Picked], _ tx: inout Tx) -> Void
    ) {
        elementsAtInWithAny(within, x: x, y: y, pick: .default, body)
    }

    /// Stateless `elementsAtInWith` (`Tx::elements_at_in_with_any`).
    public mutating func elementsAtInWithAny(
        _ within: String,
        x: Float,
        y: Float,
        pick: Pick,
        _ body: @escaping (_ picked: [Picked], _ tx: inout Tx) -> Void
    ) {
        enqueueRead(TxMultiPickRead(within: within, x: x, y: y, pick: pick) { _, picked, tx in
            body(picked, &tx)
            return true
        })
    }

    private mutating func enqueueMultiPickRead<S>(
        within: String?,
        x: Float,
        y: Float,
        pick: Pick,
        _ body: @escaping (_ state: inout S, _ picked: [Picked], _ tx: inout Tx) -> Void
    ) {
        enqueueRead(TxMultiPickRead(within: within, x: x, y: y, pick: pick) { stateBox, picked, tx in
            guard var typed = stateBox as? S else { return false }
            body(&typed, picked, &tx)
            stateBox = typed
            return true
        })
    }

    /// Reads the flat `ElementInfo` snapshot after layout (`Tx::read_elements`).
    public mutating func readElements<S>(
        _ body: @escaping (_ state: inout S, _ elements: [ElementInfo], _ tx: inout Tx) -> Void
    ) {
        enqueueRead(TxElementsRead.elements { stateBox, elements, tx in
            guard var typed = stateBox as? S else { return false }
            body(&typed, elements, &tx)
            stateBox = typed
            return true
        })
    }

    /// Reads the post-scroll laid-out rect `[x, y, w, h]` of `key` (`Tx::read_layout`).
    public mutating func readLayout<S>(
        _ key: String,
        _ body: @escaping (_ state: inout S, _ rect: [Float]?, _ tx: inout Tx) -> Void
    ) {
        enqueueRead(TxLayoutRead(key: key) { stateBox, rect, tx in
            guard var typed = stateBox as? S else { return false }
            body(&typed, rect, &tx)
            stateBox = typed
            return true
        })
    }

    /// Reads the last presented `(rect, opacity)` of `key` (`Tx::read_presented`).
    public mutating func readPresented<S>(
        _ key: String,
        _ body: @escaping (_ state: inout S, _ presented: (rect: [Float], opacity: Float)?, _ tx: inout Tx) -> Void
    ) {
        enqueueRead(TxPresentedRead(key: key) { stateBox, presented, tx in
            guard var typed = stateBox as? S else { return false }
            body(&typed, presented, &tx)
            stateBox = typed
            return true
        })
    }

    /// Hit-tests the UTF-8 byte offset inside text element `key` at window point `(x, y)` (`Tx::text_offset_at`).
    public mutating func textOffsetAt<S>(
        _ key: String,
        x: Float,
        y: Float,
        _ body: @escaping (_ state: inout S, _ offset: Int?, _ tx: inout Tx) -> Void
    ) {
        enqueueRead(TxTextOffsetRead(key: key, x: x, y: y) { stateBox, offset, tx in
            guard var typed = stateBox as? S else { return false }
            body(&typed, offset, &tx)
            stateBox = typed
            return true
        })
    }

    /// Queries the visual line metrics containing `byteOffset` in text element `key` (`Tx::text_line`).
    public mutating func textLine<S>(
        _ key: String,
        byteOffset: Int,
        _ body: @escaping (_ state: inout S, _ line: TextLine?, _ tx: inout Tx) -> Void
    ) {
        enqueueRead(TxTextLineRead(key: key, byteOffset: max(0, byteOffset)) { stateBox, line, tx in
            guard var typed = stateBox as? S else { return false }
            body(&typed, line, &tx)
            stateBox = typed
            return true
        })
    }

    // MARK: - Pointer, Scroll, Field Menu & Drop Controls

    /// Cancels the active pointer press/drag gesture (`Tx::cancel_pointer`).
    public mutating func cancelPointer() {
        cancelPointerRequested = true
    }

    /// Offers the app's own selection as Linux's primary selection (Wayland
    /// `zwp_primary_selection_v1` or X11 `PRIMARY`), evaluated lazily when a peer requests the
    /// selection text (`Tx::offer_primary_selection`, `#3038`). Empty strings offer nothing;
    /// macOS, Windows, and web ignore primary selection claims.
    public mutating func offerPrimarySelection<S>(_ text: @escaping (S) -> String) {
        primarySelectionProvider = { rawState in
            guard let typed = rawState as? S else { return nil }
            return text(typed)
        }
    }

    /// Convenience overload offering a ready string as the primary selection (`Tx::offer_primary_selection`).
    public mutating func offerPrimarySelection(_ text: String) {
        primarySelectionProvider = { _ in text }
    }

    /// Immediately stops momentum or spring glide scrolling on viewport `key` (`Tx::stop_scroll`).
    public mutating func stopScroll(_ key: String) {
        stopScrollKeys.append(key)
    }

    /// Centers `key` vertically at `centerY` points below its scroll viewport top (`Tx::scroll_key_center_at`).
    public mutating func scrollKeyCenterAt(_ key: String, centerY: Float) {
        scrollOffsetRequests.append(
            ScrollOffsetRequest(key: key, x: nil, y: centerY, glide: nil, anchor: true, centerAnchor: true)
        )
    }

    /// Resolves an intercepted `App.onFieldMenu` request with the picked item id or `nil` (`Tx::resolve_field_menu`).
    public mutating func resolveFieldMenu(_ picked: String?) {
        fieldMenuResolution = (resolved: true, picked: picked)
    }

    /// Overrides the OS drop operation badge during an active drag hover (`Tx::set_drop_operation`).
    public mutating func setDropOperation(_ operation: DragOperation?) {
        dropOperationOverride = .some(operation)
    }

    /// Overrides the OS drag cursor description badge during an active drag hover (`Tx::set_drop_description`).
    public mutating func setDropDescription(_ description: DropDescription?) {
        dropDescriptionOverride = .some(description)
    }

    /// Resolves a deferred Ask drop once its destination has chosen an action. A nil action
    /// cancels the drop. Finishes for an earlier or already completed drag are ignored.
    public mutating func finishDrop(_ id: FileDragId, operation: DragOperation?) {
        dropFinishes.append((id, operation))
    }

    // MARK: - Frame Scheduling, Haptics & OS Actions

    /// Requests running the app's `poll` hook on the next frame (`Tx::request_poll`).
    public mutating func requestPoll(file: StaticString = #fileID, line: UInt = #line) {
        LiveFrameLog.current?.waker(wait: 0, file: file, line: line)
        requestPollRequested = true
    }

    /// After closing a heavy tab or viewer, release its unmounted text,
    /// memos, parked lists and spare layer targets after the next frame.
    /// Multiple requests coalesce without stopping running animations.
    public mutating func requestColdTrim() {
        runtimeActions[Self.coldTrimKey] = true
    }

    private static let coldTrimKey = "runtime.requestColdTrim"
    internal var coldTrimRequested: Bool {
        !runtimeActions.isEmpty && runtimeActions[Self.coldTrimKey] as? Bool == true
    }

    /// Requests an immediate high-priority frame wakeup (`Tx::request_urgent_frame`).
    public mutating func requestUrgentFrame() {
        requestUrgentFrameRequested = true
    }

    /// Defers an idle desktop redraw for up to one second while waiting for an
    /// external update. Multiple requests keep the shortest positive duration.
    public mutating func holdFrame(maxSeconds: Double) {
        #if !os(iOS) && !os(WASI)
        holdFrameMaxSeconds = mergeHoldDuration(current: holdFrameMaxSeconds, asked: maxSeconds)
        #endif
    }

    /// `Duration` overload for `holdFrame` (`Tx::hold_frame`).
    public mutating func holdFrame(_ duration: Duration) {
        let c = duration.components
        holdFrame(maxSeconds: Double(c.seconds) + Double(c.attoseconds) / 1e18)
    }

    /// Enqueues a tactile haptic cue (`Tx::haptic`).
    public mutating func haptic(_ haptic: Haptic) {
        hapticRequests.append(haptic)
    }

    /// Validates and queues opening a local file or directory path (`Tx::open_path`).
    public mutating func openPath(_ path: String) -> Result<Void, OpenPathError> {
        switch Self.validateLocalPath(path) {
        case .success(let checked):
            pathRequests.append(PathRequest(path: checked, action: .open))
            return .success(())
        case .failure(let err):
            return .failure(err)
        }
    }

    /// Validates and queues revealing a local path in the OS file manager (`Tx::reveal_path`).
    public mutating func revealPath(_ path: String) -> Result<Void, OpenPathError> {
        switch Self.validateLocalPath(path) {
        case .success(let checked):
            pathRequests.append(PathRequest(path: checked, action: .reveal))
            return .success(())
        case .failure(let err):
            return .failure(err)
        }
    }

    private static func validateLocalPath(_ path: String) -> Result<String, OpenPathError> {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.empty) }
        return OpenPathValidation.check(path)
    }

    /// Opens `url` in the system browser and delivers the async outcome to `onResult` (`Tx::open_url_then`).
    public mutating func openUrlThen<S>(
        _ url: String,
        sameTab: Bool = false,
        _ onResult: @escaping (_ state: inout S, _ result: Result<Void, OpenUrlError>, _ tx: inout Tx) -> Void
    ) throws {
        try enqueueURLThen(url, sameTab: sameTab, redactLogs: false, onResult)
    }

    public mutating func openUrlSameTabThen<S>(
        _ url: String,
        _ onResult: @escaping (_ state: inout S, _ result: Result<Void, OpenUrlError>, _ tx: inout Tx) -> Void
    ) throws {
        try openUrlThen(url, sameTab: true, onResult)
    }

    public mutating func openUrlRedactedThen<S>(
        _ url: String, sameTab: Bool = false,
        _ onResult: @escaping (_ state: inout S, _ result: Result<Void, OpenUrlError>, _ tx: inout Tx) -> Void
    ) throws {
        try enqueueURLThen(url, sameTab: sameTab, redactLogs: true, onResult)
    }

    public mutating func openUrlSameTabRedactedThen<S>(
        _ url: String,
        _ onResult: @escaping (_ state: inout S, _ result: Result<Void, OpenUrlError>, _ tx: inout Tx) -> Void
    ) throws {
        try openUrlRedactedThen(url, sameTab: true, onResult)
    }

    private mutating func enqueueURLThen<S>(
        _ url: String, sameTab: Bool, redactLogs: Bool,
        _ onResult: @escaping (_ state: inout S, _ result: Result<Void, OpenUrlError>, _ tx: inout Tx) -> Void
    ) throws {
        let normalized = sameTab ? try UrlOpener.checkSameTab(url) : try UrlOpener.validate(url)
        let link = OpenUrlRequest(url: normalized, sameTab: sameTab, redactLogs: redactLogs)
        openUrlThenRequests.append(TxOpenUrlThenRequest(link: link) { stateBox, result, tx in
            guard var typed = stateBox as? S else { return false }
            onResult(&typed, result, &tx)
            stateBox = typed
            return true
        })
    }

    /// Opens an asynchronous multi-file selection dialog (`Tx::open_files`).
    public mutating func openFiles<S>(
        _ options: FileDialogOptions = FileDialogOptions(),
        _ onAnswer: @escaping (_ state: inout S, _ result: FileDialogFilesResult, _ tx: inout Tx) -> Void
    ) {
        openFilesRequests.append(TxOpenFilesRequest(options: options) { stateBox, result, tx in
            guard var typed = stateBox as? S else { return false }
            onAnswer(&typed, result, &tx)
            stateBox = typed
            return true
        })
    }

    /// Copies a `Pixels` raster image to the system clipboard (`Tx::copy_image`).
    public mutating func copyImage(_ image: Pixels) {
        enqueueImage(.pixels(image), reply: nil)
    }

    /// Copies a `Pixels` raster image to the clipboard and delivers the outcome to `onResult` (`Tx::copy_image_then`).
    public mutating func copyImageThen<S>(
        _ image: Pixels,
        _ onResult: @escaping (_ state: inout S, _ result: Result<Void, CopyImageError>, _ tx: inout Tx) -> Void
    ) {
        enqueueImage(.pixels(image), then: onResult)
    }

    // MARK: - Fonts, Appearance & Window Requests (`el/tx/{appearance,window}.rs`)

    /// Return family names immediately. Only first registration schedules
    /// layout invalidation, even when an identical face arrives twice.
    @discardableResult
    public mutating func addFont(_ bytes: Data) -> [String] {
        let result = addFontChecked(bytes)
        if result.added { addedFonts.append(bytes) }
        return result.families
    }

    @discardableResult
    public mutating func addStaticFont(_ bytes: Data) -> [String] { addFont(bytes) }

    /// Overrides the preferred emoji font family (or resets to default with `nil`) (`Tx::set_emoji_family`).
    public mutating func setEmojiFamily(_ family: String?) {
        emojiFamilyOverride = .some(family)
    }

    /// Requests switching this window's color scheme (`.system`, `.light`, `.dark`) (`Tx::set_color_scheme`).
    public mutating func setColorScheme(_ scheme: ColorScheme) {
        colorSchemeRequest = scheme
    }

    /// Requests switching this window's behind-window backdrop material (`Tx::set_window_backdrop`).
    public mutating func setWindowBackdrop(_ backdrop: WindowBackdrop) {
        windowBackdropRequest = backdrop
    }

    /// Sets the anchor corner preserved by subsequent `resizeWindow` calls (`Tx::set_resize_anchor`).
    public mutating func setResizeAnchor(_ anchor: ResizeAnchor) {
        resizeAnchorRequest = anchor
    }

    /// Updates runtime minimum and maximum content size limits in points (`Tx::set_window_size_limits`).
    public mutating func setWindowSizeLimits(min: (Float, Float)? = nil, max: (Float, Float)? = nil) {
        let limits = WindowSizeLimits(min: min, max: max)
        windowSizeLimitsRequest = (min: limits.min, max: limits.max)
    }

    /// Locks or clears (`nil`) the window's content aspect ratio (`Tx::set_window_aspect_ratio`).
    public mutating func setWindowAspectRatio(_ ratio: (Float, Float)?) {
        windowAspectRatioRequest = .some(sanitizeAspectRatio(ratio))
    }

    /// Starts a native OS window drag-resize along `edge` (`Tx::drag_resize_window`).
    public mutating func dragResizeWindow(_ edge: ResizeEdge) {
        dragResizeWindowEdge = edge
    }

    /// Explicitly enters (`true`) or exits (`false`) native fullscreen (`Tx::set_full_screen`).
    public mutating func setFullScreen(_ fullScreen: Bool) {
        toggleFullScreenRequested = false
        setFullScreenRequest = fullScreen
    }

    /// Marks the window's document as edited / unsaved (macOS close-button dot, `Tx::set_document_edited`).
    public mutating func setDocumentEdited(_ edited: Bool) {
        documentEditedRequest = edited
    }

    /// Sets or clears (`nil`) the window's represented document path (macOS titlebar proxy icon, `Tx::set_represented_file`).
    public mutating func setRepresentedFile(_ path: URL?) {
        representedFileRequest = .some(path)
    }
}
