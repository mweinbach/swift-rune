import Foundation
import RuneMotion
#if canImport(CoreGraphics) && canImport(CoreText)
import CoreGraphics
import CoreText
#endif
#if os(Linux) && canImport(Glibc)
import Glibc
#endif

// MARK: - Thread-Local Rest Hooks (`crates/rune/src/runtime/rest.rs`)

/// Registry of thread-local cache rest callbacks invoked when a window rests (`register_thread_rest_hook`).
public enum RuntimeRestHooks {
    private final class HookBox: @unchecked Sendable {
        var hooks: [() -> Void] = []
    }

    private static let threadKey = "rune.runtime.restHooks"

    private static var box: HookBox {
        let locals = RuneExecutionContext.locals
        if let existing = locals[threadKey] as? HookBox {
            return existing
        }
        let created = HookBox()
        locals[threadKey] = created
        return created
    }

    public static func register(_ hook: @escaping () -> Void) {
        box.hooks.append(hook)
    }

    public static func runAll() {
        let list = box.hooks
        for hook in list {
            hook()
        }
    }

    /// Trims the C heap on glibc Linux when requested at rest (`trim_c_heap_at_rest`).
    public static func trimCHeapIfSupported() {
        #if os(Linux) && canImport(Glibc)
        _ = malloc_trim(0)
        #endif
    }
}

// MARK: - Window, Service & Lifecycle Runtime APIs (`runtime/window_requests.rs`, `runtime/api.rs`, `runtime/rest.rs`, `runtime/layout_seed.rs`)

extension Runtime {
    // MARK: Draining Wave 1A/1B `Tx` Requests (Coordinated with `rune-app-services`)

    /// Returns and clears queued `Tx.haptic` requests (`Runtime::take_haptics`).
    public func takeHaptics() -> [Haptic] {
        defer { sync2921.pendingHaptics.removeAll(keepingCapacity: true) }
        return sync2921.pendingHaptics
    }

    /// Returns and clears queued `Tx.openPath` / `Tx.revealPath` requests (`Runtime::take_path_requests`).
    public func takePathRequests() -> [PathRequest] {
        defer { sync2921.pendingPathRequests.removeAll(keepingCapacity: true) }
        return sync2921.pendingPathRequests
    }

    /// Returns and clears any pending drag-resize edge request (`Runtime::take_resize_action`).
    public func takeResizeAction() -> ResizeEdge? {
        defer { sync2921.pendingResizeAction = nil }
        return sync2921.pendingResizeAction
    }

    /// Returns and clears any pending runtime window min/max size limits update (`Runtime::take_window_size_limits`).
    public func takeWindowSizeLimits() -> (min: (Float, Float)?, max: (Float, Float)?)? {
        defer { sync2921.pendingWindowSizeLimits = nil }
        return sync2921.pendingWindowSizeLimits
    }

    /// Returns and clears any pending content aspect-ratio constraint update (`Runtime::take_window_aspect_ratio`).
    public func takeWindowAspectRatio() -> (Float, Float)?? {
        defer { sync2921.pendingWindowAspectRatio = nil }
        return sync2921.pendingWindowAspectRatio
    }

    /// Returns and clears any pending window color scheme request (`Runtime::take_color_scheme`).
    public func takeColorScheme() -> ColorScheme? {
        defer { sync2921.pendingColorScheme = nil }
        return sync2921.pendingColorScheme
    }

    /// Returns and clears any pending window backdrop request (`Runtime::take_window_backdrop`).
    public func takeWindowBackdrop() -> WindowBackdrop? {
        defer { sync2921.pendingWindowBackdrop = nil }
        return sync2921.pendingWindowBackdrop
    }

    /// Returns and clears any pending resize anchor request (`Runtime::take_resize_anchor`).
    public func takeResizeAnchor() -> ResizeAnchor? {
        defer { sync2921.pendingResizeAnchor = nil }
        return sync2921.pendingResizeAnchor
    }

    /// Returns and clears any pending fullscreen toggle request (`Runtime::take_set_full_screen`).
    public func takeSetFullScreen() -> Bool? {
        defer { sync2921.pendingSetFullScreen = nil }
        return sync2921.pendingSetFullScreen
    }

