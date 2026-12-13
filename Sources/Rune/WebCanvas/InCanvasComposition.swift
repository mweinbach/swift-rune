import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

extension InCanvas {
    struct ChromeStyle {
        var outer: MotionRect
        var content: MotionRect
        var scale: Float
        var titled: Bool
        var shadow: Bool
        var transparent: Bool
        var focused: Bool
        var dark: Bool
        var srgbBlend: Bool
        var closeHovered: Bool
        var closePressed: Bool
        var clearColor: SIMD4<Float>

        private func color(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ alpha: UInt8 = 255) -> SIMD4<Float> {
            let a = Float(alpha) / 255
            func channel(_ value: UInt8) -> Float {
                let s = Float(value) / 255
                let linear = s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
                return (srgbBlend ? s : linear) * a
            }
            return SIMD4(channel(r), channel(g), channel(b), a)
        }

        private var shadowParameters: (sigma: Float, dy: Float, opacity: Float) {
            let s = safeScale(scale)
            return (max(0.5, (focused ? 7 : 3) * s), (focused ? 10 : 4) * s, focused ? 0.36 : 0.22)
        }

        func shadowBounds(canvas: SIMD2<UInt32>) -> SIMD4<UInt32>? {
            guard canvas.x > 0, canvas.y > 0 else { return nil }
            let s = safeScale(scale)
            let pad = shadow ? ceil(shadowParameters.sigma * 3) + 2 : 2
            let x0 = max(0, floor(outer.x * s) - pad)
            let y0 = max(0, floor(outer.y * s) - pad)
            let x1 = min(Float(canvas.x), ceil(outer.right * s) + pad)
            let y1 = min(Float(canvas.y), ceil(outer.bottom * s) + pad + (shadow ? shadowParameters.dy : 0))
            guard x1 > x0, y1 > y0 else { return nil }
            func pixel(_ value: Float) -> UInt32 { UInt32(exactly: value) ?? UInt32.max }
            return SIMD4(pixel(x0), pixel(y0), pixel(x1), pixel(y1))
        }

        private func toPixels(_ rect: MotionRect) -> SIMD4<Float> {
            let s = safeScale(scale)
            return SIMD4((rect.x * s).rounded(), (rect.y * s).rounded(),
                         max(1, (rect.width * s).rounded()), max(1, (rect.height * s).rounded()))
        }

        private var pixelClip: SIMD4<Float> {
            let p = toPixels(content)
            return SIMD4(p.x, p.y, p.x + p.z, p.y + p.w)
        }

        private func clipped(_ clip: SIMD4<Float>, fade: SIMD4<UInt32>) -> SIMD4<Float> {
            let bounds = pixelClip
            if fade == .zero {
                return SIMD4(max(clip.x, bounds.x), max(clip.y, bounds.y),
                             min(clip.z, bounds.z), min(clip.w, bounds.w))
            }
            // A rounded/feathered mask is defined relative to its closed edges.
            // Moving those to the window boundary would distort its shape.
            var result = clip
            for i in 0..<4 where abs(clip[i]) >= 1e6 { result[i] = bounds[i] }
            return result
        }

