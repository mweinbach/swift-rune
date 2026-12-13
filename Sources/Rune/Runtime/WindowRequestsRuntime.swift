import Foundation
import RuneMotion
#if canImport(CoreGraphics) && canImport(CoreText)
import CoreGraphics
import CoreText
#endif
#if os(Linux) && canImport(Glibc)
import CRuneLinux
#endif

/// Tracks the value native creation should use as well as any unapplied
/// change. A pending change can be cancelled by returning to the value the
/// host already shows. For optional values, an explicit clear is a change.
enum WindowLatch<Value: Equatable> {
    case unset
    case applied(Value)
    case pending(applied: Value?, next: Value)

    mutating func seed(_ value: Value) {
        if case .unset = self { self = .applied(value) }
    }

    mutating func set(_ value: Value) {
        let applied: Value?
        switch self {
        case .unset: applied = nil
        case .applied(let previous): applied = .some(previous)
        case .pending(let previous, _): applied = previous
        }
        if let applied, applied == value {
            self = .applied(applied)
        } else {
            self = .pending(applied: applied, next: value)
        }
    }

    var current: Value? {
        switch self {
        case .unset: nil
        case .applied(let value), .pending(_, let value): .some(value)
        }
    }

    mutating func takeChange() -> Value? {
        guard case .pending(_, let next) = self else { return nil }
        self = .applied(next)
        return .some(next)
    }

    mutating func markApplied() {
        _ = takeChange()
    }
}

// MARK: - Thread-Local Rest Hooks (`crates/rune/src/runtime/rest.rs`)

/// Registry of thread-local cache rest callbacks invoked when a window rests (`register_thread_rest_hook`).
public enum RuntimeRestHooks {
    private final class HookBox: @unchecked Sendable {
        var hooks: [(id: UUID, shared: Bool, fn: () -> Void)] = []
        var running = false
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

    /// Called when a runtime rests, including while another window still draws.
    @discardableResult
    public static func register(_ hook: @escaping () -> Void) -> UUID {
        register(shared: false, hook)
    }

    /// A shared cache must wait until every window on this thread has rested.
    @discardableResult
    public static func register(shared: Bool, _ hook: @escaping () -> Void) -> UUID {
        let id = UUID()
        box.hooks.append((id: id, shared: shared, fn: hook))
        return id
    }

    public static func unregister(_ id: UUID) {
        box.hooks.removeAll { $0.id == id }
    }

    public static func runAll() {
        run(includingShared: true)
    }

    internal static func run(includingShared: Bool) {
        let current = box
        guard !current.running else { return }
        current.running = true
        defer { current.running = false }
        for entry in current.hooks where includingShared || !entry.shared {
            entry.fn()
        }
    }

    /// Trims the C heap on glibc Linux when requested at rest (`trim_c_heap_at_rest`).
    public static func trimCHeapIfSupported() {
        #if os(Linux) && canImport(Glibc)
        _ = rune_linux_heap_trim()
        #endif
    }
}

// MARK: - Window, Service & Lifecycle Runtime APIs (`runtime/window_requests.rs`, `runtime/api.rs`, `runtime/rest.rs`, `runtime/layout_seed.rs`)

extension Runtime {
    // MARK: Draining Wave 1A/1B `Tx` Requests (Coordinated with `rune-app-services`)

    /// Returns and clears queued `Tx.haptic` requests (`Runtime::take_haptics`).
    public func takeHaptics() -> [Haptic] {
        sync2921.pendingHaptics.take()
    }

    /// Returns and clears queued `Tx.openPath` / `Tx.revealPath` requests (`Runtime::take_path_requests`).
    public func takePathRequests() -> [PathRequest] {
        guard !OffscreenScope.dialogsSuppressed else { return [] }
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
        sync2921.documentEdited.takeChange()
    }

    /// Returns and clears any pending represented-file URL request (`Runtime::take_represented_file`).
    public func takeRepresentedFile() -> URL?? {
        sync2921.representedFile.takeChange()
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
        takeOpenUrlThenRequests().map { ($0.id, $0.link.url, $0.link.sameTab) }
    }

