// rune-core/src/vector/lottie/lower.rs
import Foundation
import RuneMotion

private struct LottieComposition {
    let start, end: Double
    let duration: Float
    let precomps: [String: [LottieJSON]]
}

extension LottieLowering {
    func parse(_ bytes: [UInt8], archive: DotLottieLimits = .init(),
               resolver: (LottieImageAsset) -> [UInt8]? = { _ in nil }) throws -> LottieAnimation {
        guard let root = try LottieJSON.parse(bytes, limits: limits).object else {
            throw LottieError.invalidDocument("root must be a JSON object")
        }
        guard let width = root["w"]?.float else { throw LottieError.invalidDocument("missing or invalid canvas width `w`") }
        guard let height = root["h"]?.float else { throw LottieError.invalidDocument("missing or invalid canvas height `h`") }
        guard width > 0, height > 0, width <= limits.maxDimension, height <= limits.maxDimension else {
            throw LottieError.dimensionOutOfBounds(width: width, height: height, max: limits.maxDimension)
        }
        guard let rate = root["fr"]?.double else { throw LottieError.invalidDocument("missing or invalid frame rate `fr`") }
        guard rate > 0, rate <= 1_000 else { throw LottieError.invalidFrameRate(rate) }
        guard let start = root["ip"]?.double else { throw LottieError.invalidDocument("missing or invalid in-point `ip`") }
        guard let end = root["op"]?.double else { throw LottieError.invalidDocument("missing or invalid out-point `op`") }
        let duration = Float((end - start) / rate)
        guard end >= start, duration.isFinite else { throw LottieError.invalidFrameRange(inFrame: start, outFrame: end) }
        let name = root.trimmed("nm")
        let (precomps, images) = try parseAssets(root["assets"]?.array ?? [], archive, resolver: resolver)
        var markers: [LottieMarker] = []
        for item in (root["markers"]?.array ?? []).prefix(max(0, limits.maxMarkers)) {
            guard let m = item.object, let name = m.trimmed("cm"), let frame = m["tm"]?.double else { continue }
            markers.append(.init(name: name, frame: frame, durationFrames: max(0, m["dr"]?.double ?? 0)))
        }
        let comp = LottieComposition(start: start, end: end, duration: duration, precomps: precomps)
        let time = LottieTimeMap(compIp: start, frameRate: rate)
        var scene = VectorScene(width, height).durationSecs(duration)
        if let layers = root["layers"]?.array {
            scene.nodes = try lowerLayers(layers, comp, time, stack: [])
        }
        var cost = LottieCost()
        cost.include(scene.nodes)
        cost.addBytes(MemoryLayout<VectorScene>.stride + MemoryLayout<LottieAnimation>.stride)
        cost.addBytes(name?.utf8.count ?? 0)
        for marker in markers { cost.addBytes(MemoryLayout<LottieMarker>.stride + marker.name.utf8.count) }
        for warning in warnings { cost.addBytes(MemoryLayout<LottieWarning>.stride + warning.detail.utf8.count) }
        for image in images {
            cost.addBytes(MemoryLayout<LottieImageAsset>.stride + image.id.utf8.count + image.dir.utf8.count + image.path.utf8.count)
            cost.addBytes(image.bytes?.count ?? 0)
        }
        return LottieAnimation(name: name, frameRate: rate, inFrame: start, outFrame: end, scene: scene,
                               markers: markers, warnings: warnings, imageAssets: images, estimatedBytes: cost.bytes)
    }

