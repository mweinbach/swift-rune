import Rune

func quantizeHalfPx(_ width: Float) -> UInt32 {
    guard width.isFinite, width > 0 else { return 0 }
    let twice = (width * 2).rounded()
    return twice >= Float(UInt32.max) ? .max : UInt32(twice)
}

func quantizedWidth(_ width: Float) -> Float { Float(quantizeHalfPx(width)) * 0.5 }

/// A leaf keeps the last exact values that changed its quantized pixels.
/// Its revision is independent of the memoized text and layout around it.
final class PanelShapeSource<Spec> {
    let revision = ShapeRevision()
    private var digest: UInt64?
    private(set) var spec: Spec?

    func sync(_ digest: UInt64, _ spec: @autoclosure () -> Spec) {
        guard digest != self.digest else { return }
        self.digest = digest
        self.spec = spec()
        revision.bump()
    }
}

struct QuantizedPrimaryMemory: Hashable {
    let kind: PrimaryMemoryKind
    let bytes, peak, rss, shared, commit, anon, heap: UInt64
    let heapPresent, heapTrimmed: Bool
    let breakdown: UInt64?

    init(_ primary: PrimaryMemory) {
        kind = primary.kind
        bytes = formatBytesMbKey(primary.bytes)
        peak = formatBytesMbKey(primary.peakBytes)
        rss = formatBytesMbKey(primary.rssBytes)
        shared = formatBytesMbKey(primary.sharedBytes)
        commit = formatBytesMbKey(primary.commitBytes)
        anon = formatBytesMbKey(primary.anonBytes)
        heap = formatBytesMbKey(primary.heapBytes.flatMap { UInt64(exactly: $0) })
        heapPresent = primary.heapBytes != nil
        heapTrimmed = isHeapExceedingPrimary(primary)
        breakdown = memoryBreakdown(primary).map {
            panelVersion($0.heapPct, $0.overheadPct, formatBytesMbKey($0.nonHeapBytes))
        }
    }

    var vitals: UInt64 { panelVersion(kind, bytes, heap, heapPresent, heapTrimmed, breakdown) }
}

func hashDisplayedGauges(_ gauges: [PerfByteGauge]) -> UInt64 {
    var hash = Hasher()
    hash.combine(gauges.count)
    for gauge in gauges {
        hash.combine(gauge.name)
        hash.combine(formatBytesGaugeKey(gauge.bytes))
        hash.combine(gauge.detail)
    }
    return UInt64(truncatingIfNeeded: hash.finalize())
}

private func hashMemorySpark(_ process: ProcessMetrics, width: Float, height: Float, theme: PerfTheme) -> UInt64 {
    let samples = process.samples
    guard let axes = MemorySparkProjection(samples, size: Vec2(width, height),
                                           mini: false, isWindows: panelIsWindows) else { return 0 }
    var hash = Hasher()
    hash.combine(theme)
    hash.combine((process.slopeMbPerSec ?? 0) >= 0.25)
    hash.combine(quantizeHalfPx(width))
    hash.combine(quantizeHalfPx(height))
    hash.combine(axes.peak.map { quantizeHalfPx(axes.y($0)) })
    hash.combine(axes.restX(process.lastRestReclaimAtMs).map(quantizeHalfPx))

    // Repeated samples on a flat trace produce the same pixels. Keep both
    // endpoints of each horizontal run and every corner, with no point array.
    func trace(heap: Bool) {
        var a: SIMD2<UInt32>?, b: SIMD2<UInt32>?
        var count = 0
        axes.forEach(samples, heap: heap) { point in
            let p = SIMD2(quantizeHalfPx(point.x), quantizeHalfPx(point.y))
            guard b != p else { return }
            if a?.y == p.y, b?.y == p.y {
                b = p
                return
            }
            if let a { hash.combine(a); count += 1 }
            a = b
            b = p
        }
        if let a { hash.combine(a); count += 1 }
        if let b { hash.combine(b); count += 1 }
        hash.combine(count)
    }
    trace(heap: false)
    hash.combine(axes.heapCount >= 2)
    if axes.heapCount >= 2 { trace(heap: true) }
    return UInt64(truncatingIfNeeded: hash.finalize())
}

final class MemoryShapes {
    private struct Spark {
        let process: ProcessMetrics
        let theme: PerfTheme
    }
    private struct Composition {
        let heap: Float?
        let trimmed: Bool
        let theme: PerfTheme
    }
    private let spark = PanelShapeSource<Spark>()
    private let composition = PanelShapeSource<Composition>()
    var revisions: (UInt64, UInt64) { (spark.revision.get(), composition.revision.get()) }
    var heapFraction: Float? { composition.spec?.heap }
    #if DEBUG
    private(set) var columnBuilds = 0
    func didBuild() { columnBuilds &+= 1 }
    #endif

    func syncSpark(_ process: ProcessMetrics, width: Float, height: Float, theme: PerfTheme) {
        let digest = hashMemorySpark(process, width: max(1, quantizedWidth(width)),
                                     height: max(1, quantizedWidth(height)), theme: theme)
        spark.sync(digest, Spark(process: process, theme: theme))
    }

    func syncComposition(heap: Float?, trimmed: Bool, width: Float, theme: PerfTheme) {
        let barWidth = max(2, quantizedWidth(width))
        let available = max(2, barWidth - 1.5)
        let bucket: UInt32? = heap.flatMap { f in
            guard f.isFinite else { return nil }
            if f <= 0.01 { return 0 }
            if f >= 0.99 { return .max }
            let split = min(max(3, available - 3), max(3, available * f))
            return min(.max - 1, max(1, quantizeHalfPx(split)))
        }
        // Equal absolute widths under different scales still need a new fraction.
        let digest = panelVersion(barWidth, bucket, trimmed, theme)
        composition.sync(digest, Composition(heap: heap, trimmed: trimmed, theme: theme))
    }

    func sparkline<State>(_ key: String) -> El<State> {
        el().key(key).role(.image).label(PerfChartKind.memorySpark.accessibleLabel)
            .wFull().hFull().paintContainedSelf()
            .shapeWithRev(spark.revision) { [spark] size, scale, shape in
                guard let spec = spark.spec else { return shape }
                return buildMemorySpark(process: spec.process, theme: spec.theme, size: size, scale: scale,
                                        mini: false, isWindows: panelIsWindows)
            }
    }

    func split<State>(_ key: String, background: Color, help: String) -> El<State> {
        el().key(key).wFull().h(6).rounded(3).bg(background)
            .shrink(0).help(help).helpDelay(0).helpSide(.top)
            .shapeWithRev(composition.revision) { [composition] size, _, shape in
                guard let spec = composition.spec else { return shape }
                return compositionBar(size, shape: shape, heapFraction: spec.heap, trimmed: spec.trimmed, theme: spec.theme)
            }
    }
}
