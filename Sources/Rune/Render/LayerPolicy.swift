/// Working storage for isolated layers and retained subtrees. Host windows
/// match the destination, while offscreen captures retain the historical
/// high-precision default. HDR and ten-bit targets always use half floats.
public enum LayerPrecision: Sendable, Equatable {
    case matchSurface
    case highPrecision
}

/// Spare layer targets consume shared system memory on integrated GPUs.
/// Budgets scale with the pixel format so SDR and HDR hold equal areas.
public struct SparePolicy: Equatable, Sendable {
    public let maxTargets: Int
    public let maxBytesAtRefBpp: UInt64
    public let excessTrimGraceFrames: UInt64?

    public static let standard = Self(maxTargets: MAX_SPARE_TARGETS,
                                      maxBytesAtRefBpp: LayerPolicy.spareBudget, excessTrimGraceFrames: nil)
    public static let integratedGpu = Self(maxTargets: 6, maxBytesAtRefBpp: 4 << 20, excessTrimGraceFrames: 16)

    public static func forDeviceType(_ type: GpuDeviceType) -> Self {
        type == .integratedGpu ? .integratedGpu : .standard
    }

    public func maxBytesForBpp(_ bpp: UInt64) -> UInt64 {
        let product = (maxBytesAtRefBpp / LayerPolicy.budgetReferenceBpp).multipliedReportingOverflow(by: bpp)
        return product.overflow ? .max : product.partialValue
    }
}

/// Native Swift HDR and high-precision layers use eight bytes per pixel.
/// An SDR-only backend gets the same pixel capacity at four bytes.
public enum LayerPolicy {
    public static let budgetReferenceBpp: UInt64 = 8
    #if os(WASI)
    public static let defaultBudget: UInt64 = 28 * 1024 * 1024
    public static let spareBudget: UInt64 = 8 * 1024 * 1024
    #else
    public static let defaultBudget: UInt64 = 32 * 1024 * 1024
    public static let spareBudget: UInt64 = 16 * 1024 * 1024
    #endif

    private static func bytes(_ base: UInt64, _ bpp: UInt64) -> UInt64 {
        let p = (base / budgetReferenceBpp).multipliedReportingOverflow(by: bpp)
        return p.overflow ? .max : p.partialValue
    }

    public static func defaultCacheBudget(bpp: UInt64) -> UInt64 { bytes(defaultBudget, bpp) }
    public static func spareBytes(bpp: UInt64) -> UInt64 { bytes(spareBudget, bpp) }

    static func formatTag(_ format: GpuTextureFormat) -> UInt32 {
        switch format {
        case .rgba8Unorm: 0
        case .bgra8Unorm: 1
        case .rgba8UnormSrgb: 2
        case .bgra8UnormSrgb: 3
        case .rgba16Float: 4
        default: 5
        }
    }

    public static func isSDR8(_ format: GpuTextureFormat) -> Bool {
        switch format {
        case .rgba8Unorm, .rgba8UnormSrgb, .bgra8Unorm, .bgra8UnormSrgb: true
        default: false
        }
    }

    public static func format(for surface: GpuTextureFormat, srgbBlend: Bool) -> GpuTextureFormat {
        switch (surface, srgbBlend) {
        case (.bgra8Unorm, true), (.rgba8Unorm, true), (.bgra8UnormSrgb, false), (.rgba8UnormSrgb, false):
            surface
        case (.bgra8UnormSrgb, true), (.rgba8UnormSrgb, true):
            .rgba8Unorm
        case (.bgra8Unorm, false), (.rgba8Unorm, false):
            .rgba8UnormSrgb
        default: .rgba16Float
        }
    }

    enum BudgetSync: Sendable, Equatable {
        case automatic(applied: UInt64)
        case explicit

        mutating func step(observed: UInt64, bpp: UInt64) -> UInt64? {
            guard case .automatic(observed) = self else { self = .explicit; return nil }
            let next = LayerPolicy.defaultCacheBudget(bpp: bpp)
            self = .automatic(applied: next)
            return next
        }
    }
}

extension LayerPolicy {
    /// Oldest first, with stable tie breaking by insertion order. Both
    /// limits apply even if all remaining entries are very small.
    static func evictions(_ entries: [(lastUsed: UInt64, bytes: UInt64)], budget: UInt64,
                          targetLimit: Int) -> [Int] {
        var total: UInt64 = 0
        var overflows = 0
        for entry in entries {
            let sum = total.addingReportingOverflow(entry.bytes)
            if sum.overflow { overflows += 1 }
            total = sum.partialValue
        }
        let maxCount = max(0, targetLimit)
        guard overflows != 0 || total > budget || entries.count > maxCount else { return [] }
        let order = entries.indices.sorted {
            let a = entries[$0].lastUsed, b = entries[$1].lastUsed
            return a != b ? a < b : $0 < $1
        }
        var drop = 0
        while drop < order.count && (overflows != 0 || total > budget || entries.count - drop > maxCount) {
            let next = total.subtractingReportingOverflow(entries[order[drop]].bytes)
            if next.overflow { overflows -= 1 }
            total = next.partialValue
            drop += 1
        }
        return Array(order.prefix(drop))
    }
}