    /// Drains requests with their logging policy intact. Resolve each callback once by ID.
    public func takeOpenUrlThenRequests() -> [(id: UInt64, link: OpenUrlRequest)] {
        guard !OffscreenScope.dialogsSuppressed else { return [] }
        defer { sync2921.queuedOpenUrlThen.removeAll(keepingCapacity: true) }
        return sync2921.queuedOpenUrlThen
    }

    /// Delivers the async result of a `Tx.openUrlThen` request back to its callback.
    @discardableResult
    public func resolveOpenUrlThen(_ id: UInt64, result: Result<Void, OpenUrlError>, at now: Double? = nil) -> Bool {
        guard id != 0, let request = sync2921.inFlightOpenUrlThen.removeValue(forKey: id) else { return false }
        sync2921.queuedOpenUrlThen.removeAll { $0.id == id }
        var answered = false
        withErasedState({ state, tx in
            answered = request.invoke(&state, result, &tx)
        }, at: now ?? currentTime)
        if answered { waker.wake() }
        return answered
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
        // Consume the ID before invoking user code. The same erased callback
        // scope as single-file answers handles page state and panic rollback.
        withErasedState({ state, tx in
            _ = request.invoke(&state, result, &tx)
        }, at: now ?? currentTime)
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
        guard let pending = fileDialog else { throw FileDialogError("no file dialog is open") }
        finishFileDialog(pending.id, .success(.urls(urls)))
    }

    /// Drains all Wave 1A/1B `Tx` requests into `sync2921` during `applyTxResolved`.
    internal func drainSync2921Tx(_ tx: Tx, at now: Double) {
        applyWindowInput(tx)
        if tx.cancelPointerRequested {
            cancelPointer(at: now)
        }
        if tx.requestPollRequested {
            // A follow-up poll, not a commit: only a poll that reports a change commits, so a
            // pending `Tx.liveOnly` check stays armed until it answers (4e7faa49d).
            noteRequestedPoll()
        }
        if tx.requestUrgentFrameRequested {
            sync2921.pendingUrgentFrame = true
        }
        if tx.coldTrimRequested { companions.requestColdTrim() }
        if let hold = tx.holdFrameMaxSeconds {
            sync2921.pendingHoldFrameMaxSeconds = mergeHoldDuration(current: sync2921.pendingHoldFrameMaxSeconds, asked: hold)
        }
        if !tx.hapticRequests.isEmpty {
            sync2921.pendingHaptics.push(tx.hapticRequests, at: now)
        }
        if !tx.pathRequests.isEmpty, !OffscreenScope.dialogsSuppressed {
            sync2921.pendingPathRequests.append(contentsOf: tx.pathRequests)
        }
        if let scheme = tx.colorSchemeRequest {
            setColorScheme(scheme)
            sync2921.pendingColorScheme = scheme
        }
        if let opacity = tx.runtimeActions["windowOpacity"] as? Float {
            let spring = WindowOpacityRequest.resolveSpring(
                snaps: tx.settleRequested, reducedMotion: reducedMotion,
                motion: tx.motionSpringRequest, colorMotion: tx.colorMotionSpring
            )
            windowEffects.pendingOpacity = WindowOpacityRequest(opacity, spring: spring)
        }
        if let transparent = tx.runtimeActions["windowTransparent"] as? Bool {
            windowEffects.pendingTransparent = transparent
        }
        if let backdrop = tx.windowBackdropRequest {
            sync2921.pendingWindowBackdrop = backdrop
        }
        if let anchor = tx.resizeAnchorRequest {
            fitWindowState.anchor = anchor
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
            toggleFullScreenRequested = false
            sync2921.pendingSetFullScreen = fs
        } else if tx.toggleFullScreenRequested || tx.isToggleFullScreenRequested {
            sync2921.pendingSetFullScreen = nil
            toggleFullScreenRequested = true
        }
        if let edited = tx.documentEditedRequest {
            sync2921.documentEdited.set(edited)
        }
        if let file = tx.representedFileRequest {
            sync2921.representedFile.set(file)
        }
        if let mode = tx.pointerModeSet {
            setPointerMode(mode, at: now)
        }
        applyPageRequests(tx)
        claimUrlScheme(tx)
        for req in tx.openUrlThenRequests {
            if OffscreenScope.dialogsSuppressed {
                if req.expectsReply { offscreenRequests.links.append(req) }
                else { offscreenRequests.refusedLink = true }
                continue
            }
            if urlOpener.headless && !req.expectsReply {
                _ = try? urlOpener.openValidated(req.link)
                continue
            }
            // A single ordered stream for native dispatch. Zero never identifies a callback.
            var id: UInt64 = 0
            if req.expectsReply {
                repeat {
                    id = sync2921.nextOpenUrlThenId
                    sync2921.nextOpenUrlThenId &+= 1
                } while id == 0 || sync2921.inFlightOpenUrlThen[id] != nil
                sync2921.inFlightOpenUrlThen[id] = req
            }
            sync2921.queuedOpenUrlThen.append((id: id, link: req.link))
        }
        if !tx.openFilesRequests.isEmpty && OffscreenScope.dialogsSuppressed {
            for request in tx.openFilesRequests { refuseOffscreenOpenFiles(request) }
        } else if !tx.openFilesRequests.isEmpty {
            for req in tx.openFilesRequests {
                let id = sync2921.nextOpenFilesId
                sync2921.nextOpenFilesId &+= 1
                sync2921.queuedOpenFiles.append((id: id, options: req.options))
                sync2921.inFlightOpenFiles[id] = req
            }
            // A native panel can be at rest or hidden. Its presenter runs
            // on the next host wake, even for an update that skipped a frame.
            if nativeOverlay { waker.wake() }
        }
        if !tx.addedFonts.isEmpty, textSystem.followFullFaces() {
            invalidateFontFamilyLayout(at: now)
        }
        if let emojiOverride = tx.emojiFamilyOverride {
            setEmojiFamily(emojiOverride)
        }
        if let fmr = tx.fieldMenuResolution, fmr.resolved {
            applyFieldMenuResolution(fmr.picked, at: now, token: tx.runtimeActions["fieldMenu.token"] as? UInt64)
        }
        if let dropOp = tx.dropOperationOverride {
            sync2921.lastDropOperationOverride = dropOp
        }
        if let dropDesc = tx.dropDescriptionOverride {
            sync2921.lastDropDescriptionOverride = dropDesc
        }
        latchKeepAwake(tx)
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
        let result = addFontChecked(bytes)
        if result.added, textSystem.followFullFaces() { invalidateFontFamilyLayout(at: currentTime) }
        return result.families
    }

