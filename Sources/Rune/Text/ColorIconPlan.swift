import Foundation
#if os(Android)
import Android
#endif
#if os(WASI) && RUNE_BROWSER_TEXT && canImport(CRuneDesktopText)
import CRuneDesktopText
#endif

/// A synchronous canvas drawing list. Only local paths, resolved colours and
/// transforms cross the bridge. Browsers never receive a document to load.
struct ColorIconPlan: Encodable {
    let px: Int
    var ops: [Operation] = []
    var clips: [Clip] = []

    struct Path: Encodable {
        let d: String
        let ctm: [Float]
    }
    struct Clip: Encodable {
        let paths: [Path]
        let evenOdd: Bool
    }
    struct Stop: Encodable {
        let offset: Float
        let color: String
    }
    struct Paint: Encodable {
        var color: String?
        var gradient: [Float] = []
        var stops: [Stop] = []
        var alpha: Float
    }
    struct Stroke: Encodable {
        let paint: Paint
        let width: Float
        let cap: String
        let join: String
        let miter: Float
        let dash: [Float]
        let offset: Float
        let nonScaling: Bool
    }
    struct Operation: Encodable {
        let path: Path
        let clips: [Int]
        let evenOdd: Bool
        let fill: Paint?
        let stroke: Stroke?
    }

    static func compile(
        _ body: String, px: Int, view: Float = 24, current: Color = .black, strokeScale: Float = 1
    ) -> ColorIconPlan? {
        guard (1...4096).contains(px), body.utf8.count <= 256 * 1024,
              let box = SVGViewBox.resolve(body: body, view: view) else { return nil }
        let base = SVGViewBox.transform(box, size: Float(px))
        guard base.canvasSafe else { return nil }
        var children = 0
        let source = SVGViewBox.svgDocument(body: body, viewBox: box, px: UInt32(px))
        guard let document = try? SVGDocument(
            source, maxDepth: 64, maxBytes: 256 * 1024 + 512, subDepth: 0, subCount: &children
        ), document.nodes.count <= 1024 else { return nil }
        let compiler = Compiler(
            document: document, px: px, box: box, current: current,
            strokeScale: strokeScale.isFinite && strokeScale > 0 ? strokeScale : 1
        )
        compiler.draw(0, parent: base, inherited: [:], alpha: 1, clips: [], depth: 0)
        return compiler.plan.ops.isEmpty ? nil : compiler.plan
    }

    #if os(WASI) && RUNE_BROWSER_TEXT && canImport(CRuneDesktopText)
    func rasterize() -> [UInt8]? {
        guard let bytes = try? JSONEncoder().encode(self), bytes.count <= 4 * 1024 * 1024 else { return nil }
        var image = [UInt8](repeating: 0, count: px * px * 4)
        let result = bytes.withUnsafeBytes { buffer in
            rune_browser_color_icon_rgba(
                buffer.bindMemory(to: UInt8.self).baseAddress, Int32(bytes.count), Int32(px), &image
            )
        }
        return result == 1 ? image : nil
    }
    #endif
}

private extension GTransform {
    var canvasValues: [Float] { [xx, xy, yx, yy, tx, ty] }
    var canvasSafe: Bool { GaneshIcon.ctmIsSafe(self) }
}

private extension ColorIconPlan {
    final class Compiler {
        typealias SVG = SVGImageRenderer
        let document: SVGDocument
        let attrs: [SVGAttributes]
        let gradients: [String: SVGIconRenderer.LinearGradient]
        lazy var bounds = SVG.localBounds(document, attributes: attrs)
        let viewport: SIMD2<Float>
        let current: Color
        let strokeScale: Float
        var plan: ColorIconPlan
        private var activeUses: Set<Int> = []
        private var references = 0
        private var elements = 0
        private var pathBytes = 0

        init(document: SVGDocument, px: Int, box: SVGViewBox.Rect, current: Color, strokeScale: Float) {
            self.document = document
            attrs = document.styledAttributes()
            viewport = SIMD2(box.width, box.height)
            self.current = current
            self.strokeScale = strokeScale
            gradients = SVG.gradients(document, attributes: attrs)
            plan = ColorIconPlan(px: px)
        }

        private func inheritedFields(_ id: Int, from parent: SVGAttributes) -> SVGAttributes {
            var fields = attrs[id]
            for key in SVG.inheritedKeys where fields[key] == nil || fields[key] == "inherit" {
                fields[key] = parent[key]
            }
            return fields
        }

