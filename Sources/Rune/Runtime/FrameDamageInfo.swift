import RuneMotion

/// The area redrawn during the last window presentation. Rectangles are logical
/// window points in [x, y, width, height] order. An empty list is a clean frame.
public enum PresentedDamage: Equatable, Sendable {
    case whole(String)
    case rects([[Float]])
}

/// A snapshot of the last applied commit and the last window presentation. The
/// render planner's existing FrameDamage type remains available independently.
public struct FrameDamageInfo: Equatable, Sendable {
    public var commit: UInt64
    public var rebuilt: [String]
    public var repainted: [String]
    public var presented: PresentedDamage?

    public init(commit: UInt64 = 0, rebuilt: [String] = [], repainted: [String] = [], presented: PresentedDamage? = nil) {
        self.commit = commit
        self.rebuilt = rebuilt
        self.repainted = repainted
        self.presented = presented
    }
}

enum CommitDamage: UInt8 {
    case reused
    case rebuilt
    case repainted
}

/// Keep the compact host coordinates in one reusable buffer. Conversion to the
/// public array representation happens only when someone reads the snapshot.
struct LastPresentedDamage {
    enum Kind {
        case none
        case whole(String)
        case rects
    }
    var kind: Kind = .none
    var rects: [SIMD4<Float>] = []

    mutating func recordWhole(_ reason: String) {
        kind = .whole(reason)
        rects.removeAll(keepingCapacity: true)
    }

    mutating func record<Source>(_ source: [Source], scale: Float, convert: (Source) -> SIMD4<Float>?) {
        let inv: Float = scale.isFinite && scale > 0 ? 1 / scale : 1
        kind = .rects
        rects.removeAll(keepingCapacity: true)
        for value in source {
            if let r = convert(value) { rects.append(r * inv) }
        }
    }

    func snapshot() -> PresentedDamage? {
        switch kind {
        case .none: return nil
        case .whole(let why): return .whole(why)
        case .rects: return .rects(rects.map { [$0.x, $0.y, $0.z, $0.w] })
        }
    }
}

extension Runtime {
    /// Element paths are collected only on request. A resize that solely
    /// recomputes the existing layout contributes no rebuild or repaint markers.
    public func frameDamage() -> FrameDamageInfo {
        var result = FrameDamageInfo(commit: commitCount, presented: lastPresentedDamage.snapshot())
        if commitCount > 0 && !lastDamageWasRelayout {
            flatNodes.withUnsafeBufferPointer { nodes in
                for i in nodes.indices where nodes[i].damage != .reused {
                    result.rebuilt.append(nodes[i].path)
                    if nodes[i].damage == .repainted { result.repainted.append(nodes[i].path) }
                }
            }
        }
        return result
    }

    internal func recordPresentedDamageWhole(_ reason: String) {
        lastPresentedDamage.recordWhole(reason)
    }

    /// Logical presentation status from host renderers, which report physical
    /// x/y/width/height. Nil denotes a full redraw.
    internal func recordPresentedDamage(_ rects: [SIMD4<UInt32>]?, whole reason: String = "whole") {
        guard let rects else { recordPresentedDamageWhole(reason); return }
        lastPresentedDamage.record(rects, scale: pixelScale) { r in
            guard r.z > 0 && r.w > 0 else { return nil }
            return SIMD4(Float(r.x), Float(r.y), Float(r.z), Float(r.w))
        }
    }

    /// Interop for damage planners reporting signed physical left/top/right/bottom bounds.
    internal func recordPresentedDamageI32(_ rects: [SIMD4<Int32>]) {
        lastPresentedDamage.record(rects, scale: pixelScale) { r in
            guard r.z > r.x && r.w > r.y else { return nil }
            return SIMD4(Float(r.x), Float(r.y), Float(Int64(r.z) - Int64(r.x)), Float(Int64(r.w) - Int64(r.y)))
        }
    }

    internal func recordPresentedDamageU32(_ rects: [SIMD4<UInt32>]) {
        recordPresentedDamageU32(rects, atScale: pixelScale)
    }

    /// The CPU backing can be capped below the window scale during startup.
    internal func recordPresentedDamageU32(_ rects: [SIMD4<UInt32>], atScale scale: Float) {
        lastPresentedDamage.record(rects, scale: scale) { r in
            guard r.z > r.x && r.w > r.y else { return nil }
            return SIMD4(Float(r.x), Float(r.y), Float(r.z - r.x), Float(r.w - r.y))
        }
    }

    internal func recordPresentedDamageBounds(_ rects: [[UInt32]]) {
        recordPresentedDamageBounds(rects, atScale: pixelScale)
    }

    internal func recordPresentedDamageBounds(_ rects: [[UInt32]], atScale scale: Float) {
        lastPresentedDamage.record(rects, scale: scale) { r in
            guard r.count == 4 && r[2] > r[0] && r[3] > r[1] else { return nil }
            return SIMD4(Float(r[0]), Float(r[1]), Float(r[2] - r[0]), Float(r[3] - r[1]))
        }
    }

    internal func recordGpuPresentDamage(_ rects: [SIMD4<Int32>]?, whole why: String? = nil) {
        if let rects { recordPresentedDamageI32(rects) }
        else { recordPresentedDamageWhole(why ?? "whole") }
    }
}

extension Tx {
    public mutating func readFrameDamage<State>(
        _ body: @escaping (inout State, FrameDamageInfo, inout Tx) -> Void
    ) {
        enqueueRead(TxElementsRead.damage { value, damage, tx in
            guard var typed = value as? State else { return false }
            body(&typed, damage, &tx)
            value = typed
            return true
        })
    }

    public mutating func readFrameDamageErased(
        _ body: @escaping (inout Any, FrameDamageInfo, inout Tx) -> Void
    ) {
        enqueueRead(TxElementsRead.damage { value, damage, tx in
            body(&value, damage, &tx)
            return true
        })
    }

    public mutating func readElementsErased(
        _ body: @escaping (inout Any, [ElementInfo], inout Tx) -> Void
    ) {
        enqueueRead(TxElementsRead.elements { value, elements, tx in
            body(&value, elements, &tx)
            return true
        })
    }
}