    @discardableResult
    public func addStaticFont(_ bytes: Data) -> [String] { addFont(bytes) }

    /// Overrides the preferred emoji font family for this window (`Runtime::set_emoji_family`).
    public func setEmojiFamily(_ family: String?) {
        let changed = textSystem.isIsolated
            ? textSystem.setEmojiFamily(family) : textSystem.chooseWindowEmojiFamily(family)
        if changed { invalidateFontFamilyLayout(at: currentTime) }
    }

    /// The family's CSS name, or nil for the platform's default emoji fallback.
    public var emojiFamily: String? { textSystem.emojiFamily }

    public var wheelLine: Float? { sync2921.wheelLinePoints }

    /// Configures per-runtime wheel line step in points (`Runtime::set_wheel_line`).
    public func setWheelLine(_ points: Float?) {
        sync2921.wheelLinePoints = points.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
    }

    /// Configures per-runtime notched wheel easing (`Runtime::set_wheel_glide`).
    /// Passing `nil` restores the default enabled state.
    public func setWheelGlide(_ enabled: Bool?) {
        setWheelGlide(enabled ?? true)
    }

    /// Enables or disables hardware media key delivery (`Runtime::set_media_keys`).
    public func setMediaKeys(_ enabled: Bool) {
        sync2921.mediaKeysEnabled = enabled
    }

    public var mediaKeysEnabled: Bool {
        sync2921.mediaKeysEnabled
    }

    // MARK: Explicit Input Controls (`key_with`, `physical_key_input`)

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
        physicalKeyInput(.key(key: physical, mods: mods, pressed: pressed, repeat: isRepeat),
                         key: KeyEvent(key: key, mods: mods), at: now)
    }

