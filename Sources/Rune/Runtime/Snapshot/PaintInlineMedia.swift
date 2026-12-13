import Foundation

extension FramePaintRecorder {
    func icon(_ icon: SVGIcon, owner: Int, rect: SIMD4<Float>, tint: Color?, rotation: Float = 0) {
        let view = icon.resolvedViewBox.map { SIMD4($0.minX, $0.minY, $0.width, $0.height) }
            ?? SIMD4(0, 0, icon.viewBox, icon.viewBox)
        let markup = icon.body ?? icon.paths.map { path in
            let escaped = path.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
            if let width = icon.strokeWidth {
                return "<path d=\"\(escaped)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"\(width)\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>"
            }
            return "<path d=\"\(escaped)\" fill=\"currentColor\"/>"
        }.joined()
        append(.icon(PaintIcon(elementIndex: owner, rect: rect, name: icon.name, svg: markup,
                                        viewBox: view, tint: tint, rotation: rotation)))
    }
}

extension SnapshotText {
    func revealAlpha(_ byte: Int) -> Float {
        reveal?.alpha(atUTF8Byte: UInt32(clamping: byte), now: revealTime) ?? 1
    }

    /// Inline geometry is in unscaled text points, not atlas coordinates.
    /// Replay the provider's pill and bare-media placements without inserting
    /// a glyph mask, image-page entry, or mip chain.
    func emitInlineMedia(
        _ recorder: FramePaintRecorder, shaped: ShapedText, engine: TextSystem, lines: [SnapshotTextLine]
    ) {
        guard !redacted else { return }
        func icon(_ svg: SVGIcon, at rect: SIMD4<Float>, color: Color?, fade: Float) {
            let alpha = fade * item.ink.opacity
            guard alpha > 0.0005, rect.z > 0, rect.w > 0 else { return }
            let depth = recorder.depth
            let colored = engine.iconKind(svg) == .color
            let fg = color ?? item.textColor
            let tint = item.ink.media(colored ? nil : fg.scaleAlpha(fade), recorder: recorder, key: item.key)
            if colored && alpha < 0.9999 { recorder.push(.pushOpacityGroup(min(1, alpha))) }
            recorder.icon(svg, owner: item.owner, rect: rect, tint: tint)
            recorder.pop(to: depth)
        }
        func image(_ rgba: [UInt8], width: UInt32, height: UInt32, at bounds: SIMD4<Float>, radius: Float, fade: Float) {
            let alpha = fade * item.ink.opacity
            guard alpha > 0.0005, width > 0, height > 0, bounds.z > 0, bounds.w > 0 else { return }
            let depth = recorder.depth
            let k = min(bounds.z / Float(width), bounds.w / Float(height))
            let w = Float(width) * k, h = Float(height) * k
            let rect = SIMD4(bounds.x + (bounds.z - w) * 0.5, bounds.y + (bounds.w - h) * 0.5, w, h)
            let tint = item.ink.media(nil, recorder: recorder, key: item.key)
            if alpha < 0.9999 { recorder.push(.pushOpacityGroup(min(1, alpha))) }
            if radius > 0 {
                let r = min(min(w, h) * 0.5, radius * item.strokeScale)
                recorder.push(.pushClip(RoundedBox(rect: rect, radii: SIMD4(repeating: r))))
            }
            recorder.append(.image(PaintImage(elementIndex: item.owner, rect: rect, sizePx: SIMD2(width, height),
                                              rgba8: rgba, crop: SIMD4(0, 0, 1, 1), tint: tint)))
            recorder.pop(to: depth)
        }
        for chip in shaped.pillChips {
            let pill = pills.indices.contains(chip.pillIndex) ? pills[chip.pillIndex] : nil
            let byte = pill?.range.lowerBound ?? 0
            let fade = revealAlpha(byte)
            guard fade * item.ink.opacity > 0.0005 else { continue }
            let line = lines.first(where: { $0.bytes.contains(byte) })?.index
            let radius = chip.cornerRadius * item.strokeScale
            let box = RoundedBox(rect: rect(chip.rect), radii: SIMD4(repeating: radius))
            let fill = chip.background ?? Color(r: 0.22, g: 0.25, b: 0.32, a: 0.22)
            recorder.fill(owner: item.owner, key: item.key, role: "pill", shape: box,
                          color: item.ink(fill.scaleAlpha(fade)), line: line)
            if let ring = chip.ring, ring.width > 0, ring.color.a > 0 {
                recorder.append(.border(PaintBorder(elementIndex: item.owner, shape: box,
                    widths: SIMD4(repeating: ring.width * item.strokeScale),
                    color: item.ink(ring.color.scaleAlpha(fade)), dash: nil)))
            }
            if let area = chip.iconRect, let svg = chip.icon {
                icon(svg, at: rect(area), color: chip.iconColor ?? pill?.icon?.color, fade: fade)
            }
        }
        for inline in shaped.inlineIcons {
            let fade = revealAlpha(inline.pill.range.lowerBound)
            let area = rect(inline.rect)
            if let atlas = inline.image {
                image(atlas.texels, width: UInt32(clamping: atlas.width), height: UInt32(clamping: atlas.height),
                      at: area, radius: inline.cornerRadius, fade: 1)
            } else if let svg = inline.icon {
                icon(svg, at: area, color: inline.color ?? inline.pill.icon?.color, fade: fade)
            }
        }
    }
}