    /// Returns and clears any pending document-edited badge request (`Runtime::take_document_edited`).
    public func takeDocumentEdited() -> Bool? {
        defer { sync2921.pendingDocumentEdited = nil }
        return sync2921.pendingDocumentEdited
    }

    /// Returns and clears any pending represented-file URL request (`Runtime::take_represented_file`).
    public func takeRepresentedFile() -> URL?? {
        defer { sync2921.pendingRepresentedFile = nil }
        return sync2921.pendingRepresentedFile
    }

    /// Returns and clears any pending frame-presentation hold duration (`Runtime::take_hold_frame`).
    public func takeHoldFrame() -> Double? {
        defer { sync2921.pendingHoldFrameMaxSeconds = nil }
        return sync2921.pendingHoldFrameMaxSeconds
    }

    /// Returns and clears whether an urgent frame wake was requested (`Runtime::take_urgent_frame`).
    public func takeUrgentFrame() -> Bool {
        defer { sync2921.pendingUrgentFrame = false }
        return sync2921.pendingUrgentFrame
    }

    /// Drains and returns queued `Tx.openUrlThen` requests as `(id, url, sameTab)` tuples for the host to dispatch.
    /// Callbacks remain stored in flight until delivered via `resolveOpenUrlThen(_:result:at:)`.
    public func takeOpenUrlThen() -> [(id: UInt64, url: String, sameTab: Bool)] {
        defer { sync2921.queuedOpenUrlThen.removeAll(keepingCapacity: true) }
        return sync2921.queuedOpenUrlThen
    }

    /// Delivers the async result of a `Tx.openUrlThen` request back to its callback.
    @discardableResult
    public func resolveOpenUrlThen(_ id: UInt64, result: Result<Void, OpenUrlError>, at now: Double? = nil) -> Bool {
        sync2921.queuedOpenUrlThen.removeAll { $0.id == id }
        guard let request = sync2921.inFlightOpenUrlThen.removeValue(forKey: id) else { return false }
        let t = now ?? currentTime
        var tx = makeTx(at: t)
        var stateBox: Any = state
        if request.invoke(&stateBox, result, &tx), let updated = stateBox as? State {
            state = updated
        }
        applyTx(tx, at: t)
        return true
    }

    /// Drains and returns queued `Tx.openFiles` requests as `(id, options)` tuples.
    /// Callbacks remain stored in flight until delivered via `resolveOpenFiles(_:result:at:)`.
    public func takeOpenFiles() -> [(id: UInt64, options: FileDialogOptions)] {
        defer { sync2921.queuedOpenFiles.removeAll(keepingCapacity: true) }
        return sync2921.queuedOpenFiles
    }

    /// Delivers the async result of a `Tx.openFiles` multi-file picker back to its callback.
    @discardableResult
    public func resolveOpenFiles(_ id: UInt64, result: FileDialogFilesResult, at now: Double? = nil) -> Bool {
        sync2921.queuedOpenFiles.removeAll { $0.id == id }
        guard let request = sync2921.inFlightOpenFiles.removeValue(forKey: id) else { return false }
        let t = now ?? currentTime
        var tx = makeTx(at: t)
        var stateBox: Any = state
        if request.invoke(&stateBox, result, &tx), let updated = stateBox as? State {
            state = updated
        }
        applyTx(tx, at: t)
        return true
    }

    /// Whether a multi-file `Tx.openFiles` dialog request is currently queued or in flight.
    public func hasOpenFilesDialog() -> Bool {
        !sync2921.queuedOpenFiles.isEmpty || !sync2921.inFlightOpenFiles.isEmpty
    }

    /// Headless convenience resolving whichever multi-file (`Tx.openFiles`) or single-file
    /// dialog is currently open (`runtime/input/api.rs::resolve_file_dialog_files`).
    public func resolveFileDialogFiles(_ urls: [URL]?, at now: Double? = nil) throws {
        if let id = sync2921.queuedOpenFiles.first?.id ?? sync2921.inFlightOpenFiles.keys.min() {
            let res: FileDialogFilesResult = urls.map { .success($0.map(\.path)) } ?? .success(nil)
            _ = resolveOpenFiles(id, result: res, at: now)
            return
        }
        try resolveFileDialog(urls?.first)
    }

