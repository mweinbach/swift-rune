// crates/rune-render/src/upload/surfaces.rs

/// Native content can change between paints. Placement and texture receipts
/// are compared at preparation, once the current producer image is latched.
public enum SurfaceDamagePlan: Equatable, Sendable {
    case unchanged
    /// Half-open device-pixel bounds (left, top, right, bottom).
    case rects([SIMD4<UInt32>])
    case whole

    var dirty: [SIMD4<UInt32>] {
        if case let .rects(rects) = self { return rects }
        return []
    }
}

struct PreparedSurfaceDamage: Equatable, Sendable {
    var plan: SurfaceDamagePlan = .unchanged
    var firstChangedBefore: Int?
    var hasDraws = false

    static let none = Self()

    /// Fold the enclosing markers into a durable FNV-1a signature. A placement
    /// at a start marker precedes the layer, one at its end is still inside.
    /// Keep result indices in producer order even for unsorted placements.
    static func scopes(_ items: [RenderInstance], before: [UInt32]) -> [(UInt64, Bool)]? {
        guard !before.isEmpty else { return [] }
        guard UInt32(exactly: items.count) != nil, before.allSatisfy({ $0 <= items.count }) else { return nil }
        let order = before.indices.sorted { before[$0] < before[$1] }
        var result = Array(repeating: (UInt64(0), true), count: before.count)
        var stack: [(UInt64, Bool)] = []
        var cursor = 0
        for i in items.indices {
            let parent = stack.last ?? (0, true)
            while cursor < order.count && before[order[cursor]] == i {
                result[order[cursor]] = parent
                cursor += 1
            }
            let value = items[i]
            switch value.params.y {
            case KIND_LAYER:
                var hash = parent.0 == 0 ? 0xcbf29ce484222325 : parent.0
                func mix(_ bytes: UnsafeRawBufferPointer) {
                    for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
                }
                withUnsafeBytes(of: UInt32(i).littleEndian, mix)
                withUnsafeBytes(of: value, mix)
                let plain = parent.1 && value.params.z.isFinite && value.params.z <= 0 &&
                    value.border.y == 0 && value.params.w == 0 && !value.isAffineLayer && !value.isPerspectiveLayer &&
                    !value.clip.x.isNaN && !value.clip.y.isNaN && !value.clip.z.isNaN && !value.clip.w.isNaN
                stack.append((hash | 1, plain))
            case KIND_LAYER_END:
                guard stack.popLast() != nil else { return nil }
            default: break
            }
        }
        return stack.isEmpty ? result : nil
    }

    /// A removed placement may have an old insertion point beyond the new
    /// stream. Only current enclosing layers can require an isolated redraw.
    static func resolve(instances: [RenderInstance], size: (UInt32, UInt32), hasDraws: Bool,
                        blocked: Bool, changed: [UInt32], active: [SIMD4<UInt32>],
                        removed: [SIMD4<UInt32>]) -> Self {
        let first = changed.min().map { Int(clamping: $0) }
        let whole = Self(plan: .whole, firstChangedBefore: first, hasDraws: hasDraws)
        guard !blocked else { return whole }
        if !changed.isEmpty {
            let relevant = changed.filter { $0 <= instances.count }
            guard let parents = scopes(instances, before: relevant), parents.allSatisfy({ $0.1 }) else {
                return whole
            }
        }
        var rects: [SIMD4<UInt32>] = []
        rects.reserveCapacity(active.count + removed.count)
        func append(_ r: SIMD4<UInt32>) {
            let right = min(size.0, r.z), bottom = min(size.1, r.w)
            if right > r.x, bottom > r.y { rects.append(SIMD4(r.x, r.y, right, bottom)) }
        }
        for r in active { append(r) }
        for r in removed { append(r) }
        return Self(plan: rects.isEmpty ? .unchanged : .rects(rects),
                    firstChangedBefore: first, hasDraws: hasDraws)
    }

    func covered(by present: [SIMD4<Int32>]) -> Bool {
        switch plan {
        case .whole: return false
        case .unchanged: return true
        case let .rects(rects): return rects.allSatisfy { rectCovers(present, SIMD4(clamping: $0)) }
        }
    }
}

protocol NativeSurfaceDamageSource: AnyObject {
    var blocksInPlace: Bool { get }
    var activeDamageRects: [SIMD4<UInt32>] { get }
    var removedDamageRects: [SIMD4<UInt32>] { get }
    var changedBeforeInstances: [UInt32] { get }
    func anyDrawOverlapsI32(_ rects: [SIMD4<Int32>]) -> Bool
    func syncEnclosingScopes(_ scopes: [(UInt64, Bool)]) -> Bool
}

#if canImport(CRuneGL)
extension PortableGLSurfaces: NativeSurfaceDamageSource {}
#endif
#if canImport(Metal) || canImport(CRuneGL)
extension SurfaceRenderer: NativeSurfaceDamageSource {}
#endif

extension PreparedSurfaceDamage {
    static func prepare(instances: [RenderInstance], size: (UInt32, UInt32),
                        before: [UInt32], source: (any NativeSurfaceDamageSource)?) -> Self {
        guard let source else { return before.isEmpty ? .none : Self(plan: .whole) }
        guard let signatures = scopes(instances, before: before) else { return Self(plan: .whole) }
        _ = source.syncEnclosingScopes(signatures)
        return resolve(instances: instances, size: size, hasDraws: !before.isEmpty, blocked: source.blocksInPlace,
                       changed: source.changedBeforeInstances, active: source.activeDamageRects,
                       removed: source.removedDamageRects)
    }
}

extension OffscreenGPURenderer {
    /// First insertion point affected by a changed, moved or removed surface.
    public func firstChangedSurfaceBefore() -> Int? {
        #if canImport(Metal)
        metal.firstChangedSurfaceBefore()
        #elseif canImport(CRuneOffscreenGL)
        gl.firstChangedSurfaceBefore()
        #else
        nil
        #endif
    }

    /// Reconcile prepared native draws with the current enclosing layers.
    public func planSurfaceDamage(_ instances: [RenderInstance], size: (UInt32, UInt32)) -> SurfaceDamagePlan {
        #if canImport(Metal)
        metal.planSurfaceDamage(instances, size: size)
        #elseif canImport(CRuneOffscreenGL)
        gl.planSurfaceDamage(instances, size: size)
        #else
        .unchanged
        #endif
    }
}
