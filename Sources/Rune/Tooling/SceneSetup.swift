import Foundation

// `rune::scene_hover`, `rune::scene_focus` and `--script` `focus_key` (upstream `da870c76f`:
// `crates/rune/src/lib.rs`, `runtime/frame.rs`, `runtime/motion/timer_wake.rs`).

/// Hover and keyboard focus recorded during a scene function (`AppSpec.scenes`, the initial
/// state, `AppSpec.setup`, or a Playground story) via `sceneHover(_:)` and `sceneFocus(_:ring:)`,
/// applied after initial layout and before snapshot capture (`rune::SceneSetup`).
public struct SceneSetup: Sendable, Equatable {
    /// The element key whose shown centre the pointer starts over.
    public var hover: String?
    /// The element key that starts focused, and whether its focus ring shows.
    public var focus: (key: String, ring: Bool)?

    public init(hover: String? = nil, focus: (key: String, ring: Bool)? = nil) {
        self.hover = hover
        self.focus = focus
    }

    /// Neither hover nor focus was recorded (`SceneSetup::is_empty`).
    public var isEmpty: Bool { hover == nil && focus == nil }

    /// A later setup's hover and focus replace this one's (`SceneSetup::merge`).
    public mutating func merge(_ other: SceneSetup) {
        if other.hover != nil { hover = other.hover }
        if other.focus != nil { focus = other.focus }
    }

    public static func == (lhs: SceneSetup, rhs: SceneSetup) -> Bool {
        lhs.hover == rhs.hover && lhs.focus?.key == rhs.focus?.key && lhs.focus?.ring == rhs.focus?.ring
    }
}

/// The thread's scene-setup buffer (`thread_local! SCENE_SETUP`).
internal enum SceneSetupBuffer {
    private static let key = "rune.sceneSetup.current"

    // Each capture owns a fresh reference. Detach the reference before
    // releasing its views so even a reentrant deinit sees no active scope.
    private static let windowsKey = "rune.sceneSetup.windows"

    final class Windows: NSObject {
        var specs: [Any] = []
    }

    static var windows: Windows? {
        get { Thread.current.threadDictionary[windowsKey] as? Windows }
        set {
            if let newValue { Thread.current.threadDictionary[windowsKey] = newValue }
            else { Thread.current.threadDictionary.removeObject(forKey: windowsKey) }
        }
    }

    static var current: SceneSetup {
        get { (Thread.current.threadDictionary[key] as? SceneSetupBox)?.setup ?? SceneSetup() }
        set { Thread.current.threadDictionary[key] = SceneSetupBox(newValue) }
    }

    private final class SceneSetupBox: NSObject {
        let setup: SceneSetup
        init(_ setup: SceneSetup) { self.setup = setup }
    }
}

/// Places the pointer at the shown centre of the element keyed `key` once the scene lays out,
/// settling hover tracks, hover groups and `onHoverChange` before frame 0 renders or snaps
/// (`rune::scene_hover`).
///
/// Callable from scene functions (`AppSpec.scenes`, Playground stories), the initial state and
/// `AppSpec.setup`; a later call replaces an earlier one. Does nothing if no shown element
/// matches `key`.
public func sceneHover(_ key: String) {
    var setup = SceneSetupBuffer.current
    setup.hover = key
    SceneSetupBuffer.current = setup
}

/// Focuses the element keyed `key` (or its first focusable child or inline link, as `Tx.focus`)
/// once the scene lays out, showing its focus ring when `ring` is `true` (`rune::scene_focus`).
///
/// Callable from scene functions (`AppSpec.scenes`, Playground stories), the initial state and
/// `AppSpec.setup`; a later call replaces an earlier one. Does nothing if no shown, focusable
/// element matches `key`.
public func sceneFocus(_ key: String, ring: Bool) {
    var setup = SceneSetupBuffer.current
    setup.focus = (key, ring)
    SceneSetupBuffer.current = setup
}

/// Register a secondary window sharing the host's model before the first
/// frame. A scene, app initializer, or setup hook can make this window
/// selectable with `--scene <name> --window <key>`. Playground stories, browser
/// hosts, and calls outside those scopes discard the request.
public func sceneWindow<State>(_ spec: SharedWindowSpec<State>) {
    #if !os(WASI)
    SceneSetupBuffer.windows?.specs.append(spec)
    #endif
}

internal func downcastSceneWindows<State>(_ raw: [Any], as: State.Type) -> [SharedWindowSpec<State>] {
    raw.compactMap { value in
        if let spec = value as? SharedWindowSpec<State> { return spec }
        #if DEBUG && !os(WASI)
        FileHandle.standardError.write(Data("rune: scene_window state type mismatch (expected \(State.self))\n".utf8))
        #endif
        return nil
    }
}