        private func path(_ id: Int, transform: GTransform, size: SIMD2<Float>) -> Path? {
            let fields = attrs[id]
            // Reject NaN geometry before SVG length normalization substitutes
            // a default coordinate. A malformed arc must not become a box.
            for key in ["x", "y", "width", "height", "cx", "cy", "rx", "ry", "r", "x1", "y1", "x2", "y2"] {
                if let raw = fields[key], !SVGViewport.length(raw, default: .nan, relative: 1).isFinite {
                    return nil
                }
            }
            let geometry = SVGViewport.geometry(fields, size: size)
            guard let d = SVGViewport.path(tag: document.nodes[id].tag, fields: geometry),
                  !d.isEmpty, d.utf8.count <= 128 * 1024,
                  d.utf8.count <= 2 * 1024 * 1024 - pathBytes else { return nil }
            pathBytes += d.utf8.count
            return Path(d: d, ctm: transform.canvasValues)
        }

        private func boxTransform(_ id: Int) -> GTransform? {
            guard let box = bounds[id], box.width > 0, box.height > 0 else { return nil }
            return GTransform(xx: box.width, yy: box.height, tx: box.left, ty: box.top)
        }

        private func fragment(_ value: String?) -> String? {
            guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  raw.hasPrefix("url("), let close = raw.firstIndex(of: ")") else { return nil }
            let target = raw[..<close].dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n'\""))
            guard target.first == "#" else { return nil }
            return String(target.dropFirst())
        }

        private func css(_ color: Color) -> String {
            let rgb = color.iconRGB
            return "rgba(\(rgb.x),\(rgb.y),\(rgb.z),\(color.a))"
        }

        private func paint(
            _ raw: String?, id: Int, alpha: Float, currentColor: Color, device: GTransform = .identity
        ) -> Paint? {
            guard let raw, raw != "none", alpha > 0 else { return nil }
            guard let ref = fragment(raw) else {
                let color = raw.lowercased() == "currentcolor" ? currentColor : SVG.color(raw)
                guard let color else { return nil }
                return Paint(color: css(color), alpha: alpha)
            }
            guard let g = gradients[ref], !g.stops.isEmpty else { return nil }
            let t = g.transform
            var matrix = GTransform(xx: t[0], xy: t[1], yx: t[2], yy: t[3], tx: t[4], ty: t[5])
            if !g.usesUserSpace {
                guard let box = boxTransform(id) else { return nil }
                matrix = .then(matrix, box)
            }
            matrix = .then(matrix, device)
            let coords: [Float]
            if let r = g.radial {
                let focus = matrix.transformPoint(r.focus), center = matrix.transformPoint(r.center)
                let scale = (hypot(matrix.xx, matrix.xy) + hypot(matrix.yx, matrix.yy)) / 2
                coords = [focus.x, focus.y, max(0, r.innerRadius) * scale,
                          center.x, center.y, max(0, r.radius) * scale]
            } else {
                let from = matrix.transformPoint(.init(x: g.x1, y: g.y1))
                let to = matrix.transformPoint(.init(x: g.x2, y: g.y2))
                coords = [from.x, from.y, to.x, to.y]
            }
            guard coords.allSatisfy(\.isFinite) else { return nil }
            let stops = g.stops.prefix(32).map {
                Stop(offset: $0.offset, color: css($0.resolvedColor(currentColor)))
            }
            return Paint(gradient: coords, stops: stops, alpha: alpha)
        }

        private func stroke(
            _ id: Int, fields: SVGAttributes, transform: GTransform, alpha: Float, currentColor: Color
        ) -> Stroke? {
            let nonScaling = fields["vector-effect"] == "non-scaling-stroke"
            let w = SVG.numeric(fields["stroke-width"], default: 1) * (nonScaling ? 1 : strokeScale)
            guard w > 0, w.isFinite, let paint = paint(
                fields["stroke"], id: id, alpha: alpha * SVG.opacity(fields["stroke-opacity"]),
                currentColor: currentColor, device: nonScaling ? transform : .identity
            ) else { return nil }
            let diagonal = hypot(viewport.x, viewport.y) / sqrt(Float(2))
            let dash = fields["stroke-dasharray"].flatMap { SVGStrokeDash.parseDashArray($0, diagonal: diagonal) }
            let offset = fields["stroke-dashoffset"].flatMap { SVGStrokeDash.parseDashOffset($0, diagonal: diagonal) }
            let cap = fields["stroke-linecap"] ?? "butt", join = fields["stroke-linejoin"] ?? "miter"
            return Stroke(
                paint: paint, width: w,
                cap: cap == "round" || cap == "square" ? cap : "butt",
                join: join == "round" || join == "bevel" ? join : "miter",
                miter: max(1, SVG.numeric(fields["stroke-miterlimit"], default: 4)),
                dash: dash?.values ?? [], offset: offset ?? 0, nonScaling: nonScaling
            )
        }

