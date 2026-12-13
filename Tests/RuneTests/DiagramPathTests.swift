import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Analytic diagram paths")
struct DiagramPathTests {
    let uniform = DiagramPathTransform.uniform2D(scale: 1)
    let circle = DiagramPathSpec.ellipse(center: .zero, rx: 20, ry: 20)

    func bars(_ count: Int, height: Float = 40) -> DiagramPathSpec {
        var commands = [PathCommand]()
        for i in 0..<count {
            let x = Float(i) * 4
            commands += [.moveTo(Vec2(x, 0)), .lineTo(Vec2(x + 2, 0)),
                         .lineTo(Vec2(x + 2, height)), .lineTo(Vec2(x, height)), .close]
        }
        return DiagramPathSpec(commands)
    }

    @Test func equivalentCoordinatesShareGeometryAndPaintIsIndependent() throws {
        let a = DiagramPathSpec.polygon([.zero, Vec2(1, 2), Vec2(3, 4)])
        let b = DiagramPathSpec.polygon([Vec2(-0.0, -0.0), Vec2(1, 2), Vec2(3, 4)])
        #expect(a == b)
        #expect(a.key() == b.key())
        #expect(a.key() == a.withPaintKind(.pattern).key())
        #expect(a.key() != a.withTolerance(0.3).key())
        #expect(a.key() != a.withFillRule(.evenOdd).key())
        #expect(a.key() != a.translated(Vec2(10, 15)).key())
        #expect(a.translated(.zero) == a)
        #expect(a.rotated(.nan, pivot: Vec2(2, 1)) == a)
        #expect(a.rotated(.pi, pivot: Vec2(2, 1)) != a)
        #expect(a.withTolerance(.nan).key() == a.withTolerance(.signalingNaN).key())
        #expect(a.heapBytes >= MemoryLayout<PathCommand>.stride * 4)
        let box = try #require(a.bounds)
        #expect(box == MotionRect.fromXYWH(0, 0, 3, 4))
        #expect(DiagramPathSpec.projectedQuadAreaPx(box, scale: 2) == 80)
    }

    @Test func preflightReturnsSpecificFailuresAndValidatesTransforms() {
        let closed = DiagramPathSpec.polygon([.zero, Vec2(30, 0), Vec2(0, 10)])
        let open = DiagramPathSpec([.moveTo(.zero), .lineTo(Vec2(1, 1))])
        let cases: [(DiagramPathSpec, PathFallbackReason)] = [
            (closed.withStroked(true), .strokedPath),
            (closed.withPaintKind(.gradient), .unsupportedPaint),
            (closed.withPaintKind(.pattern), .unsupportedPaint),
            (closed.withClipOrMask(true), .unsupportedClipOrMask),
            (closed.withAntiAlias(false), .aliasedFillRequested),
            (closed.withFillRule(.evenOdd), .unsupportedFillRule),
            (closed.withTolerance(0), .nonFiniteGeometry),
            (closed.withTolerance(.nan), .nonFiniteGeometry),
            (.ellipse(center: Vec2(.infinity, 0), rx: 3, ry: 3), .nonFiniteGeometry),
            (.roundedRect([0, 0, 8, 2], radius: .nan), .nonFiniteGeometry),
            (.roundedRect([0, 0, 0, 2], radius: 0), .emptyPath),
            (.ellipse(center: .zero, rx: 0, ry: 4), .emptyPath),
            (.polygon([.zero]), .emptyPath),
            (DiagramPathSpec([.close]), .emptyPath),
            (DiagramPathSpec([.lineTo(.zero)]), .openContour),
            (DiagramPathSpec(open.commands + [.moveTo(.zero)]), .openContour),
            (open, .openContour),
        ]
        for (path, reason) in cases {
            #expect(path.classifyPreflight(transform: uniform) == .failure(reason))
        }
        let transforms: [DiagramPathTransform] = [
            .projective, .rotated, .uniform2D(scale: .infinity), .uniform2D(scale: -2),
            .fromScaleAndTurn(Vec2(1, 1.1), rotated: false),
            .fromScaleAndTurn(Vec2(-1, -1), rotated: false),
            .fromScaleAndTurn(Vec2(2, 2), rotated: true),
        ]
        for transform in transforms {
            #expect(closed.classifyPreflight(transform: transform) == .failure(.nonUniformOrProjectiveTransform))
        }
        let near = DiagramPathTransform.fromScaleAndTurn(Vec2(2, 2.0001), rotated: false)
        #expect(abs((near.uniformScale ?? 0) - 2) < 0.0001)
        #expect(closed.classifyPreflight(transform: uniform) == .success(1))
    }

