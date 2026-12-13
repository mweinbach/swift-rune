import Foundation
import RuneRef
import Testing
@testable import Rune

private func unitImage(_ x: Float = 0, y: Float = 0, width: Float = 8, height: Float = 8,
                       flags: UInt32 = IMAGE_FLAG_PREMULTIPLIED) -> RenderInstance {
    RenderInstance(rect: SIMD4(x, y, width, height), fill: SIMD4(repeating: 1),
                   params: SIMD4(0, KIND_IMAGE, Float(flags), 1), uv: SIMD4(0, 0, width, height))
}

@Suite("Exact unit image promotion")
struct ImageFastTests {
    @Test func onlyWholeClampedCoordinatesAndBoundedResidualsPromote() {
        let base = unitImage(-16, y: 10, width: 96, height: 30)
        #expect(isUnitAlignedImage(base) && isPromotableUnitImage(base))
        #expect(isFastImage(base) && RunKind.of(base) == .fastImage)
        #expect(RunKind.of(unitImage(width: 64, height: 64)) == .fastImageLarge)
        #expect(RunKind.of(unitImage(width: 64, height: 64, flags: IMAGE_FLAG_NEAREST)) == .imageLarge)
        let invalid: [(inout RenderInstance) -> Void] = [
            { $0.params.y = KIND_RECT }, { $0.params.z = .nan }, { $0.params.z = 256 },
            { $0.params.w = 17 }, { $0.params.w = -1 }, { $0.uv.x = -1 },
            { $0.uv.y = 1.2 }, { $0.uv.y = MAX_CLAMPED_ORIGIN + 8 },
            { $0.rect.y = 4.25 }, { $0.rect.x = .infinity }, { $0.rect.y = -(MAX_CLAMPED_ORIGIN + 1) },
            { $0.rect.z = 0 }, { $0.rect.w = 0.5 }, { $0.rect.z = 16_385 },
            { $0.uv.z += 1 }, { $0.uv.w = -.infinity }, { $0.uv.w = -30 },
            { $0.uv.z -= UNIT_SPAN_EPS * 2 }
        ]
        for mutate in invalid {
            var candidate = base
            mutate(&candidate)
            #expect(!isUnitAlignedImage(candidate))
        }
        var residual = base
        residual.uv.z += UNIT_SPAN_EPS
        residual.uv.w -= UNIT_SPAN_EPS
        #expect(isPromotableUnitImage(residual))
        let nearest = unitImage(flags: IMAGE_FLAG_NEAREST)
        #expect(isUnitAlignedImage(nearest) && !isPromotableUnitImage(nearest))
    }

    @Test func wrappedImagesRequireExactIntegralTiles() {
        var tile = unitImage()
        tile.rect = SIMD4(-3.5, -7.25, 54.75, 100)
        tile.border = SIMD4(-8, 17, 8, 8)
        for mode: Float in [2, 3, 4] {
            tile.params.w = mode
            #expect(isPromotableUnitImage(tile))
            var bad = tile
            bad.border.z += UNIT_SPAN_EPS
            #expect(!isUnitAlignedImage(bad))
            bad = tile
            bad.border.x = MAX_WRAPPED_COORD + 2
            #expect(!isUnitAlignedImage(bad))
            bad = tile
            bad.rect.w = MAX_WRAPPED_COORD + 32
            #expect(!isUnitAlignedImage(bad))
            bad = tile
            bad.uv.y = 0.5
            #expect(!isUnitAlignedImage(bad))
        }
    }

    @Test func fastShaderGatesRoundedClipsAndColorModes() {
        var i = unitImage()
        i.clip = SIMD4(2, 3, 55, 75)
        i.roundClip(8)
        #expect(isFastImage(i))
        i.roundClip(-8)
        #expect(!isFastImage(i))
        let invalid: [(inout RenderInstance) -> Void] = [
            { $0.fade.z = 1 }, { $0.fill.w = -.infinity }, { $0.radii.w = -4 },
            { $0.rect.z = 0 }, { $0.uv.y = 1_048_577 }, { $0.uv.z = -1 },
            { $0.params.w = 2 }, { $0.params.z = Float(IMAGE_FLAG_DISPLAY_P3 | IMAGE_FLAG_PREMULTIPLIED) },
            { $0.params.z = Float(IMAGE_FLAG_TINT) }
        ]
        for mutate in invalid {
            var item = unitImage()
            mutate(&item)
            #expect(!isFastImage(item))
        }
    }

