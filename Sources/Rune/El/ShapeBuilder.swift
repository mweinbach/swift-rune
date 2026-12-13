import RuneMotion

/// Revision used by a passive canvas. Changes are observed at a paint
/// boundary without waking the window. Sharing this object across view
/// rebuilds lets a quiet frame hold its previously painted revision.
public final class ShapeRevision {
    private var revision: UInt64
    public init(_ revision: UInt64 = 0) { self.revision = revision }
    public func get() -> UInt64 { revision }
    public func set(_ revision: UInt64) { self.revision = revision }
    @discardableResult public func bump() -> UInt64 { revision &+= 1; return revision }
}

enum PassiveShapeMode {
    /// Ordinary paints sample all sources once at the start of the frame.
    case live
    /// A quiet timer comparison preserves the last passive revision.
    case hold
    /// Offscreen passes read the current geometry without consuming revisions.
    case peek
}

/// A mounted canvas caches its last resolved geometry. Size and scale
/// participate in the key for builders, but a LiveShape already owns final
/// geometry and can share its immutable backing storage between windows.
final class ShapeBuilder {
    typealias Build = (Vec2, Float, Shape) -> Shape
    let source: LiveSource?
    let isVersioned: Bool
    private let revision: () -> UInt64
    private let build: Build?
    private let live: LiveShape?
    private var cached: Shape?
    private let passive: ShapeRevision?
    private(set) var frameRev: UInt64?
    private(set) var resolvedRev: UInt64?
    private(set) var lastPaintedRev: UInt64?
    var isActive: Bool { source != nil }
    var currentRev: UInt64 { revision() }
    var isDirty: Bool { isVersioned && lastPaintedRev != currentRev }
    private var key: (size: Vec2, scale: Float, revision: UInt64)?

    /// Read only the last resolved value. Accounting must never call a user
    /// revision function or trigger a rebuild on an unmounted canvas.
    var retainedBytes: Int {
        var size = VisualFootprint()
        size.add(VisualFootprint.objectHeader)
        size.add(MemoryLayout<(LiveSource?, Bool, () -> UInt64, Build?, LiveShape?, Shape?, ShapeRevision?)>.stride)
        size.add(MemoryLayout<(UInt64?, UInt64?, UInt64?, (Vec2, Float, UInt64)?)>.stride)
        if passive != nil { size.add(VisualFootprint.objectHeader + MemoryLayout<UInt64>.stride) }
        if let live { size.add(live.retainedBytes) }
        if let cached { size.add(cached.retainedBytes) }
        return size.bytes
    }

    init(revision: (() -> UInt64)? = nil, source: LiveSource? = nil, passive: ShapeRevision? = nil, build: @escaping Build) {
        self.passive = passive
        self.source = source
        self.isVersioned = revision != nil
        self.revision = revision ?? { 0 }
        self.build = build
        self.live = nil
    }

    init(_ live: LiveShape) {
        self.passive = nil
        self.source = live.source
        self.isVersioned = true
        self.revision = { live.rev }
        self.build = nil
        self.live = live
    }

    func effectiveRev(_ mode: PassiveShapeMode) -> UInt64 {
        if !isVersioned { return 0 }
        if mode == .peek { return currentRev }
        if mode == .hold && !isActive { return lastPaintedRev ?? currentRev }
        return frameRev ?? currentRev
    }

    func beginPaintFrame(_ mode: PassiveShapeMode) {
        resolvedRev = nil
        frameRev = isActive || (isVersioned && mode == .live) ? currentRev : nil
    }

    func clearFrameRev() {
        frameRev = nil
        resolvedRev = nil
    }

    func takeResolvedRev() -> UInt64? {
        defer { resolvedRev = nil }
        return resolvedRev
    }

    func markLivePaintedAt(_ rev: UInt64) {
        guard isVersioned else { return }
        clearFrameRev()
        lastPaintedRev = rev
    }

    func markLivePainted() {
        guard isVersioned else { return }
        markLivePaintedAt(resolvedRev ?? currentRev)
    }

    func paintedRevInFrame(_ mode: PassiveShapeMode) -> UInt64? {
        guard mode != .peek, isVersioned else { return nil }
        // A concurrent writer can publish between the initial snapshot
        // and a geometry read. Leave that newer revision pending.
        if isActive { return frameRev ?? resolvedRev }
        return mode == .live ? (resolvedRev ?? frameRev) : nil
    }

    func markLivePaintedInFrame(_ mode: PassiveShapeMode) {
        if let rev = paintedRevInFrame(mode) { lastPaintedRev = rev }
        clearFrameRev()
    }

    static func sameForReuse(_ a: ShapeBuilder, _ b: ShapeBuilder) -> Bool {
        a === b || (a.live != nil && a.live === b.live)
    }

    func sameRevisionSource(as old: ShapeBuilder) -> Bool {
        self === old || (passive != nil && passive === old.passive) || (source != nil && source === old.source)
    }