internal func withSceneSetupWindows<T>(
    retainingWindows: Bool = true, _ body: () throws -> T
) rethrows -> (T, SceneSetup, [Any]) {
    let previous = SceneSetupBuffer.current
    let outer = SceneSetupBuffer.windows
    let scope = SceneSetupBuffer.Windows()
    SceneSetupBuffer.current = SceneSetup()
    SceneSetupBuffer.windows = scope
    defer {
        SceneSetupBuffer.windows = nil
        scope.specs.removeAll()
        SceneSetupBuffer.current = previous
        SceneSetupBuffer.windows = outer
    }
    let out = try body()
    return (out, SceneSetupBuffer.current, retainingWindows ? scope.specs : [])
}

/// Runs `body` (a scene function, initial state, `setup`, or Playground story) with a fresh scene
/// setup buffer and returns its result alongside any `sceneHover` / `sceneFocus` calls it recorded;
/// the caller's buffer is restored afterwards, even when `body` throws (`with_scene_setup`).
public func withSceneSetup<T>(_ body: () throws -> T) rethrows -> (T, SceneSetup) {
    let (out, setup, _) = try withSceneSetupWindows(retainingWindows: false, body)
    return (out, setup)
}

extension Runtime {
    /// Use the same ordered request queue as AppHandle. The host applies
    /// its key checks after static windows have claimed their names.
    internal func mergeSceneWindows(_ raw: [Any], owner: AppShared<State>? = nil) {
        let specs = downcastSceneWindows(raw, as: State.self)
        guard !specs.isEmpty else { return }
        if sharedState == nil, let owner {
            linkPrimarySharedState(owner: owner, waker: waker)
        }
        let shared = promoteToSharedState()
        for spec in specs { shared.queueOpen(spec, handle: WindowHandle(key: spec.key)) }
        waker.wake()
    }

    /// Queues `setup` to apply once the next frame has laid out (`FrameState::merge_scene_setup`).
    public func mergeSceneSetup(_ setup: SceneSetup) {
        guard !setup.isEmpty else { return }
        if var existing = pendingSceneSetup {
            existing.merge(setup)
            pendingSceneSetup = existing
        } else {
            pendingSceneSetup = setup
        }
        needsCommit = true
    }

    /// Programmatically focuses the element keyed `key` (as `Tx.focus(key, ring:)`), used by
    /// `--script`'s `focus_key` event and `sceneFocus` (`RuntimeCore::script_focus_key`).
    public func scriptFocusKey(_ key: String, ring: Bool, at now: Double? = nil) {
        var tx = Tx()
        tx.focus(key, ring: ring)
        applyTx(tx, at: now ?? currentTime, markDirtyIfNotLiveOnly: true, why: CommitWhy.dirty)
        needsCommit = true
        commitWhyPending |= CommitWhy.dirty
    }

    /// Applies a pending scene setup once the tree is built, returning the re-stepped frame
    /// (`RuntimeCore::finish_scene_setup`). `paint` publishes the hit geometry hover and
    /// `findShown` read, which Swift builds while painting rather than while stepping.
    internal func finishSceneSetup(
        at now: Double,
        frameOut: FrameOutput,
        animNow: Double,
        paint: (FrameOutput, Double) -> Void
    ) -> (frameOut: FrameOutput, animNow: Double)? {
        guard !flatNodes.isEmpty, let setup = pendingSceneSetup else { return nil }
        pendingSceneSetup = nil
        return applySceneSetup(setup, at: now, current: (frameOut, animNow), paint: paint)
    }

    /// Applies `sceneHover` and `sceneFocus` once the scene's initial layout and hit tree are built,
    /// settling hover and group tracks and callbacks before frame 0 renders
    /// (`RuntimeCore::apply_scene_setup`).
    private func applySceneSetup(
        _ setup: SceneSetup,
        at now: Double,
        current: (frameOut: FrameOutput, animNow: Double),
        paint: (FrameOutput, Double) -> Void
    ) -> (frameOut: FrameOutput, animNow: Double)? {
        var out = current
        paint(out.frameOut, out.animNow)
        let commits0 = viewCommitCount
        var hovered = false
        if let key = setup.hover, let point = try? findShown(key) {
            pointerMove(to: point, at: currentTime)
            hovered = true
            if hasPendingCommit || hasPendingActions {
                out = stepToFrameOutputScaled(at: now)
                paint(out.frameOut, out.animNow)
            }
        }
        let hoverCommitted = viewCommitCount != commits0
        var focused = false
        if let (key, ring) = setup.focus {
            scriptFocusKey(key, ring: ring, at: currentTime)
            focused = true
        }
        guard hovered || focused else { return nil }
        if focused || hoverCommitted || hasPendingCommit || hasPendingActions {
            settleAll()
            out = stepToFrameOutputScaled(at: now)
            paint(out.frameOut, out.animNow)
        }
        // Hover and hover-group tracks land where they belong before frame 0 draws.
        _ = refreshHoverAndSyncTracks(at: out.animNow, wallNow: now, cut: false)
        _ = syncHoverTracks(at: out.animNow, cut: true)
        return stepToFrameOutputScaled(at: now)
    }
}