    private func lowerLayers(_ layers: [LottieJSON], _ comp: LottieComposition, _ time: LottieTimeMap,
                             stack: [String]) throws -> [VectorNode] {
        // Count hidden layers and non-objects too. Shared precomps are charged at each expansion.
        try countLayers(layers.count)
        try walk(max(1, layers.count))
        var byIndex: [Int: Int] = [:], sources: Set<Int> = []
        for (i, entry) in layers.enumerated() {
            guard let o = entry.object else { continue }
            if let id = o["ind"]?.int { byIndex[id] = i }
            if o.flag("td") { sources.insert(i) }
        }
        func source(_ o: LottieObject, _ index: Int) -> Int? {
            if let id = o["tp"]?.int { return byIndex[id] }
            return index > 0 ? index - 1 : nil
        }
        for (i, entry) in layers.enumerated() {
            if let o = entry.object, (1...4).contains(o["tt"]?.int ?? 0), let src = source(o, i) {
                sources.insert(src)
            }
        }
        var mattes: [Int: Track<Path>?] = [:]
        var result: [VectorNode] = []
        for i in layers.indices.reversed() where !sources.contains(i) {
            guard let o = layers[i].object, !o.flag("hd"), let type = layerType(o) else { continue }
            let start = Float(max(0, time.seconds(o["ip"]?.double ?? comp.start)))
            let end = Float(max(0, time.seconds(o["op"]?.double ?? comp.end)))
            guard end > start + 1e-6 else { continue }
            let children = try layerChildren(o, type, comp, time, stack: stack)
            guard !children.isEmpty else { continue }
            let (xform, opacity) = try transform(o["ks"], time)
            var group = VectorGroup().transform(xform).opacity(opacity)
            group.name = o["nm"]?.string
            if start > 1e-4 || (comp.duration > 0 && end + 1e-4 < comp.duration) {
                group = group.timeRange(start, end)
            }
            group.clip = try mask(o, time)
            group.children = children
            if let tt = o["tt"]?.int, (1...4).contains(tt) {
                let mode: VectorMatteMode = switch tt {
                case 1: .alpha
                case 2: .alphaInverted
                case 3: .luma
                default: .lumaInverted
                }
                if mode != .alpha {
                    warn(.unsupportedMatteMode, "inverted and luma track mattes degrade on the shape backend")
                }
                if let src = source(o, i) {
                    let matte: Track<Path>?
                    if let cached = mattes[src] {
                        if let p = cached {
                            try countVertices(p.lottieSum(\.lottieVertexCount))
                            try countKeys(p.keyCount)
                        }
                        matte = cached
                    } else {
                        matte = try layers[src].object.flatMap { try mattePath($0, time) }
                        // Store negative lookups to bound repeated walks of empty matte groups.
                        mattes.updateValue(matte, forKey: src)
                    }
                    if let matte { group = VectorGroup().matte(VectorMatte(mode, matte)).group(group) }
                }
            }
            var visited: Set<Int> = []
            if let id = o["ind"]?.int { visited.insert(id) }
            var parent = o["parent"]?.int, hops = 0
            while let id = parent {
                guard hops < VectorScene.maxGroupDepth / 2, visited.insert(id).inserted else {
                    warn(.parentCycleBroken, "cyclic layer parent chain broken")
                    break
                }
                guard let pos = byIndex[id], let p = layers[pos].object else { break }
                group = try VectorGroup().transform(transform(p["ks"], time).0).group(group)
                parent = p["parent"]?.int
                hops += 1
            }
            result.append(.group(group))
        }
        return result
    }

    private func layerType(_ layer: LottieObject) -> Int? {
        if layer.flag("ddd") { warn(.threeDLayerFlattened, "3D layers are flattened to 2D") }
        if (layer["bm"]?.int ?? 0) != 0 {
            warn(.unsupportedBlendMode, "non-normal blend modes degrade to source-over")
        }
        if layer["ef"]?.array?.isEmpty == false { warn(.unsupportedEffect, "layer effects are ignored") }
        let type = layer["ty"]?.int ?? -1
        switch type {
        case 0, 1, 4: return type
        case 3: break
        case 2: warn(.imageLayerSkipped, "image layers are skipped")
        case 5: warn(.textLayerSkipped, "text layers are skipped")
        default: warn(.unsupportedLayerType, "unsupported layer type skipped")
        }
        return nil
    }

    private func layerChildren(_ layer: LottieObject, _ type: Int, _ comp: LottieComposition,
                               _ time: LottieTimeMap, stack: [String]) throws -> [VectorNode] {
        switch type {
        case 4:
            return try shapes(layer["shapes"]?.array ?? [], time, depth: stack.count + 1)
        case 1:
            let w = layer["sw"]?.float ?? 0, h = layer["sh"]?.float ?? 0
            guard w > 0, h > 0 else { return [] }
            try countShapes()
            let color = layer.trimmed("sc").flatMap { Color.hex($0) } ?? .black
            return [.shape(VectorShape.rect(SIMD4(0, 0, w, h)).fillColor(color))]
        case 0:
            guard let id = layer["refId"]?.string else {
                warn(.missingPrecompAsset, "precomp layer missing refId")
                return []
            }
            guard !stack.contains(id), stack.count < min(limits.maxPrecompDepth, VectorScene.maxGroupDepth) else {
                throw LottieError.precompDepthExceeded(max: limits.maxPrecompDepth)
            }
            guard let layers = comp.precomps[id] else {
                warn(.missingPrecompAsset, "precomp asset not found")
                return []
            }
            let child = time.child(layer["st"]?.double ?? 0, layer["sr"]?.double ?? 1)
            return try lowerLayers(layers, comp, child, stack: stack + [id])
        default: return []
        }
    }