    @Test func roundedShapesOmitCollapsedSegments() throws {
        let stadium = DiagramPathSpec.roundedRect([0, 0, 120, 40], radius: 50)
        let disk = DiagramPathSpec.roundedRect([0, 0, 40, 40], radius: 50)
        func lines(_ spec: DiagramPathSpec) -> Int {
            spec.commands.filter { if case .lineTo = $0 { return true }; return false }.count
        }
        #expect(lines(stadium) == 2)
        #expect(lines(disk) == 0)
        for path in [stadium, disk, circle] {
            let contours = path.flattenContours()
            #expect(contours.count == 1)
            let contour = try #require(contours.first)
            #expect(contour.count > 8)
            #expect(contour.first != contour.last)
            let compiled = try compileDiagramPath(path, transform: uniform).get()
            #expect(compiled.stats.bandCount > 0)
            #expect(compiled.stats.totalCurves <= 256)
            #expect(compiled.stats.maxCurvesInBand <= 24)
            #expect(compiled.stats.texelCount == compiled.texels.count)
            #expect(compiled.texels.first?.x == 1)
            #expect(compiled.texels.first?.y == UInt32(compiled.stats.bandCount))
            for band in compiled.texels[1...compiled.stats.bandCount] {
                #expect(band.y <= 24)
                #expect(Int(band.x + 2 * band.y) <= compiled.texels.count)
            }
        }
    }

    @Test func svgIsCompactAndAtomic() {
        let path = DiagramPathSpec.polygon([Vec2(-0.0, -0.0001), Vec2(12.5, 30), Vec2(1.2348, 2.1)])
        var svg = ""
        path.writeSVGPathData(&svg)
        #expect(svg == "M0,0L12.5,30L1.235,2.1Z")
        var output = "keep"
        path.writeSVGPathData(&output, offset: Vec2(.nan, 5))
        DiagramPathSpec([.lineTo(.zero)]).writeSVGPathData(&output)
        DiagramPathSpec([.close]).writeSVGPathData(&output)
        DiagramPathSpec([.moveTo(Vec2(1, .infinity))]).writeSVGPathData(&output)
        let huge = Vec2(.greatestFiniteMagnitude, 0)
        DiagramPathSpec([.moveTo(huge)]).writeSVGPathData(&output, offset: huge)
        #expect(output == "keep")
        circle.writeSVGPathData(&output, offset: Vec2(2, 3))
        #expect(output.hasPrefix("keepM2,-17C"))
        #expect(output.hasSuffix("Z"))
    }

    @Test func budgetsRejectWholeRecordsBeforeAnyTruncation() {
        let dense = PathBudget(maxCurvesPerBand: 24, maxTotalCurves: 512, maxProjectedAreaPx: 10_000_000)
        #expect(compileDiagramPath(bars(120), transform: uniform, budget: dense) == .failure(.bandCurveBudgetExceeded))
        let huge = PathBudget(maxCurvesPerBand: 600, maxTotalCurves: 600,
                              maxProjectedAreaPx: 100_000_000, maxRecordTexels: 1_000_000)
        #expect(huge.effectiveMaxRecordTexels == Int(UInt16.max))
        #expect(compileDiagramPath(bars(300, height: 100), transform: uniform, budget: huge) == .failure(.recordOffsetOverflow))
        let cases: [(PathBudget, PathFallbackReason)] = [
            (.default.withMaxTotalCurves(1), .totalCurveBudgetExceeded),
            (.default.withMaxCurvesPerBand(0), .bandCurveBudgetExceeded),
            (.default.withMaxRecordTexels(4), .recordOffsetOverflow),
            (.default.withMaxProjectedAreaPx(100), .projectedAreaBudgetExceeded),
            (.default.withMaxProjectedAreaPx(.nan), .projectedAreaBudgetExceeded),
        ]
        for (budget, reason) in cases {
            #expect(compileDiagramPath(circle, transform: uniform, budget: budget) == .failure(reason))
        }
        let flood = [.moveTo(Vec2.zero)] + Array(repeating: PathCommand.lineTo(.zero), count: 5000)
        let degenerate = DiagramPathSpec(flood + [.lineTo(Vec2(10, 0)), .lineTo(Vec2(10, 10)), .close])
        let unbounded = PathBudget(maxTotalCurves: .max)
        #expect(compileDiagramPath(degenerate, transform: uniform, budget: unbounded) == .failure(.totalCurveBudgetExceeded))
        #expect(compileDiagramPath(circle, transform: .uniform2D(scale: 20)) == .failure(.projectedAreaBudgetExceeded))
    }