        private func appendClip(
            _ ref: Int, target: Int, parent: GTransform, clips: inout [Int], mask: Bool
        ) -> Bool {
            guard clips.count < 8, document.nodes[ref].tag == (mask ? "mask" : "clipPath") else { return false }
            var base = parent, size = viewport
            if attrs[ref][mask ? "maskContentUnits" : "clipPathUnits"] == "objectBoundingBox" {
                guard let box = boxTransform(target) else { return false }
                base = .then(box, parent)
                size = SIMD2(repeating: 1)
            }
            var paths: [Path] = []
            var evenOdd = attrs[ref]["clip-rule"] == "evenodd"
            func collect(_ id: Int, transform: GTransform, style: SVGAttributes) {
                guard elements < 1024, paths.count < 32 else { return }
                elements += 1
                let fields = inheritedFields(id, from: style)
                let local = GTransform.then(SVG.localTransform(fields, viewport: size), transform)
                guard local.canvasSafe, fields["display"] != "none", SVG.opacity(fields["opacity"]) > 0 else { return }
                if document.nodes[id].shape {
                    guard fields["visibility"] != "hidden" else { return }
                    if mask {
                        guard let color = SVG.color(fields["fill"] ?? "black"), color.a > 0,
                              color.r + color.g + color.b > 0, SVG.opacity(fields["fill-opacity"]) > 0 else { return }
                    }
                    if let shape = path(id, transform: local, size: size) {
                        evenOdd = evenOdd || fields["clip-rule"] == "evenodd"
                        paths.append(shape)
                    }
                } else {
                    for child in document.nodes[id].children where !document.nodes[child].definition {
                        collect(child, transform: local, style: fields)
                    }
                }
            }
            collect(ref, transform: base, style: [:])
            guard !paths.isEmpty else { return false }
            clips.append(plan.clips.count)
            plan.clips.append(Clip(paths: paths, evenOdd: evenOdd))
            return true
        }

        func draw(
            _ id: Int, parent: GTransform, inherited: SVGAttributes, alpha: Float, clips: [Int], depth: Int
        ) {
            guard depth <= 64, elements < 1024 else { return }
            elements += 1
            let node = document.nodes[id]
            let fields = inheritedFields(id, from: inherited)
            let opacity = alpha * SVG.opacity(fields["opacity"])
            let matrix = GTransform.then(SVG.localTransform(fields, viewport: viewport), parent)
            guard matrix.canvasSafe, opacity > 0, fields["display"] != "none" else { return }
            var clips = clips
            for key in ["clip-path", "mask"] {
                if let target = fragment(fields[key]), let ref = document.index.first[target],
                   !appendClip(ref, target: id, parent: matrix, clips: &clips, mask: key == "mask") { return }
            }
            if node.tag == "use" {
                guard activeUses.count < 4, references < 64, let name = node.reference,
                      let target = document.index.links[name], activeUses.insert(target).inserted else { return }
                references += 1
                defer { activeUses.remove(target) }
                let shift = GTransform.translation(SVG.numeric(fields["x"]), SVG.numeric(fields["y"]))
                draw(target, parent: .then(shift, matrix), inherited: fields, alpha: opacity, clips: clips, depth: depth + 1)
            } else if node.shape {
                guard fields["visibility"] != "hidden", let path = path(id, transform: matrix, size: viewport) else { return }
                let color = fields["color"].flatMap(SVG.color) ?? current
                let fill = node.tag == "line" ? nil : paint(
                    fields["fill"] ?? "#000", id: id,
                    alpha: opacity * SVG.opacity(fields["fill-opacity"]), currentColor: color
                )
                let outline = stroke(id, fields: fields, transform: matrix, alpha: opacity, currentColor: color)
                if fill != nil || outline != nil {
                    plan.ops.append(Operation(
                        path: path, clips: clips, evenOdd: fields["fill-rule"] == "evenodd", fill: fill, stroke: outline
                    ))
                }
            } else {
                for child in SVG.visibleChildren(of: node, document: document, attributes: attrs) {
                    draw(child, parent: matrix, inherited: fields, alpha: opacity, clips: clips, depth: depth + 1)
                }
            }
        }
    }
}