    /// Drains all Wave 1A/1B `Tx` requests into `sync2921` during `applyTxResolved`.
    internal func drainSync2921Tx(_ tx: Tx, at now: Double) {
        if tx.cancelPointerRequested {
            cancelPointer(at: now)
        }
        if !tx.stopScrollKeys.isEmpty {
            for key in tx.stopScrollKeys {
                stopScroll(key)
            }
        }
        if tx.requestPollRequested {
            sync2921.pendingPollRequested = true
            dirtyCommit(at: now, why: CommitWhy.poll)
        }
        if tx.requestUrgentFrameRequested {
            sync2921.pendingUrgentFrame = true
        }
        if let hold = tx.holdFrameMaxSeconds {
            sync2921.pendingHoldFrameMaxSeconds = max(sync2921.pendingHoldFrameMaxSeconds ?? 0, hold)
        }
        if !tx.hapticRequests.isEmpty {
            sync2921.pendingHaptics.append(contentsOf: tx.hapticRequests)
        }
        if !tx.pathRequests.isEmpty {
            sync2921.pendingPathRequests.append(contentsOf: tx.pathRequests)
        }
        if let scheme = tx.colorSchemeRequest {
            sync2921.pendingColorScheme = scheme
        }
        if let backdrop = tx.windowBackdropRequest {
            sync2921.pendingWindowBackdrop = backdrop
        }
        if let anchor = tx.resizeAnchorRequest {
            sync2921.pendingResizeAnchor = anchor
        }
        if let limits = tx.windowSizeLimitsRequest {
            sync2921.pendingWindowSizeLimits = limits
        }
        if let ratio = tx.windowAspectRatioRequest {
            sync2921.pendingWindowAspectRatio = ratio
        }
        if let edge = tx.dragResizeWindowEdge {
            sync2921.pendingResizeAction = edge
        }
        if let fs = tx.setFullScreenRequest {
            sync2921.pendingSetFullScreen = fs
        }
        if let edited = tx.documentEditedRequest {
            sync2921.pendingDocumentEdited = edited
        }
        if let file = tx.representedFileRequest {
            sync2921.pendingRepresentedFile = file
        }
        if !tx.openUrlThenRequests.isEmpty {
            for req in tx.openUrlThenRequests {
                let id = sync2921.nextOpenUrlThenId
                sync2921.nextOpenUrlThenId &+= 1
                sync2921.queuedOpenUrlThen.append((id: id, url: req.url, sameTab: req.sameTab))
                sync2921.inFlightOpenUrlThen[id] = req
            }
        }
        if !tx.openFilesRequests.isEmpty {
            for req in tx.openFilesRequests {
                let id = sync2921.nextOpenFilesId
                sync2921.nextOpenFilesId &+= 1
                sync2921.queuedOpenFiles.append((id: id, options: req.options))
                sync2921.inFlightOpenFiles[id] = req
            }
        }
        if !tx.addedFonts.isEmpty {
            for bytes in tx.addedFonts {
                _ = addFont(bytes)
            }
        }
        if let emojiOverride = tx.emojiFamilyOverride {
            setEmojiFamily(emojiOverride)
        }
        if let fmr = tx.fieldMenuResolution, fmr.resolved {
            applyFieldMenuResolution(fmr.picked, at: now)
        }
        if let dropOp = tx.dropOperationOverride {
            sync2921.lastDropOperationOverride = dropOp
        }
        if let dropDesc = tx.dropDescriptionOverride {
            sync2921.lastDropDescriptionOverride = dropDesc
        }
    }

    // MARK: Safe Area, Font Registration, Emoji Family & Wheel Config

    /// Sets window safe-area insets `(top, right, bottom, left)` in logical points (`Runtime::set_safe_area`).
    public func setSafeArea(top: Float = 0, right: Float = 0, bottom: Float = 0, left: Float = 0) {
        let next = SIMD4<Float>(
            top.isFinite ? max(0, top) : 0,
            right.isFinite ? max(0, right) : 0,
            bottom.isFinite ? max(0, bottom) : 0,
            left.isFinite ? max(0, left) : 0
        )
        _ = setSafeAreaInsets(next)
    }