    @Test func crossingAndRetracingAreRejectedButATangentCuspSurvives() throws {
        let contours = [
            [Vec2.zero, Vec2(20, 20), Vec2(20, 0), Vec2(0, 20)],
            [.zero, Vec2(20, 0), Vec2(10, 10), Vec2(20, 20), Vec2(0, 20), Vec2(10, 10)],
            [.zero, Vec2(20, 0), Vec2(10, 0), Vec2(0, 20)],
        ]
        for contour in contours {
            let spec = DiagramPathSpec.polygon(contour)
            #expect(compileDiagramPath(spec, transform: uniform) == .failure(.selfIntersecting))
        }
        let k: Float = 0.552_284_8
        let bow = DiagramPathSpec([
            .moveTo(Vec2(100, 0)),
            .cubicTo(c1: Vec2(100 - 10 * k, 0), c2: Vec2(90, 20 - 20 * k), to: Vec2(90, 20)),
            .cubicTo(c1: Vec2(90, 20 + 20 * k), c2: Vec2(100 - 10 * k, 40), to: Vec2(100, 40)),
            .lineTo(Vec2(10, 40)),
            .cubicTo(c1: Vec2(10 - 10 * k, 40), c2: Vec2(0, 20 + 20 * k), to: Vec2(0, 20)),
            .cubicTo(c1: Vec2(0, 20 - 20 * k), c2: Vec2(10 - 10 * k, 0), to: Vec2(10, 0)),
            .close,
        ])
        let compiled = try compileDiagramPath(bow, transform: uniform).get()
        #expect(compiled.stats.totalCurves > 0)
    }
}

extension DiagramPathTests {
    private func resolve(
        _ spec: DiagramPathSpec, store: OutlineStore, scale: Float = 1,
        budget: PathBudget = .default
    ) throws -> ResolvedAnalyticPath {
        switch store.resolveDiagramPath(spec, transform: .uniform2D(scale: scale), budget: budget) {
        case .analytic(let hit): return hit
        case .fallback(let reason): throw reason
        }
    }

    @Test func freshStoreAndClassificationHaveNoUploadsOrCacheEffects() {
        let store = OutlineStore()
        #expect(!store.hasRecords)
        #expect(store.rows == 0)
        #expect(store.usedTexels().isEmpty)
        #expect(store.diagramCache.count == 0)
        #expect(store.diagramCache.bytes == 0)
        #expect(store.diagramCache.gaugeBytes == 0)
        #expect(classifyDiagramPath(circle, transform: uniform, store: store) == .analyticFill)
        #expect(store.diagramCache.misses == 0)
        #expect(store.diagramCache.hits == 0)
        #expect(!store.hasRecords)
        store.setMaxTextureRows(1)
        #expect(classifyDiagramPath(circle, transform: uniform, store: store) == .fallbackTriangulated(.outlineStoreCapacity))
        #expect(!store.hasHeadroom(.max, reserveTexels: .max))
        store.setSupport(.unavailable)
        #expect(classifyDiagramPath(circle, transform: uniform, store: store) == .fallbackTriangulated(.outlinesUnavailable))
        #expect(store.resolveDiagramPath(circle, transform: uniform) == .fallback(.outlinesUnavailable))
    }

    @Test func uploadedRecordsShadeSolidShapesAndACompoundHole() throws {
        let shapes: [DiagramPathSpec] = [
            .ellipse(center: .zero, rx: 24, ry: 24),
            .roundedRect([-40, -20, 80, 40], radius: 10),
            .roundedRect([-50, -20, 100, 40], radius: 20),
            .polygon([Vec2(0, -20), Vec2(40, 0), Vec2(0, 20), Vec2(-40, 0)]),
        ]
        let store = OutlineStore()
        for spec in shapes {
            let resolved = try resolve(spec, store: store)
            let header = store.texel(resolved.record)
            #expect(header.x == resolved.record + 1)
            #expect(header.y == UInt32(resolved.stats.bandCount))
            for i in 0..<header.y {
                let band = store.texel(header.x + i)
                #expect(band.x - resolved.record <= UInt32(UInt16.max))
                #expect(band.y <= 24)
            }
            for zoom: Float in [1, 4] {
                let inside = OutlineCover.coverage(store: store, record: resolved.record, local: .zero, scale: zoom)
                let outside = OutlineCover.coverage(store: store, record: resolved.record,
                                                    local: SIMD2(200 * zoom, 0), scale: zoom)
                #expect(abs(inside - 1) < 0.0001)
                #expect(outside <= 0.0001)
            }
        }
        let ring = DiagramPathSpec([
            .moveTo(Vec2(-20, -20)), .lineTo(Vec2(20, -20)), .lineTo(Vec2(20, 20)), .lineTo(Vec2(-20, 20)), .close,
            .moveTo(Vec2(-8, -8)), .lineTo(Vec2(-8, 8)), .lineTo(Vec2(8, 8)), .lineTo(Vec2(8, -8)), .close,
        ])
        let resolved = try resolve(ring, store: store, scale: 2)
        let hole = OutlineCover.coverage(store: store, record: resolved.record, local: .zero, scale: 2)
        let solid = OutlineCover.coverage(store: store, record: resolved.record, local: SIMD2(28, 0), scale: 2)
        #expect(hole <= 0.0001)
        #expect(abs(solid - 1) < 0.0001)
        let (outline, _) = resolved.outlineAndRect(origin: Vec2(7, 15))
        #expect(outline.pen == SIMD2(7, 15))
        #expect(outline.scale == 2)
        #expect(outline.radius == 0)
        #expect(outline.zoom == 1)
    }