    @Test func boundedScratchCopiesOnlyMiddleAndPreservesAllOtherFlags() throws {
        var scaled = unitImage()
        scaled.uv.z = 8.5
        var scratch: [RenderInstance] = []
        let nearest = unitImage(flags: IMAGE_FLAG_NEAREST)
        let plain: [RenderInstance] = [.zero, scaled, nearest]
        #expect(preparePromotedSubslice(plain[...], scratch: &scratch) == nil)
        #expect(scratch.capacity == 0)
        let a = unitImage(flags: IMAGE_FLAG_BT2020 | IMAGE_FLAG_TINT)
        let b = unitImage(flags: IMAGE_FLAG_DISPLAY_P3 | IMAGE_FLAG_PREMULTIPLIED)
        let items = plain + [a, .zero, nearest, b] + plain
        let slice = items[1..<9]
        let region = try #require(preparePromotedSubslice(slice, scratch: &scratch))
        #expect(region == 2..<6 && scratch.count == 4)
        #expect(scratch[0].params.z == Float(IMAGE_FLAG_BT2020 | IMAGE_FLAG_TINT | IMAGE_FLAG_NEAREST))
        #expect(scratch[1] == .zero && scratch[2] == nearest)
        #expect(scratch[3].params.z == Float(IMAGE_FLAG_DISPLAY_P3 | IMAGE_FLAG_PREMULTIPLIED | IMAGE_FLAG_NEAREST))
        #expect(items[3] == a && items[6] == b)
        var offsets: [Int] = [], sizes: [Int] = []
        writePromoted(slice, start: 32, scratch: &scratch) { offset, bytes in
            offsets.append(offset)
            sizes.append(bytes.count)
        }
        #expect(offsets == [32 * 128, 34 * 128, 38 * 128] && sizes == [256, 512, 256])
        #expect(scratch.isEmpty)
    }

    @Test func prefixAndMergedEvidenceMatchUnknownIncludingNonzeroSliceBase() {
        let items: [RenderInstance] = [.zero, .zero, .zero, unitImage(), .zero, .zero, unitImage(), .zero]
        let mixed = items.dropFirst()
        var left = SpanImageScan.provenNone, right = SpanImageScan.provenNone
        for (index, item) in mixed.prefix(4).enumerated() { left.observe(offset: index, instance: item) }
        for (index, item) in mixed.dropFirst(4).enumerated() { right.observe(offset: index, instance: item) }
        #expect(left == .bounds(first: 2, last: 2) && right == .bounds(first: 1, last: 1))
        let prefix = left.truncated(at: 4)
        left.mergeShifted(prefixLength: 4, next: right)
        #expect(left == .bounds(first: 2, last: 5))
        var partial = SpanImageScan.provenNone
        partial.mergeShifted(prefixLength: 1, next: .prefix(scanned: 3, bounds: 1...1))
        #expect(partial == prefix)
        for hint in [left, prefix, .unknown, .bounds(first: -1, last: 9), .prefix(scanned: 1, bounds: nil)] {
            #expect(hint.resolved(in: mixed) == 2..<6)
        }
        var remain = SpanImageScan.provenNone
        remain.mergeShifted(prefixLength: 2, next: .unknown)
        #expect(remain == .prefix(scanned: 2, bounds: nil))
        remain.mergeShifted(prefixLength: 2, next: left)
        #expect(remain == .prefix(scanned: 2, bounds: nil))
    }