    /// Offer a physical key, then route its logical equivalent only if the
    /// physical handler declined. The unmodified character follows both offers.
    @discardableResult
    public func physicalKeyInput(
        _ event: PhysicalInput, key: KeyEvent, base: Character? = nil, at now: Double = 0
    ) -> Bool {
        physicalInput(event, fallbackKey: key, baseChar: base, at: now)
    }

    // MARK: Scroll Stop (`Tx.stopScroll`) & Matched Handovers (`Runtime::matched_handovers`)

    /// Immediately stops momentum or glide scrolling on viewport matching `key` (`Tx::stop_scroll`).
    public func stopScroll(_ key: String) {
        guard let idx = scrollViewportForOffset(key: key, x: 0, y: 0) else { return }
        stopScrollPath(flatNodes[idx].path)
    }

    internal func stopScrollPath(_ path: String) {
        scrollRequestsState.stepStop(viewport: path)
        if let index = nodeByPath[path] { pixelSnapGlides.snapRigid(flatNodes[index].nodeId) }
        let cur = scrollOffsets[path] ?? .zero
        let nid = NodeId.hash("scroll:" + path)
        interruptScrollCoastForOffsetRequest(path: path, x: true, y: true)
        cancelWheelGlides(for: path, vertical: true, horizontal: true)
        scrollStore.snap(nid, Props.SCROLL, to: cur)
        scrollGlidingPaths.remove(path)
        scrollCommands.bottomGlides.remove(path)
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
        pickCandidates.trim()
        scene.shrinkToLive()
        retainedLayout.trim(idleRest: true)
        retainedRegions.trimUnused(idleRest: true)
        trimAccessibilityStorage()
        recentVirtuals.clear()
        layoutSeen.rest()
        memo.rest()
        trimCompanionScratch(idleRest: true)
        syncCommitGauges()
        companions.notify(runtime: runtimeId, generation: commitCount, resting: true)
        scheduleHeapTrimIfRequested()
    }

    /// Only native desktop windows persist layout reads. The first settled
    /// seed never changes, so consuming the keeper also guards reentrancy.
    internal func keepFirstLayout() {
        guard let seed = firstLayoutSeed, let keep = sync2921.layoutSeedKeeper else { return }
        sync2921.layoutSeedKeeper = nil
        keep(seed)
    }

    /// Snapshot of current layout reads suitable for seeding the next launch's first frame (`Runtime::layout_seed`).
    public func layoutSeed() -> LayoutSeed? {
        guard !layoutSeen.isEmpty else { return nil }
        var rects: [String: [Float]?] = [:]
        for (k, r) in layoutSeen.rects where layoutSeen.isRectInLastReads(k) {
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
        guard commitCount == 0 else { return }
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
        guard commitCount == 0 else { return false }
        switch sync2921.layoutSeedStatus {
        case .given:
            return true
        case .offered(let seed):
            sync2921.layoutSeedStatus = .none
            let zoom = ZoomState.clamp(seed.zoom)
            if zoom != cxSettings.zoomState.k {
                let prevWhy = commitWhyPending
                cxSettings.zoomState.k = zoom
                let (zVp, zScale) = cxSettings.zoomState.view()
                cxSettings.isApplyingZoom = true
                viewport = zVp
                pixelScale = zScale
                cxSettings.isApplyingZoom = false
                needsCommit = false
                commitWhyPending = prevWhy
            }
            let fits = seed.scale == pixelScale
                && seed.viewport.count == 2
                && abs(seed.viewport[0] - viewport.x) < 0.01
                && abs(seed.viewport[1] - viewport.y) < 0.01
            // Rust's LayoutSeed stores fixed [f32; 4] rects. Reject a
            // malformed saved array before Cx.layout can hand it to a view.
            guard fits, !seed.rects.isEmpty, seed.rects.values.allSatisfy({ rect in
                guard let rect else { return true }
                return rect.count == 4 && rect.allSatisfy(\.isFinite)
            }) else { return false }
            for (k, r) in seed.rects {
                layoutSeen.rects[k] = r
            }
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
    }
}