    /// Current safe-area insets `[top, right, bottom, left]` in window points.
    public var safeArea: [Float] {
        let s = cxSettings.safeAreaInsets
        return [s[0], s[1], s[2], s[3]]
    }

    /// Registers an in-memory font payload and invalidates layout if families were registered (`Runtime::add_font`).
    @discardableResult
    public func addFont(_ bytes: Data) -> [String] {
        guard !bytes.isEmpty else { return [] }
        sync2921.pendingAddedFonts.append(bytes)
        var families: [String] = []
        #if canImport(CoreGraphics) && canImport(CoreText)
        let cfData = bytes as CFData
        if let descs = CTFontManagerCreateFontDescriptorsFromData(cfData) as? [CTFontDescriptor] {
            for desc in descs {
                if let name = CTFontDescriptorCopyAttribute(desc, kCTFontFamilyNameAttribute) as? String,
                   !families.contains(name) {
                    families.append(name)
                }
            }
        }
        if let provider = CGDataProvider(data: cfData), let cgFont = CGFont(provider) {
            _ = CTFontManagerRegisterGraphicsFont(cgFont, nil)
        }
        #endif
        invalidateFontFamilyLayout(at: currentTime)
        return families
    }

    /// Overrides the preferred emoji font family for this window (`Runtime::set_emoji_family`).
    public func setEmojiFamily(_ family: String?) {
        sync2921.pendingEmojiFamily = .some(family)
        invalidateFontFamilyLayout(at: currentTime)
    }

    /// Configures per-runtime wheel line step in points (`Runtime::set_wheel_line`).
    public func setWheelLine(_ points: Float?) {
        sync2921.wheelLinePoints = points.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
    }

    /// Configures per-runtime notched wheel easing (`Runtime::set_wheel_glide`).
    public func setWheelGlide(_ enabled: Bool?) {
        sync2921.wheelGlideOverride = enabled
    }

    /// Enables or disables hardware media key delivery (`Runtime::set_media_keys`).
    public func setMediaKeys(_ enabled: Bool) {
        sync2921.mediaKeysEnabled = enabled
    }

    public var mediaKeysEnabled: Bool {
        sync2921.mediaKeysEnabled
    }

    // MARK: Explicit Input Controls (`Runtime::cancel_pointer`, `key_with`, `physical_key_input`)

    /// Cancels any active pointer press, drag, edge-drag, or pointer-lock session without firing clicks (`Runtime::cancel_pointer`).
    public func cancelPointer(at now: Double? = nil) {
        let t = now ?? currentTime
        _ = releasePointerLock()
        cancelActiveEdgeDrag(at: t)
        if let drag = activeDrag {
            activeDrag = nil
            if let idx = nodeByPath[drag.path] {
                let node = flatNodes[idx]
                if let onDrag = node.el.handlers.onDrag {
                    let cancelledDrag = Drag(
                        window: pointerPosition,
                        local: drag.startLocal,
                        delta: .zero,
                        startLocal: drag.startLocal,
                        size: Vec2(node.targetRect.width, node.targetRect.height),
                        clicks: drag.clicks,
                        mods: drag.mods,
                        phase: .up,
                        isCancelled: true,
                        direction: node.flow == .rtl ? .rtl : .ltr
                    )
                    var tx = makeTx(at: t, mods: drag.mods)
                    onDrag(&state, cancelledDrag, &tx)
                    applyTx(tx, at: t)
                }
            }
        }
        pressedPath = nil
        primaryPointerHeld = false
        sync2921.activePressPointForTx = nil
        sync2921.activeTouches.removeAll(keepingCapacity: true)
        sync2921.touchMultiPhase = .idle
        dirtyCommit(at: t, why: CommitWhy.input)
    }