    @Test func fingerprintsDetectOneChangedBitAtEveryWordAndUnalignedOffset() {
        let count = 64 * InstanceBytes.stride
        var original = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 107 &+ 57) }
        let expected = original.withUnsafeBytes { InstanceBlockDigest.hashBytes($0) }
        for offset in 0..<16 {
            var shifted = Array(repeating: UInt8(0x42), count: offset)
            shifted.append(contentsOf: original)
            let actual = shifted.withUnsafeBytes { raw in
                InstanceBlockDigest.hashBytes(UnsafeRawBufferPointer(rebasing: raw[offset...]))
            }
            #expect(actual.0 == expected.0 && actual.1 == expected.1)
        }
        for index in 0..<(count / 4) {
            let byte = 4 * index + index % 4
            let bit = UInt8(1) << UInt8(index % 8)
            original[byte] ^= bit
            let changed = original.withUnsafeBytes { InstanceBlockDigest.hashBytes($0) }
            #expect(changed.0 != expected.0 || changed.1 != expected.1)
            original[byte] ^= bit
        }
    }

    @Test func blockFingerprintsAndBatchClassificationUseIndependentEvidence() {
        let items = [RenderInstance](repeating: .zero, count: 64)
        let block = InstanceBlockDigest.blocks(items)[0]
        #expect(MemoryLayout<InstanceBlockDigest>.stride == 24)
        #expect(block.first == 0x4841_f743_bcb6_de40 && block.second == 0xc7c8_ea0a_afea_0c11)
        // A zero instance passes the rectangular fast-path checks. Rust
        // hashes 64 RectFast discriminants (2) in this block.
        #expect(RunKind.of(.zero) == .rectFast)
        #expect(block.batch == 0x9e61_29d5_0df4_d1f8)
        let plain = items.map { value -> RenderInstance in
            var item = value
            item.radii.x = -1
            return item
        }
        #expect(InstanceBlockDigest.blocks(plain)[0].batch == 0x9aa5_63e4_c418_14bf)
        var next = items
        next[42].fill.w = -0.0
        let signed = InstanceBlockDigest.blocks(next)[0]
        #expect(signed != block && signed.batch == block.batch)
        next[42].rect = SIMD4(0, 0, 64, 64)
        #expect(InstanceBlockDigest.blocks(next)[0].batch != block.batch)
        next[42] = unitImage()
        let (key, scan) = InstanceBlockDigest.hashBatchAndImages(next[...])
        #expect(scan == .bounds(first: 42, last: 42))
        next[42].params.x = 3
        #expect(InstanceBlockDigest.blocks(next)[0].batch != key)
    }

    private func plan(_ items: [RenderInstance], previous: InstanceUploadBaseline?, shadow: Bool) -> InstanceWritePlan {
        let scene = RenderFrame(width: 2048, height: 128, instances: items)
        let env = UploadEnvironment(scene, device: 22, bufferGen: 41, bufferSize: 1024 * 128)
        return InstanceWritePlan(previous: previous, instances: items, stream: nil, environment: env, keepShadow: shadow)
    }

    @Test func blockScanAndShadowDiffKeepGpuBytesExactThroughMixedChanges() {
        for shadow in [false, true] {
            var baseline: InstanceUploadBaseline?
            var items = Array(repeating: RenderInstance.zero, count: 259)
            var resident = [UInt8](repeating: 0xAB, count: 500 * 128)
            var scratch: [RenderInstance] = []
            var gl = ImagePromotionScratch()
            for step in 0..<34 {
                if step == 8 { items.removeLast(29) }
                if step == 14 { items += Array(repeating: .zero, count: 45) }
                if step % 7 != 1 {
                    let index = step * 97 % items.count
                    items[index] = unitImage(Float(step), flags: UInt32(step % 16))
                    items[((step + 1) * 41) % items.count].fill.y = Float(step)
                    items[(step + 63) % items.count] = step % 3 == 0 ? unitImage() : .zero
                }
                let delta = plan(items, previous: baseline, shadow: shadow)
                let hints = delta.scans(for: delta.spans)
                #expect(hints.count == delta.spans.count)
                gl.prepare(items, spans: delta.spans, scans: hints)
                for (index, span) in delta.spans.enumerated() {
                    #expect(hints[index].resolved(in: items[span]) == SpanImageScan.unknown.resolved(in: items[span]))
                    writePromoted(items[span], start: span.lowerBound, scratch: &scratch, scan: hints[index]) {
                        offset, bytes in
                        resident.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
                    }
                }
                var expected = items
                for i in expected.indices where isPromotableUnitImage(expected[i]) {
                    expected[i].params.z = Float(UInt32(expected[i].params.z) | IMAGE_FLAG_NEAREST)
                }
                let equal = expected.withUnsafeBytes { bytes in resident.prefix(bytes.count).elementsEqual(bytes) }
                #expect(equal, "step \(step), CPU shadow \(shadow)")
                for offset in stride(from: 0, to: gl.spans.count, by: 3) {
                    let first = Int(gl.spans[offset]), length = Int(gl.spans[offset + 1]), start = Int(gl.spans[offset + 2])
                    #expect(gl.copies[start..<(start + length)].elementsEqual(expected[first..<(first + length)]))
                }
                baseline = delta.baseline
            }
        }
    }

    @Test func structuralScopesDistinguishColorEditsAndMarkerChanges() {
        let layer = RenderInstance.beginLayer(bounds: SIMD4(0, 0, 40, 40), clip: NO_CLIP)
        let scene: [RenderInstance] = [.zero, layer, unitImage(), layer, .zero, .endLayer(), .endLayer(), .zero]
        let base = plan(scene, previous: nil, shadow: true)
        #expect(base.baseline.scopes == [1...6])
        var next = scene
        next[2].fill.y = 0.4
        let color = plan(next, previous: base.baseline, shadow: true)
        #expect(color.outcome.layersTouched && !color.outcome.layerStructureChanged && !color.outcome.rebatch)
        next[7].fill.x = 0.3
        let outside = plan(next, previous: color.baseline, shadow: true)
        #expect(!outside.outcome.layersTouched && !outside.outcome.layerStructureChanged)
        next[1] = .zero
        let marker = plan(next, previous: outside.baseline, shadow: true)
        #expect(marker.outcome.layersTouched && marker.outcome.layerStructureChanged && marker.outcome.rebatch)
    }
}