        /// Appends shadow, frame, title bar, client and outer stroke in painter's
        /// order. Returns the client start for rebasing the frame's side tables.
        @discardableResult
        func append(_ source: [RenderInstance], to out: inout [RenderInstance],
                    glyphBase: Int = 0, imageBase: Int = 0) -> Int {
            let s = safeScale(scale)
            let window = toPixels(outer), client = toPixels(content)
            let r = titled ? min(cornerRadius * s, window.z * 0.5, window.w * 0.5) : 0
            let corners = SIMD4<Float>(repeating: r)
            out.reserveCapacity(out.count + source.count + (titled ? 9 : 2))
            func rect(_ bounds: SIMD4<Float>, _ radii: SIMD4<Float>, _ fill: SIMD4<Float>) {
                out.append(RenderInstance(rect: bounds, radii: radii, fill: fill, params: SIMD4(0, KIND_RECT, 0, 1)))
            }
            if shadow {
                let (sigma, dy, alpha) = shadowParameters
                out.append(RenderInstance(rect: window + SIMD4(0, dy, 0, 0), radii: corners,
                                          fill: color(0, 0, 0, UInt8((alpha * 255).rounded())),
                                          params: SIMD4(0, KIND_SHADOW, sigma, 1)))
            }
            if titled {
                let bg = dark ? (focused ? color(34, 36, 42) : color(28, 30, 35))
                              : (focused ? color(242, 243, 246) : color(232, 234, 238))
                if !transparent { rect(window, corners, bg) }
                let height = client.y - window.y
                if height > 0 {
                    rect(SIMD4(window.x, window.y, window.z, height), SIMD4(r, r, 0, 0), bg)
                    let line = min(height, max(1, s))
                    rect(SIMD4(window.x, client.y - line, window.z, line), .zero,
                         dark ? color(255, 255, 255, 28) : color(0, 0, 0, 26))
                }
                if let button = FrameMetrics(titled: true, resizable: false).closeButton(in: outer) {
                    let box = toPixels(button)
                    let side = min(box.z, box.w)
                    let fill = closePressed ? color(214, 62, 62) : closeHovered ? color(235, 82, 82)
                        : dark ? color(255, 255, 255, 24) : color(0, 0, 0, 20)
                    rect(box, SIMD4(repeating: side * 0.5), fill)
                    let ink = closeHovered || closePressed ? color(255, 255, 255, 245)
                        : dark ? color(225, 228, 234, 210) : color(48, 52, 60, 210)
                    let inset = max(2, side * 0.3)
                    let x0 = box.x + inset, x1 = box.x + box.z - inset
                    let y0 = box.y + inset, y1 = box.y + box.w - inset
                    if x1 > x0, y1 > y0 {
                        let line = max(0.6, 0.75 * s)
                        let pad = line + 1
                        let bounds = SIMD4(x0 - pad, y0 - pad, x1 - x0 + 2 * pad, y1 - y0 + 2 * pad)
                        for ends in [SIMD4(x0, y0, x1, y1), SIMD4(x1, y0, x0, y1)] {
                            out.append(RenderInstance(rect: bounds, radii: ends, fill: ink,
                                                      params: SIMD4(line, KIND_SEGMENT, 1, 1)))
                        }
                    }
                }
            }
            if !transparent && clearColor.w > 0 { rect(client, SIMD4(0, 0, r, r), clearColor) }
            let base = out.count
            for var instance in source {
                if instance.params.y != KIND_LAYER_END {
                    instance.translate(dx: client.x, dy: client.y)
                    instance.clip = clipped(instance.clip, fade: instance.fade)
                    if instance.params.y == KIND_GLYPH, instance.radii.w == 0 {
                        instance.params.z += Float(glyphBase)
                    } else if instance.params.y == KIND_IMAGE {
                        instance.params.x += Float(imageBase)
                    }
                }
                out.append(instance)
            }
            if titled {
                let stroke = dark ? color(255, 255, 255, focused ? 64 : 32) : color(0, 0, 0, focused ? 58 : 30)
                out.append(RenderInstance(rect: window, radii: corners, border: stroke,
                                          params: SIMD4(max(1, s), KIND_RECT, 0, 1)))
            }
            return base
        }