    func carryLastPaintedFrom(_ old: ShapeBuilder) {
        guard lastPaintedRev == nil else { return }
        if sameRevisionSource(as: old) { lastPaintedRev = old.lastPaintedRev }
    }

    func callAsFunction(_ size: Vec2, _ scale: Float) -> Shape {
        resolve(size: size, scale: scale, mode: .peek)
    }

    /// A loop step may still refuse after building this shape, for example
    /// when a sibling changes length. Never evict the published geometry
    /// until every span has been checked.
    func resolveStaged(size: Vec2, scale: Float, mode: PassiveShapeMode) -> (UInt64, Shape) {
        let rev = effectiveRev(mode)
        if let key, let cached, key.revision == rev,
           live != nil || (key.size == size && key.scale == scale) { return (rev, cached) }
        var shape = Shape()
        if let live {
            let sampled = live.readInto(&shape)
            return (sampled, shape)
        }
        return (rev, build?(size, scale, shape) ?? shape)
    }

    func commitStaged(size: Vec2, scale: Float, revision: UInt64, shape: Shape) {
        key = (live == nil ? size : .zero, live == nil ? scale : 0, revision)
        cached = shape
        markLivePaintedAt(revision)
    }

    func resolve(size: Vec2, scale: Float, mode: PassiveShapeMode) -> Shape {
        let keySize = live != nil ? Vec2.zero : size
        let keyScale: Float = live != nil ? 0 : scale
        let record = mode != .peek && (isActive || (isVersioned && mode == .live))
        let rev = effectiveRev(mode)
        if let key, let cached, key.size == keySize, key.scale == keyScale {
            if live != nil && mode != .peek && resolvedRev == key.revision { return cached }
            if key.revision == rev {
                if record { resolvedRev = rev }
                return cached
            }
        }

        // Keep held geometry alive across an unrelated export or preview.
        // Move the old value out before invoking user code, which may reenter.
        let preserve = mode == .peek && key != nil && key?.revision == lastPaintedRev
        var recycled = preserve ? Shape() : (cached ?? Shape())
        if !preserve { cached = nil; key = nil }
        recycled.clear()
        let actual: UInt64
        let result: Shape
        if let live {
            actual = live.readInto(&recycled)
            result = recycled
        } else {
            actual = rev
            result = build?(size, scale, recycled) ?? Shape()
        }
        if record { resolvedRev = actual }
        if !preserve {
            key = (keySize, keyScale, actual)
            cached = result
        }
        return result
    }
}

extension El {
    /// Passive revision. Rebuild on the next paint when the revision changes.
    public consuming func shapeWithRev(_ revision: @escaping () -> UInt64,
                                       _ build: @escaping (Vec2, Float, Shape) -> Shape) -> Self {
        ensureCold().shapeBuilder = ShapeBuilder(revision: revision, build: build)
        return self
    }

    /// Identity-preserving passive revision for use across view rebuilds.
    public consuming func shapeWithRev(_ revision: ShapeRevision,
                                       _ build: @escaping (Vec2, Float, Shape) -> Shape) -> Self {
        ensureCold().shapeBuilder = ShapeBuilder(revision: revision.get, passive: revision, build: build)
        return self
    }

    /// Active revision. Bumping the signal also wakes an idle window.
    public consuming func shapeWithLive(_ revision: LiveRev,
                                        _ build: @escaping (Vec2, Float, Shape) -> Shape) -> Self {
        ensureCold().shapeBuilder = ShapeBuilder(revision: revision.get, source: revision.source, build: build)
        return self
    }

    public consuming func liveShape(_ shape: LiveShape) -> Self {
        ensureCold().shapeBuilder = ShapeBuilder(shape)
        return self
    }

    public consuming func shape(_ live: LiveShape) -> Self { liveShape(live) }

    public consuming func vector(_ scene: VectorScene, _ seconds: Double) -> Self {
        shape(scene.sampleShape(seconds))
    }

    public consuming func vectorFit(_ scene: VectorScene, _ seconds: Double, _ fit: VectorFit) -> Self {
        shapeWith { size, _ in scene.sampleShapeIn(size, seconds, fit: fit) }
    }
}

public func canvasLive<State>(_ live: LiveShape) -> El<State> {
    var result = El<State>(direction: .row).liveShape(live)
    result.role = .image
    return result
}

public func canvasWithLive<State>(_ revision: LiveRev,
                                  _ build: @escaping (Vec2, Float, Shape) -> Shape) -> El<State> {
    var result = El<State>(direction: .row).shapeWithLive(revision, build)
    result.role = .image
    return result
}

public func canvasVector<State>(_ scene: VectorScene, _ seconds: Double) -> El<State> {
    canvas(scene.sampleShape(seconds))
}

public func canvasVectorFit<State>(_ scene: VectorScene, _ seconds: Double, _ fit: VectorFit) -> El<State> {
    canvasWith { size, _ in scene.sampleShapeIn(size, seconds, fit: fit) }
}