#if canImport(CRuneOffscreenGL) || canImport(Metal)
@MainActor
@Suite("GPU unit-image uploads")
struct ImagePromotionGPUTests {
    @Test func promotedClampWrapAndMixedGlyphFramesMatchBilinearReadback() throws {
        let gpu = try OffscreenGPURenderer()
        var texels: [UInt8] = []
        for index in 0..<64 {
            texels.append(UInt8(index * 3))
            texels.append(UInt8(truncatingIfNeeded: index * 57))
            texels.append(UInt8(255 - index))
            texels.append(255)
        }
        let atlas = RGBA8Atlas(width: 8, height: 8, texels: texels)
        let glyphs = R8Atlas(width: 8, height: 8, texels: (0..<64).map { UInt8($0 * 4) })
        func promote(_ value: Bool) {
            #if canImport(Metal)
            gpu.metal.renderEngine.uploader.promoteUnitImages = value
            #else
            gpu.gl.promoteUnitImages = value
            #endif
        }
        var clamped = unitImage(2, y: 3)
        clamped.uv.z += UNIT_SPAN_EPS / 4
        var repeated = unitImage(20, y: 2)
        repeated.rect.z = 18
        repeated.border = SIMD4(21, 4, 8, 8)
        repeated.params.w = 3
        var fractional = unitImage(44.25, y: 2)
        fractional.uv.z = 5.5
        let masks = (0..<10).map { i in
            RenderInstance(rect: SIMD4(Float(i * 5), 16, 4, 5), fill: SIMD4(1, 1, 1, 1),
                           params: SIMD4(0, KIND_GLYPH, 0, 0.9))
        }
        for srgb in [true, false] {
            var frame = RenderFrame(width: 56, height: 32, srgbBlend: srgb, glyphs: glyphs, images: atlas,
                                    instances: [clamped] + masks + [fractional, repeated])
            let before = frame.instances
            promote(true)
            let promoted = try gpu.renderOffscreen(frame)
            #if !canImport(Metal)
            #expect(gpu.gl.promotedUploadItems == 2)
            #endif
            #expect(frame.instances == before)
            promote(false)
            let ordinary = try gpu.renderOffscreen(frame)
            #expect(promoted.rgba == ordinary.rgba)
            frame.instances[0].rect.x += 1
            frame.instances[12].params.w = 4
            promote(true)
            let moved = try gpu.renderOffscreen(frame)
            promote(false)
            let baseline = try gpu.renderOffscreen(frame)
            #expect(moved.rgba == baseline.rgba && moved.rgba != promoted.rgba)
        }
    }
}
#endif