    /// Delivers a keyboard event with an explicit physical key code (`Runtime::key_with`).
    @discardableResult
    public func keyWith(_ event: KeyEvent, physical: PhysicalKeyCode?, isRepeat: Bool = false, at now: Double = 0) -> Bool {
        let prev = currentPhysicalKey
        currentPhysicalKey = physical
        defer { currentPhysicalKey = prev }
        return keyDown(event, isRepeat: isRepeat, at: now)
    }

    /// Delivers a physical key transition (`Runtime::physical_key_input`).
    @discardableResult
    public func physicalKeyInput(
        physical: PhysicalKeyCode,
        key: Key,
        mods: Mods = .none,
        pressed: Bool = true,
        isRepeat: Bool = false,
        at now: Double = 0
    ) -> Bool {
        let ev = KeyEvent(key: key, mods: mods)
        if pressed {
            return keyWith(ev, physical: physical, isRepeat: isRepeat, at: now)
        } else {
            let prev = currentPhysicalKey
            currentPhysicalKey = physical
            defer { currentPhysicalKey = prev }
            return keyUp(ev, at: now)
        }
    }

    // MARK: Scroll Stop (`Tx.stopScroll`) & Matched Handovers (`Runtime::matched_handovers`)

    /// Immediately stops momentum or glide scrolling on viewport matching `key` (`Tx::stop_scroll`).
    public func stopScroll(_ key: String) {
        guard let idx = flatNodes.firstIndex(where: { selectsElementSelector(key, path: $0.path, key: $0.key) }) else {
            return
        }
        let path = flatNodes[idx].path
        let cur = scrollOffsets[path] ?? .zero
        let nid = NodeId.hash("scroll:" + path)
        cancelWheelGlides(for: path, vertical: true, horizontal: true)
        scrollStore.snap(nid, Props.SCROLL, to: cur)
        scrollGlidingPaths.remove(path)
        scrollOffsetAims.removeValue(forKey: path)
        updateScrollMode(forPath: path, event: .rest)
        sync2921.scrollSources[path] = .direct
    }

    /// Matched-geometry handovers recorded on the most recent commit (`Runtime::matched_handovers`).
    public func matchedHandovers() -> [MatchedHandover] {
        sync2921.lastMatchedHandovers
    }

    /// Captures any new handovers completed inside `scene` into `sync2921.lastMatchedHandovers`
    /// and retains raw `Handover` entries for `MotionGateRunner` / `ToolingTraceWriter`.
    internal func drainSceneMatchedHandovers() {
        let raw = scene.takeHandovers()
        sync2921.pendingRawHandovers = raw
        if raw.isEmpty {
            sync2921.lastMatchedHandovers.removeAll(keepingCapacity: true)
            return
        }
        sync2921.lastMatchedHandovers = raw.map { h in
            let fromPath = elementPath(h.from)?.path ?? "\(h.from.rawValue)"
            let toPath = elementPath(h.to)?.path ?? "\(h.to.rawValue)"
            return MatchedHandover(
                from: fromPath,
                to: toPath,
                fromRect: [h.start.left, h.start.top, h.start.width, h.start.height],
                toRect: [h.end.left, h.end.top, h.end.width, h.end.height]
            )
        }
    }

    /// Consumes raw `Handover` entries captured from the most recent commit (plus any un-drained
    /// scene handovers), allowing `MotionGateRunner` and `ToolingTraceWriter` to coexist with
    /// `Runtime.matchedHandovers()`.
    internal func takeRawMatchedHandovers() -> [Handover] {
        let extra = scene.takeHandovers()
        if sync2921.pendingRawHandovers.isEmpty {
            return extra
        }
        var out = sync2921.pendingRawHandovers
        sync2921.pendingRawHandovers.removeAll(keepingCapacity: true)
        if !extra.isEmpty {
            out.append(contentsOf: extra)
        }
        return out
    }

    // MARK: Rest-Time Memory Release, `trimHeapAtRest`, `settleReady` & `LayoutSeed`

    /// Opts this runtime in to releasing unused scene/memo/scratch buffers at rest (`App::trim_heap_at_rest`).
    public var trimHeapAtRest: Bool {
        get { sync2921.trimHeapAtRest }
        set { sync2921.trimHeapAtRest = newValue }
    }