    private func mask(_ layer: LottieObject, _ time: LottieTimeMap) throws -> VectorClip? {
        guard let masks = layer["masksProperties"]?.array else { return nil }
        try walk(masks.count)
        var clip: VectorClip?
        for item in masks {
            guard let mask = item.object else { continue }
            let mode = mask["mode"]?.string ?? "a"
            if mode == "n" { continue }
            if mode == "a", !mask.flag("inv"), clip == nil {
                clip = VectorClip(try path(mask["pt"], false, time))
            } else {
                warn(.unsupportedMaskMode, "non-additive, inverted, or stacked masks degrade to primary additive clip")
            }
        }
        return clip
    }

    private func mattePath(_ layer: LottieObject, _ time: LottieTimeMap) throws -> Track<Path>? {
        let xform = try transform(layer["ks"], time).0
        let local: Track<Path>
        switch layer["ty"]?.int {
        case 1:
            let w = layer["sw"]?.float ?? 0, h = layer["sh"]?.float ?? 0
            guard w > 0, h > 0 else { return nil }
            local = Track(roundedRectPath(SIMD4(0, 0, w, h), .zero))
        case 4:
            guard let path = try firstShapePath(layer["shapes"]?.array ?? [], time, depth: 0) else { return nil }
            local = path
        default: return nil
        }
        return try transformed(local, xform)
    }

    private func firstShapePath(_ items: [LottieJSON], _ time: LottieTimeMap, depth: Int) throws -> Track<Path>? {
        guard depth < VectorScene.maxGroupDepth / 2 else { return nil }
        try walk(items.count)
        for item in items {
            guard let o = item.object, !o.flag("hd") else { continue }
            switch o["ty"]?.string {
            case "sh": return try path(o["ks"], o["d"]?.int == 3, time)
            case "rc":
                let c = try vec(o["p"], .zero, 1, time), s = try vec(o["s"], .zero, 1, time)
                let r = try scalar(o["r"], 0, 1, time)
                let times = c.keys.map(\.time) + s.keys.map(\.time) + r.keys.map(\.time)
                return try samplePath(c.isConstant && s.isConstant && r.isConstant ? [] : times) { t in
                    let center = c.sample(t), size = s.sample(t)
                    let bounds = SIMD4(center.x - size.x * 0.5, center.y - size.y * 0.5, size.x, size.y)
                    return roundedRectPath(bounds, SIMD4(repeating: max(0, r.sample(t))))
                }
            case "el":
                let c = try vec(o["p"], .zero, 1, time), r = try vec(o["s"], .zero, 0.5, time)
                let times = c.keys.map(\.time) + r.keys.map(\.time)
                return try samplePath(c.isConstant && r.isConstant ? [] : times) { ellipsePath(c.sample($0), r.sample($0)) }
            case "gr":
                guard let sub = o["it"]?.array else { continue }
                let xform = try groupTransform(sub, time).0
                if let path = try firstShapePath(sub, time, depth: depth + 1) { return try transformed(path, xform) }
            default: continue
            }
        }
        return nil
    }

    private func transformed(_ path: Track<Path>, _ xform: Track<VectorTransform2D>) throws -> Track<Path> {
        let times = path.keys.map(\.time) + xform.keys.map(\.time)
        return try samplePath(path.isConstant && xform.isConstant ? [] : times, countFirst: false) {
            transformPath(path.sample($0), xform.sample($0).toAffine())
        }
    }

    private func samplePath(_ times: [Float], countFirst: Bool = true, sample: (Double) -> Path) throws -> Track<Path> {
        if times.isEmpty {
            let p = sample(0)
            if countFirst { try countVertices(p.lottieVertexCount) }
            return Track(p)
        }
        var keys: [TrackKey<Path>] = []
        for t in uniqueTimes(times) {
            let p = sample(Double(t))
            if countFirst || !keys.isEmpty { try countVertices(p.lottieVertexCount) }
            keys.append(TrackKey(t, p))
        }
        return Track.tryFromKeys(keys) ?? Track(sample(0))
    }
}