    @Test func limitsReserveGlyphSpaceAndResetReusesCompiledGeometry() throws {
        let store = OutlineStore()
        store.setMaxTextureRows(4)
        #expect(store.resolveDiagramPath(circle, transform: uniform) == .fallback(.outlineStoreCapacity))
        #expect(!store.hasRecords)
        #expect(!store.beginFrame(pinned: false))
        let low = PathBudget(minStoreHeadroomTexels: 0)
        let first = try resolve(circle, store: store, budget: low)
        #expect(store.diagramCache.misses == 2)
        #expect(store.diagramCache.hits == 0)
        let zoomed = try resolve(circle, store: store, scale: 3, budget: low)
        #expect(first.record == zoomed.record)
        #expect(store.diagramCache.hits == 1)
        let strict = low.withMaxCurvesPerBand(2)
        #expect(store.resolveDiagramPath(circle, transform: uniform, budget: strict) == .fallback(.bandCurveBudgetExceeded))
        let before = store.generation
        for i in 0..<400 { _ = store.hint(Array(repeating: Double(i), count: 11)) }
        #expect(store.usedTexels().count > Int(OutlineStore.width))
        store.setMaxTextureRows(1)
        #expect(!store.beginFrame(pinned: true))
        #expect(store.beginFrame(pinned: false))
        #expect(store.generation == before + 1)
        #expect(store.diagramTexelsUsed == 0)
        #expect(store.diagramCache.residentCount == 0)
        #expect(store.rows == 1)
        #expect(store.takeDirty()?.1.count == Int(OutlineStore.width) * 16)
        let hits = store.diagramCache.hits
        let reuploaded = try resolve(circle, store: store, budget: low)
        #expect(reuploaded.stats == first.stats)
        #expect(store.diagramCache.hits == hits + 1)
        store.reset()
        #expect(store.diagramTexelsUsed == 0)
        #expect(store.diagramCache.residentCount == 0)
        #expect(store.diagramCache.contains(circle))
        store.release()
        #expect(store.diagramCache.isEmpty)
        #expect(store.diagramCache.gaugeBytes == 0)
        store.reset()
        #expect(store.usedTexels().isEmpty)
    }

    @Test func entryAndByteLimitsEvictLeastRecentlyUsedGeometry() throws {
        let cache = DiagramPathCache(maxEntries: 3, maxBytes: 1024 * 1024)
        let specs = [10, 12, 14, 16].map { r in DiagramPathSpec.ellipse(center: .zero, rx: Float(r), ry: Float(r) * 0.8) }
        for s in specs.prefix(3) {
            let path = try compileDiagramPath(s, transform: uniform).get()
            #expect(cache.insertCompiled(s, compiled: path))
        }
        #expect(cache.count == 3)
        #expect(cache.lookupCompiled(specs[0]) != nil)
        let next = try compileDiagramPath(specs[3], transform: uniform).get()
        #expect(cache.insertCompiled(specs[3], compiled: next))
        #expect(cache.evictions == 1)
        #expect(cache.contains(specs[0]))
        #expect(!cache.contains(specs[1]))
        #expect(cache.contains(specs[2]))
        #expect(cache.contains(specs[3]))
        #expect(cache.gaugeBytes >= cache.bytes)
        cache.setLimits(maxEntries: 64, maxBytes: (cache.bytes / 3 + 128) * 2)
        #expect(cache.bytes <= cache.maxBytes)
        #expect(cache.count <= 2)
        let tiny = DiagramPathCache(maxEntries: 8, maxBytes: 32)
        #expect(!tiny.insertCompiled(specs[3], compiled: next))
        #expect(tiny.count == 0)
        #expect(tiny.bytes == 0)
        cache.release()
        cache.trimUnused()
        #expect(cache.gaugeBytes == 0)
    }