    /// Opts this runtime in to trimming the C allocator heap at rest on Linux (`App::trim_c_heap_at_rest`).
    public var trimCHeapAtRest: Bool {
        get { sync2921.trimCHeapAtRest }
        set { sync2921.trimCHeapAtRest = newValue }
    }

    /// Whether the first settled frame marks the app ready (`App::settle_ready`).
    public var settleReady: Bool {
        get { sync2921.settleReady }
        set { sync2921.settleReady = newValue }
    }

    /// Releases unused scene slots, memo scratch buffers, and companion caches at rest (`Runtime::rest` companion).
    internal func runSync2921RestTrim() {
        scene.shrinkToLive()
        RuntimeRestHooks.runAll()
        if sync2921.trimCHeapAtRest || sync2921.trimHeapAtRest {
            RuntimeRestHooks.trimCHeapIfSupported()
        }
    }

    /// Snapshot of current layout reads suitable for seeding the next launch's first frame (`Runtime::layout_seed`).
    public func layoutSeed() -> LayoutSeed? {
        guard !layoutSeen.isEmpty else { return nil }
        var rects: [String: [Float]?] = [:]
        for (k, r) in layoutSeen.rects {
            rects[k] = r
        }
        guard !rects.isEmpty else { return nil }
        return LayoutSeed(
            viewport: [viewport.x, viewport.y],
            scale: pixelScale,
            zoom: zoom(),
            rects: rects
        )
    }

    /// The first commit's settled layout seed (`Runtime::first_layout_seed`).
    public var firstLayoutSeed: LayoutSeed? {
        sync2921.firstLayoutSeed
    }

    /// Offers a persisted `LayoutSeed` before the first commit so the first view builds only once (`Runtime::offer_layout_seed`).
    public func offerLayoutSeed(_ seed: LayoutSeed) {
        guard viewCommitCount == 0 else { return }
        switch sync2921.layoutSeedStatus {
        case .none, .offered:
            sync2921.layoutSeedStatus = .offered(seed)
        case .given, .checked:
            break
        }
    }

    /// Applies an offered `LayoutSeed` on commit 1 (before first layout settles) if viewport, scale,
    /// and zoom match (`layout_seed.rs:seed_layout_reads`).
    internal func applyOfferedLayoutSeedIfNeeded() -> Bool {
        guard viewCommitCount <= 1 else { return false }
        switch sync2921.layoutSeedStatus {
        case .given:
            return true
        case .offered(let seed):
            sync2921.layoutSeedStatus = .none
            if seed.zoom.isFinite && seed.zoom > 0.05 && seed.zoom <= 8.0
                && abs(seed.zoom - cxSettings.zoomState.k) > 1e-5 {
                let prevWhy = commitWhyPending
                cxSettings.zoomState.k = seed.zoom
                let (zVp, zScale) = cxSettings.zoomState.view()
                cxSettings.isApplyingZoom = true
                viewport = zVp
                pixelScale = zScale
                cxSettings.isApplyingZoom = false
                needsCommit = false
                commitWhyPending = prevWhy
            }
            let fits = abs(seed.scale - pixelScale) < 1e-4
                && seed.viewport.count == 2
                && abs(seed.viewport[0] - viewport.x) < 0.01
                && abs(seed.viewport[1] - viewport.y) < 0.01
            guard fits, !seed.rects.isEmpty else { return false }
            for (k, r) in seed.rects {
                layoutSeen.rects[k] = r
            }
            sync2921.offeredSeedRects = seed.rects
            sync2921.layoutSeedStatus = .given
            return true
        case .none, .checked:
            return false
        }
    }

    /// Marks whether the first commit's layout agreed with the offered seed (`seed_checked`).
    internal func finishLayoutSeedCheck(held: Bool) {
        if case .given = sync2921.layoutSeedStatus {
            sync2921.layoutSeedStatus = .checked
            LaunchMarks.mark(held ? "layout.seed.held" : "layout.seed.moved")
        }
        sync2921.offeredSeedRects = nil
        if viewCommitCount <= 1, sync2921.firstLayoutSeed == nil, let seed = layoutSeed() {
            sync2921.firstLayoutSeed = seed
        }
    }
}
