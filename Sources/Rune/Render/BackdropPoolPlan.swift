// crates/rune-render/src/layers/rest.rs, pass.rs and pipelines.rs

/// Every active backdrop texture in a frame covers the same part of the
/// window. A hook can sample freely, whereas a blur reads only its support.
struct BackdropCopyWindow: Equatable, Sendable {
    let origin: SIMD2<UInt32>
    let size: SIMD2<UInt32>

    init(origin: SIMD2<UInt32> = .zero, size: SIMD2<UInt32>) {
        self.origin = origin
        self.size = size
    }

    init?(bounds: SIMD4<Float>, viewport: SIMD2<UInt32>, retaining prior: SIMD2<UInt32>?) {
        guard let rect = BackdropBlurSchedule.clampCopyRect(
            bounds, origin: .zero, source: viewport, copyOrigin: .zero, copySize: viewport
        ) else { return nil }
        let step = UInt64(BackdropBlurSchedule.step)
        let round = { (value: UInt32) in UInt32(clamping: (UInt64(value) + step - 1) / step * step) }
        let need = SIMD2(round(rect.size.x), round(rect.size.y))
        func area(_ size: SIMD2<UInt32>) -> UInt64 { UInt64(size.x) * UInt64(size.y) }
        let threshold = area(need).multipliedReportingOverflow(by: 4)
        let reuse = prior.flatMap { size -> SIMD2<UInt32>? in
            guard size.x >= need.x, size.y >= need.y,
                  threshold.overflow || area(size) <= threshold.partialValue else { return nil }
            return size
        }
        self.init(origin: rect.source, size: reuse ?? need)
    }
}

struct BackdropPoolPlan: Equatable, Sendable {
    private(set) var root = false
    private(set) var isolated = false
    private(set) var pyramid = SIMD2<UInt32>.zero
    var blur: Bool { pyramid != .zero }
    private(set) var window: BackdropCopyWindow?
    var used: Bool { root || isolated }

    private enum Pass { case root, isolated, hidden }

    init(instances: [RenderInstance], viewport: SIMD2<UInt32>, retaining prior: SIMD2<UInt32>? = nil,
         layer: (Int) -> LayerDisposition?) {
        var stack = [Pass]()
        var target = Pass.root
        var bounds: SIMD4<Float>?
        var full = false
        for (index, instance) in instances.enumerated() {
            switch instance.params.y {
            case KIND_LAYER:
                stack.append(target)
                if target != .hidden {
                    switch layer(index) {
                    case .render?: target = .isolated
                    case .inline?: break
                    case .skip?, .cached?, nil: target = .hidden
                    }
                }
                continue
            case KIND_LAYER_END:
                target = stack.popLast() ?? .root
                continue
            case KIND_EFFECT where instance.params.x != 0 && target != .hidden:
                full = true
            case KIND_BACKDROP_BLUR where target != .hidden && instance.params.x > 0 && instance.fill.w > 0:
                guard let plan = BackdropBlurSchedule.planRegion(instance, viewport: (viewport.x, viewport.y)) else {
                    continue
                }
                pyramid = SIMD2(max(pyramid.x, plan.size.x), max(pyramid.y, plan.size.y))
                let r = plan.region
                if let b = bounds {
                    bounds = SIMD4(min(b.x, r.x), min(b.y, r.y), max(b.z, r.z), max(b.w, r.w))
                } else {
                    bounds = r
                }
            default:
                continue
            }
            if target == .root { root = true } else { isolated = true }
        }
        if full {
            window = BackdropCopyWindow(size: SIMD2(max(1, viewport.x), max(1, viewport.y)))
        } else if let bounds {
            window = BackdropCopyWindow(bounds: bounds, viewport: viewport, retaining: prior)
        }
    }

    /// Only public addFormat/setFormat targets count as extra destinations.
    /// An implicit layer pipeline is eligible only when its scope draws.
    func formats<Format: Hashable>(primary: Format, layer: Format, explicit: [Format]) -> [Format] {
        var result: [Format] = []
        if root {
            result.append(primary)
            for format in explicit where !result.contains(format) { result.append(format) }
        }
        if isolated, !result.contains(layer) { result.append(layer) }
        return result
    }
}