        /// A child owns its own atlases, stream receipts and marker indices.
        /// Browser and CPU adapters share the flattened order, with page indices
        /// adjusted here so equal page numbers from different clients never alias.
        func appendFrame(_ child: RenderFrame, to target: inout RenderFrame) {
            var glyphBase = 0, imageBase = 0
            if child.usesGlyphAtlasMasks {
                var pages = target.glyphPages
                if pages.isEmpty { pages = [target.glyphs] }
                glyphBase = pages.count
                let additions = child.glyphPages
                pages.append(contentsOf: additions.isEmpty ? [child.glyphs] : additions)
                target.glyphPages = pages
                target.glyphGeneration = UploadSerial.next()
            }
            if child.instances.contains(where: { $0.params.y == KIND_IMAGE }) {
                if target.imagePages.isEmpty { target.imagePages = [target.images] }
                imageBase = target.imagePages.count
                target.imagePages.append(contentsOf: child.imagePages.isEmpty ? [child.images] : child.imagePages)
                target.imageRevision = UploadSerial.next()
            }
            let base = append(child.instances, to: &target.instances, glyphBase: glyphBase, imageBase: imageBase)
            if !target.marks.isEmpty || !child.marks.isEmpty {
                target.marks.append(contentsOf: repeatElement(0, count: max(0, base - target.marks.count)))
                target.marks.append(contentsOf: child.marks.prefix(child.instances.count))
                target.marks.append(contentsOf: repeatElement(0, count: max(0, target.instances.count - target.marks.count)))
            }
            target.residentTracker = nil
            let start = UInt32(base)
            let client = toPixels(content)
            let delta = SIMD4(client.x, client.y, 0, 0)
            for var draw in child.surfaces {
                draw.beforeInstance += start
                draw.rect += delta
                var temp = RenderInstance(clip: draw.clip)
                temp.translate(dx: client.x, dy: client.y)
                draw.clip = clipped(temp.clip, fade: draw.clipFade)
                draw.fadeOrigin += SIMD2(client.x, client.y)
                target.surfaces.append(draw)
            }
            for var material in child.materials {
                let r = material.rect
                material.rect = .fromXYWH(r.x + content.x, r.y + content.y, r.width, r.height)
                target.materials.append(material)
            }
            for var draw in child.elementShaders {
                draw.layerInstance += start
                let slots = base..<target.instances.count
                draw.translate(dx: client.x, dy: client.y, in: &target.instances,
                               subtree: slots, hint: Int(draw.layerInstance))
                target.elementShaders.append(draw)
            }
            for var draw in child.filters.layerMasks {
                draw.layerInstance += start
                target.filters.layerMasks.append(draw)
            }
            for var draw in child.filters.layerMotionBlurs {
                draw.layerInstance += start
                target.filters.layerMotionBlurs.append(draw)
            }
            for var draw in child.filters.layerDropShadows {
                draw.shiftInstances(from: 0, by: start)
                draw.translate(dx: client.x, dy: client.y)
                target.filters.layerDropShadows.append(draw)
            }
            for var draw in child.filters.layerScrollFadeBlurs {
                draw.shiftInstances(from: 0, by: start)
                draw.translate(dx: client.x, dy: client.y)
                if target.instances.indices.contains(Int(draw.layerInstance)) {
                    target.instances[Int(draw.layerInstance)].uv = packU64ToFloat4(draw.stateHash)
                }
                target.filters.layerScrollFadeBlurs.append(draw)
            }
            for var draw in child.filters.backdropFilters {
                draw.instance += start
                target.filters.backdropFilters.append(draw)
            }
        }
    }

    /// Source-over for premultiplied browser readback buffers, including a
    /// clipped final row/column when the window straddles an edge.
    static func compositeBGRAOver(_ source: [UInt8], size: SIMD2<Int>, onto target: inout [UInt8],
                                  targetSize: SIMD2<Int>, origin: SIMD2<Int>) {
        let sw = size.x, sh = size.y, dw = targetSize.x, dh = targetSize.y
        guard sw > 0, sh > 0, dw > 0, dh > 0, origin.x >= 0, origin.y >= 0,
              origin.x < dw, origin.y < dh, source.count / 4 / sw >= sh,
              target.count / 4 / dw >= dh else { return }
        for row in 0..<min(sh, dh - origin.y) {
            var dst = ((origin.y + row) * dw + origin.x) * 4
            var src = row * sw * 4
            for _ in 0..<min(sw, dw - origin.x) {
                let inv = 255 - Int(source[src + 3])
                if inv < 255 {
                    for c in 0..<4 {
                        let value = Int(source[src + c]) + (Int(target[dst + c]) * inv + 127) / 255
                        target[dst + c] = UInt8(clamping: value)
                    }
                }
                dst += 4
                src += 4
            }
        }
    }
}