    @Test func aThousandFramesReuseMorePathsThanTheCPUCapacity() throws {
        let store = OutlineStore()
        let specs: [DiagramPathSpec] = (0..<300).map { i in
            let r = 8 + Float(i) * 0.25
            return .roundedRect([0, 0, r * 2, Float(20 + i % 7)], radius: 4)
        }
        let records = try specs.map { try resolve($0, store: store).record }
        let used = store.usedTexels().count
        let uploaded = store.diagramTexelsUsed
        #expect(used > 1)
        #expect(store.diagramCache.count == DiagramPathCache.defaultMaxEntries)
        #expect(store.diagramCache.residentCount == 300)
        #expect(store.diagramCache.evictions >= 44)
        for frame in 1..<1000 {
            for (i, spec) in specs.enumerated() {
                let resolved = try resolve(spec, store: store)
                if resolved.record != records[i] {
                    Issue.record("Frame \(frame), record \(i) was uploaded twice")
                    return
                }
            }
        }
        #expect(store.usedTexels().count == used)
        #expect(store.diagramTexelsUsed == uploaded)
        #expect(store.diagramCache.misses == 300)
        #expect(store.diagramCache.hits == 999 * 300)
    }

    @Test func failedAdmissionDoesNotLeaveOrphanedTexels() {
        let store = OutlineStore()
        store.diagramCache.setLimits(maxEntries: 0, maxBytes: .max)
        for _ in 0..<20 {
            #expect(store.resolveDiagramPath(circle, transform: uniform) == .fallback(.outlineStoreCapacity))
        }
        store.diagramCache.setLimits(maxEntries: 32, maxBytes: 32)
        #expect(classifyDiagramPath(circle, transform: uniform, store: store) == .fallbackTriangulated(.outlineStoreCapacity))
        #expect(store.resolveDiagramPath(circle, transform: uniform) == .fallback(.outlineStoreCapacity))
        #expect(store.diagramTexelsUsed == 0)
        #expect(store.usedTexels().isEmpty)
        store.diagramCache.setLimits(maxEntries: 32, maxBytes: 1_000_000)
        store.diagramCache.setMaxResidents(0)
        #expect(store.resolveDiagramPath(circle, transform: uniform) == .fallback(.outlineStoreCapacity))
        #expect(!store.hasRecords)
        store.diagramCache.setMaxResidents(32)
        store.setMaxDiagramTexels(120)
        var success = 0, failed = 0
        for i in 0..<40 {
            let s = DiagramPathSpec.ellipse(center: .zero, rx: 10 + Float(i) * 0.3, ry: 12)
            switch store.resolveDiagramPath(s, transform: uniform) {
            case .analytic: success += 1
            case .fallback(.outlineStoreCapacity): failed += 1
            case .fallback(let reason): Issue.record("Unexpected rejection \(reason)")
            }
        }
        #expect(success > 0 && failed > 0)
        #expect(store.diagramTexelsUsed <= 120)
        #expect(store.usedTexels().count <= 121)
        #expect(!store.beginFrame(pinned: false))
    }

    @Test func negativeCacheSeparatesBudgetSignaturesAndDoesNotRetainPaths() {
        let store = OutlineStore()
        let bow = DiagramPathSpec.polygon([.zero, Vec2(20, 20), Vec2(20, 0), Vec2(0, 20)])
        for _ in 1...2 {
            #expect(store.resolveDiagramPath(bow, transform: uniform) == .fallback(.selfIntersecting))
        }
        let grating = bars(25)
        for _ in 1...2 {
            #expect(store.resolveDiagramPath(grating, transform: uniform) == .fallback(.bandCurveBudgetExceeded))
        }
        #expect(!store.hasRecords)
        #expect(store.diagramCache.negativeHits == 2)
        #expect(store.diagramCache.rejectedCount == 2)
        #expect(store.diagramCache.misses == 2)
        let adjusted = PathBudget(maxCurvesPerBand: 80)
        #expect(store.resolveDiagramPath(grating, transform: uniform, budget: adjusted).choice.isAnalytic)
        #expect(store.diagramCache.rejectedCount == 1)
        for i in 1...300 {
            let next = bow.translated(Vec2(Float(i), 0))
            #expect(store.resolveDiagramPath(next, transform: uniform) == .fallback(.selfIntersecting))
        }
        #expect(store.diagramCache.rejectedCount == 256)
        store.release()
        #expect(store.diagramCache.gaugeBytes == 0)
        #expect(store.diagramCache.rejectedCount == 0)
    }
}
