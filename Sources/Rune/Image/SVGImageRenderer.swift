import Foundation
#if os(Android)
import Android
#endif

/// SVG image rendering uses the same paths and paints as stock icons. General
/// images additionally need CSS, use targets and isolated compositing layers.
internal final class SVGImageRenderer {
    final class Budget {
        // Bound repeated sampling (convolution kernels, merged inputs and
        // noise octaves) independently of the intermediate image storage.
        private var filterSamples = UInt64(IMAGE_MAX_ALLOC)

        func sample(_ width: Int, _ height: Int, count: Int) throws {
            let pixels = UInt64(width) * UInt64(height)
            let (samples, overflow) = pixels.multipliedReportingOverflow(by: UInt64(count))
            guard !overflow, samples <= filterSamples else {
                throw ImageLoadError("SVG filter exceeds the sample budget")
            }
            filterSamples -= samples
        }

        /// Include the cost of parsing coefficients, even when many objects
        /// reuse a malformed or disproportionately large filter definition.
        func filterAttributes(_ fields: SVGAttributes) throws {
            for value in fields.values { try sample(1, value.utf8.count, count: 1) }
        }

        let limits: ImageLimits
        let render: Bool
        var remaining: UInt64
        var nodes = 0

        init(limits: ImageLimits, render: Bool) {
            self.limits = limits
            self.render = render
            remaining = limits.effectiveMaxAlloc
        }

        func visit() throws {
            nodes += 1
            guard nodes <= ImageSVGSecurity.maxSVGNodes else {
                throw ImageLoadError("SVG exceeds maximum node count of \(ImageSVGSecurity.maxSVGNodes)")
            }
        }

        func charge(_ width: Int, _ height: Int) throws {
            let bytes = UInt64(width) * UInt64(height) * 4
            guard bytes <= remaining else { throw ImageLoadError("SVG exceeds decoded pixel budget") }
            remaining -= bytes
        }

        func layer(width: Int, height: Int) throws -> SVGImageLayer {
            guard width > 0, height > 0, max(width, height) <= Int(IMAGE_MAX_SIDE) else {
                throw ImageLoadError("SVG layer exceeds maximum side")
            }
            try charge(width, height)
            return SVGImageLayer(width: width, height: height, render: render)
        }
    }

    private struct Scope {
        var layer: SVGImageLayer
        var transform: GTransform
        var fields: SVGAttributes = [:]
        var clip = false
        var viewport: SIMD2<Float>?
        var instance: SVGAttributes?
        var font: Float = 12
    }

    private enum Action {
        case enter(Int, Scope, definition: Bool)
        case leave(Int)
        case composite(source: SVGImageLayer, destination: SVGImageLayer, x: Int, y: Int, opacity: Float, blend: String?)
        case mask(SVGImageLayer, SVGImageLayer, luminance: Bool)
        case filter(SVGImageFilter, Scope, [Int: SVGImageLayer])
        case paint(SVGIconRenderer.DrawCommand, Scope)
        case pattern(SVGImageLayer, SVGImageLayer, SVGImageLayer, GTransform)
    }

    let document: SVGDocument
    private let attributes: [SVGAttributes]
    private let bounds: [GRect?]
    private let canvas: SIMD2<Float>
    private let gradients: [String: SVGIconRenderer.LinearGradient]
    private let budget: Budget
    private var active: Set<Int> = []
    private var work: [Action] = []
    private let measuring: Bool
    private var extents: SIMD2<Float>?

    private init(_ document: SVGDocument, budget: Budget, measuring styled: [SVGAttributes]? = nil) {
        self.document = document
        self.budget = budget
        measuring = styled != nil
        let fields = styled ?? document.styledAttributes()
        let viewport = document.viewport(fields[0])
        canvas = SIMD2(viewport.width, viewport.height)
        attributes = fields
        bounds = measuring ? [] : Self.localBounds(document, attributes: fields)
        gradients = budget.render ? Self.gradients(document, attributes: fields) : [:]
    }

    /// Resolve the same viewport, switch and use branches as the painter.
    /// Bounds are taken before clipping, stroke expansion or compositing.
    static func contentExtents(
        _ document: SVGDocument, attributes: [SVGAttributes], transform: GTransform
    ) throws -> SIMD2<Float>? {
        let renderer = SVGImageRenderer(document, budget: Budget(limits: .new(), render: false), measuring: attributes)
        _ = try renderer.run(1, 1, transform)
        return renderer.extents
    }

    private func measure(_ node: SVGDocument.Element, in scope: Scope) {
        let box: GRect?
        if node.shape, let data = SVGViewport.path(tag: node.tag, fields: scope.fields) {
            box = Self.pathBounds(GSVGPathParser.parse(data), transform: scope.transform)
        } else if node.tag == "image", node.href != nil {
            let x = Self.numeric(scope.fields["x"]), y = Self.numeric(scope.fields["y"])
            let w = Self.numeric(scope.fields["width"]), h = Self.numeric(scope.fields["height"])
            guard w > 0, h > 0, let rect = GRect.fromLTRB(x, y, x + w, y + h) else { return }
            box = Self.mapped(rect, with: scope.transform)
        } else {
            return
        }
        if let box {
            extents = SIMD2(max(extents?.x ?? box.right, box.right), max(extents?.y ?? box.bottom, box.bottom))
        }
    }

    static func rasterize(
        _ document: SVGDocument, width: Int, height: Int, transform: GTransform, limits: ImageLimits
    ) throws -> [UInt8] {
        let renderer = SVGImageRenderer(document, budget: Budget(limits: limits, render: true))
        return try renderer.run(width, height, transform).rgba
    }

    static func preflight(
        _ document: SVGDocument, width: Int, height: Int, transform: GTransform, limits: ImageLimits
    ) throws {
        let renderer = SVGImageRenderer(document, budget: Budget(limits: limits, render: false))
        _ = try renderer.run(width, height, transform)
    }

    /// Neither the XML tree nor references (including cycles) consume the call
    /// stack. Nested image documents have a separate hard recursion limit.
    private func run(_ width: Int, _ height: Int, _ transform: GTransform) throws -> SVGImageLayer {
        let root = try budget.layer(width: width, height: height)
        work.append(.enter(0, Scope(layer: root, transform: transform), definition: false))
        while let action = work.popLast() {
            switch action {
            case .enter(let id, let scope, let definition):
                try enter(id, parent: scope, definition: definition)
            case .leave(let id):
                active.remove(id)
            case .composite(let source, let destination, let x, let y, let opacity, let blend):
                destination.composite(source, x: x, y: y, opacity: opacity, blend: blend)
            case .mask(let source, let mask, let luminance):
                source.applyMask(mask, luminance: luminance)
            case .filter(let filter, let scope, let images):
                try filter.apply(to: scope.layer, transform: scope.transform, images: images, budget: budget)
            case .paint(let command, let scope):
                paint(command, in: scope)
            case .pattern(let destination, let tile, let mask, let transform):
                destination.paint(tile, through: mask, toTile: transform)
            }
        }
        return root
    }

    private func enter(_ id: Int, parent: Scope, definition: Bool) throws {
        let node = document.nodes[id]
        guard !node.tag.isEmpty, definition || !node.definition,
              active.insert(id).inserted else { return }
        work.append(.leave(id))
        try budget.visit()
        guard SVGViewport.matches(attributes[id]) else { return }
        let size = parent.viewport ?? canvas
        let font = SVGViewport.length(attributes[id]["font-size"], default: parent.font,
                                      relative: parent.font, font: parent.font)
        var fields = node.shape || node.tag == "image" || node.tag == "use"
            ? SVGViewport.geometry(attributes[id], size: size, font: font) : attributes[id]
        for (key, value) in parent.fields where fields[key] == "inherit" ||
            (fields[key] == nil && Self.inheritedKeys.contains(key)) {
            fields[key] = value
        }
        let opacity = Self.opacity(fields["opacity"])
        if fields["display"] == "none" { return }
        // The outer layout already incorporated the root's transform.
        let transform = id == 0 ? parent.transform : GTransform.then(Self.localTransform(fields, viewport: size), parent.transform)
        guard transform.finite else { throw ImageLoadError("invalid SVG transform") }
        let frame = id == 0 ? nil : SVGViewport.resolve(
            tag: node.tag, fields: fields, instance: parent.instance, parent: size
        )
        var scope = Scope(layer: parent.layer, transform: transform, fields: fields, clip: parent.clip,
                          viewport: frame?.size ?? size, font: font)
        if !measuring {
            // The root background belongs to the viewport and sits behind
            // opacity, filters, masks and clipping on the document element.
            if id == 0, let background = fields["background-color"].flatMap(Self.color) {
                let viewport = SVGViewport.box(fields) ?? GRect(left: 0, top: 0, right: canvas.x, bottom: canvas.y)
                guard let mapped = Self.mapped(viewport, with: transform),
                      mapped.width <= Float(Int32.max), mapped.height <= Float(Int32.max) else {
                    throw ImageLoadError("invalid SVG background bounds")
                }
                let command = SVGIconRenderer.DrawCommand(
                    pathData: "M\(viewport.left) \(viewport.top)H\(viewport.right)V\(viewport.bottom)H\(viewport.left)Z",
                    fill: .solid(background), fillOpacity: 1, evenOdd: false, stroke: nil, strokeWidth: 0,
                    strokeOpacity: 0, lineCap: "butt", lineJoin: "miter", opacity: 1, transform: [1, 0, 0, 1, 0, 0]
                )
                paint(command, in: scope)
            }
            if opacity <= 0 { return }
            let mask = try target("mask", fields: fields, tag: "mask")
            let clip = try target("clip-path", fields: fields, tag: "clipPath")
            let filters = try SVGImageFilter.resolve(
                fields, object: bounds[id], document: document, attributes: attributes, budget: budget
            )
            let blend = fields["mix-blend-mode"].flatMap { $0 == "normal" ? nil : $0 }
            let isolateGroup = fields["isolation"] == "isolate" || blend != nil
            if opacity != 1 || mask != nil || clip != nil || !filters.isEmpty || frame?.clip != nil || isolateGroup {
                guard let layer = try isolate(id, in: scope, opacity: opacity, filters: filters,
                                              viewport: frame?.clip, blend: blend) else { return }
                scope = layer
                if let viewport = frame?.clip { try clipViewport(viewport, in: scope) }
                if let mask { try scheduleMask(mask, for: id, in: scope, clip: false) }
                if let clip { try scheduleMask(clip, for: id, in: scope, clip: true) }
                for filter in filters.reversed() { try scheduleFilter(filter, in: scope) }
            }
        }
        if let frame {
            scope.transform = .then(frame.transform, scope.transform)
            guard scope.transform.finite else { throw ImageLoadError("invalid SVG viewport") }
        }
        if measuring && (node.shape || node.tag == "image") {
            measure(node, in: scope)
        } else if node.shape {
            if fields["visibility"] != "hidden" && fields["visibility"] != "collapse" { try shape(id, in: scope) }
        } else if node.tag == "image" {
            if fields["visibility"] != "hidden" && fields["visibility"] != "collapse" { try image(node, in: scope) }
        } else if node.tag == "use" {
            guard let name = node.reference, let target = document.index.first[name] else { return }
            let referenced = document.nodes[target]
            guard referenced.feImageTarget || referenced.tag == "symbol" else { return }
            let offset = GTransform.translation(Self.numeric(fields["x"]), Self.numeric(fields["y"]))
            scope.transform = .then(offset, scope.transform)
            scope.instance = fields
            work.append(.enter(target, scope, definition: true))
        } else if ["svg", "g", "a", "mask", "clipPath", "symbol", "pattern", "marker", "switch"].contains(node.tag) {
            let template = document.nodes[document.index.templates[id] ?? id]
            let children = Self.visibleChildren(of: template, document: document, attributes: attributes)
            for child in children.reversed() { work.append(.enter(child, scope, definition: false)) }
        }
    }

    /// Validate unbounded transformed coordinates before clipping. As in the
    /// image crate, isolated layers can extend two canvas widths on either side.
    private func isolate(
        _ id: Int, in scope: Scope, opacity: Float, filters: [SVGImageFilter], viewport: GRect?, blend: String?
    ) throws -> Scope? {
        let destination = scope.layer
        var x = 0, y = 0, w = destination.width, h = destination.height
        let filtered = !filters.isEmpty
        var box = viewport ?? filters.first?.region ?? bounds[id]
        for filter in filters.dropFirst() {
            if let old = box {
                let rect = filter.region
                box = GRect(left: min(old.left, rect.left), top: min(old.top, rect.top),
                            right: max(old.right, rect.right), bottom: max(old.bottom, rect.bottom))
            }
        }
        if let local = box {
            guard let rect = Self.mapped(local, with: scope.transform) else {
                throw ImageLoadError("SVG layer bounds are out of range")
            }
            guard rect.left.isFinite, rect.top.isFinite, rect.width.isFinite, rect.height.isFinite else {
                throw ImageLoadError("SVG layer size is invalid")
            }
            if rect.width > 0 && rect.height > 0 {
                guard let raw = ImageSVGSecurity.checkedLayerBounds(
                    x: filtered ? max(Float(Int32.min), rect.left) : rect.left,
                    y: filtered ? max(Float(Int32.min), rect.top) : rect.top,
                    width: rect.width, height: rect.height, pad: filtered ? 0 : 2
                ) else { throw ImageLoadError("SVG layer bounds are out of range") }
                // The independently checked edges still need wider arithmetic on wasm32.
                x = max(-2 * w, Int(raw.x))
                y = max(-2 * h, Int(raw.y))
                let right = Int(min(Int64(3 * w), Int64(raw.x) + Int64(raw.width)))
                let bottom = Int(min(Int64(3 * h), Int64(raw.y) + Int64(raw.height)))
                guard x < right, y < bottom else { return nil }
                w = right - x
                h = bottom - y
            } else if rect.right < 0 || rect.bottom < 0 || rect.left >= Float(w) || rect.top >= Float(h) {
                return nil
            }
        }
        let source = try budget.layer(width: w, height: h)
        work.append(.composite(source: source, destination: destination, x: x, y: y, opacity: opacity, blend: blend))
        var result = scope
        result.layer = source
        result.transform = scope.transform.postTranslate(-Float(x), -Float(y))
        return result
    }

    private func clipViewport(_ viewport: GRect, in scope: Scope) throws {
        let width = scope.layer.width, height = scope.layer.height
        guard let rect = Self.mapped(viewport, with: scope.transform) else {
            throw ImageLoadError("invalid SVG viewport bounds")
        }
        if !scope.transform.hasSkew, rect.left <= 0 && rect.top <= 0 && rect.right >= Float(width) && rect.bottom >= Float(height) {
            return
        }
        let mask = try budget.layer(width: width, height: height)
        if rect.right <= 0 || rect.bottom <= 0 || rect.left >= Float(width) || rect.top >= Float(height) {
            work.append(.mask(scope.layer, mask, luminance: false))
            return
        }
        guard rect.width < Float(Int32.max), rect.height < Float(Int32.max) else {
            throw ImageLoadError("SVG viewport bounds are out of range")
        }
        let path = "M\(viewport.left) \(viewport.top)H\(viewport.right)V\(viewport.bottom)H\(viewport.left)Z"
        let command = SVGIconRenderer.DrawCommand(
            pathData: path, fill: .solid(.white), fillOpacity: 1, evenOdd: false, stroke: nil,
            strokeWidth: 0, strokeOpacity: 0, lineCap: "butt", lineJoin: "miter",
            opacity: 1, transform: [1, 0, 0, 1, 0, 0]
        )
        paint(command, in: Scope(layer: mask, transform: scope.transform))
        work.append(.mask(scope.layer, mask, luminance: false))
    }

    private func scheduleMask(_ target: Int, for id: Int, in scope: Scope, clip: Bool) throws {
        let destination = scope.layer
        let mask = try budget.layer(width: destination.width, height: destination.height)
        let fields = attributes[target]
        let luminance = !clip && fields["mask-type"] != "alpha"
        work.append(.mask(destination, mask, luminance: luminance))
        var transform = scope.transform
        if !clip {
            let size = scope.viewport ?? canvas
            let view = GRect(left: 0, top: 0, right: size.x, bottom: size.y)
            let relative = fields["maskUnits"] != "userSpaceOnUse"
            guard let area = try SVGImageFilter.rect(fields, relative: relative, box: bounds[id] ?? view, view: view)
            else { return }
            try clipViewport(area, in: Scope(layer: mask, transform: transform))
        }
        if fields[clip ? "clipPathUnits" : "maskContentUnits"] == "objectBoundingBox", let box = bounds[id] {
            let units = GTransform(xx: box.width, yy: box.height, tx: box.left, ty: box.top)
            transform = .then(units, transform)
        }
        let child = Scope(layer: mask, transform: transform, clip: clip, viewport: scope.viewport)
        work.append(.enter(target, child, definition: true))
    }

    private func scheduleFilter(_ filter: SVGImageFilter, in scope: Scope) throws {
        var images: [Int: SVGImageLayer] = [:]
        var draws: [Action] = []
        for primitive in filter.primitives {
            try budget.visit()
            guard let id = primitive.imageNode else { continue }
            let node = document.nodes[id]
            let layer = try budget.layer(width: scope.layer.width, height: scope.layer.height)
            images[id] = layer
            // feImage renders in a fresh viewport, anchored at the transformed
            // primitive origin. Its linked nodes keep their own coordinates.
            guard let viewport = Self.mapped(primitive.region, with: scope.transform) else {
                throw ImageLoadError("invalid SVG filter primitive bounds")
            }
            let projection = GTransform(xx: scope.transform.scaleX, yy: scope.transform.scaleY,
                                        tx: floor(viewport.left), ty: floor(viewport.top))
            var child = Scope(layer: layer, transform: projection)
            if let name = node.reference, let target = document.index.links[name],
               document.nodes[target].feImageTarget {
                draws.append(.enter(target, child, definition: false))
            } else if node.href != nil {
                let rect = primitive.region
                child.fields = primitive.fields
                child.fields["x"] = "0"
                child.fields["y"] = "0"
                child.fields["width"] = String(rect.width)
                child.fields["height"] = String(rect.height)
                try image(node, in: child)
            }
        }
        work.append(.filter(filter, scope, images))
        work.append(contentsOf: draws.reversed())
    }

    private func image(_ node: SVGDocument.Element, in scope: Scope) throws {
        guard let href = node.href, let comma = href.firstIndex(of: ","),
              let data = Data(base64Encoded: String(href[href.index(after: comma)...])) else { return }
        guard href.hasPrefix("data:image/svg+xml;base64,") else {
            // Keep the stock vector renderer's raster-image policy. These
            // payloads must still pass admission and count toward allocation.
            let size = try ImageHeaderValidator.probeDimensions(Array(data), limits: budget.limits)
            guard size.0 <= budget.limits.effectiveMaxSide, size.1 <= budget.limits.effectiveMaxSide else {
                throw ImageLoadError("SVG embedded image is too large")
            }
            try budget.charge(Int(size.0), Int(size.1))
            return
        }
        let fields = scope.fields
        let x = Self.numeric(fields["x"]), y = Self.numeric(fields["y"])
        let w = Self.numeric(fields["width"]), h = Self.numeric(fields["height"])
        guard w > 0, h > 0 else { return }
        let layout = try ImageCache.svgLayout(data, targetMaxSide: 0, intrinsicScale: 1)
        let sx = w / Float(layout.width), sy = h / Float(layout.height)
        let align = fields["preserveAspectRatio"] ?? "xMidYMid meet"
        let scale = align.contains("slice") ? max(sx, sy) : min(sx, sy)
        var fitted = GTransform(xx: sx, yy: sy, tx: x, ty: y)
        if align != "none" {
            let extraX = w - Float(layout.width) * scale
            let extraY = h - Float(layout.height) * scale
            fitted.xx = scale
            fitted.yy = scale
            fitted.tx += align.contains("xMin") ? 0 : align.contains("xMax") ? extraX : extraX / 2
            fitted.ty += align.contains("YMin") ? 0 : align.contains("YMax") ? extraY : extraY / 2
        }
        let transform = GTransform.then(layout.transform, .then(fitted, scope.transform))
        let renderer = SVGImageRenderer(layout.root.document, budget: budget)
        let child = try renderer.run(scope.layer.width, scope.layer.height, transform)
        scope.layer.composite(child, x: 0, y: 0, opacity: 1)
    }
}

private extension GTransform {
    var finite: Bool { xx.isFinite && xy.isFinite && yx.isFinite && yy.isFinite && tx.isFinite && ty.isFinite }
    var scaleX: Float { hypot(xx, xy) }
    var scaleY: Float { hypot(yx, yy) }
    var inverseForPattern: GTransform? {
        let det = xx * yy - xy * yx
        guard det.isFinite, det != 0 else { return nil }
        let result = GTransform(xx: yy / det, xy: -xy / det, yx: -yx / det, yy: xx / det,
                                tx: (yx * ty - yy * tx) / det, ty: (xy * tx - xx * ty) / det)
        return result.finite ? result : nil
    }
}

private extension SVGImageRenderer {
    private func shape(_ id: Int, in scope: Scope) throws {
        let fields = scope.fields
        let node = document.nodes[id]
        let size = scope.viewport ?? canvas
        let diagonal = hypot(size.x, size.y) / sqrt(Float(2))
        guard let path = SVGViewport.path(tag: node.tag, fields: fields) else { return }
        if let local = bounds[id], let rect = Self.mapped(local, with: scope.transform) {
            if !rect.left.isFinite || !rect.top.isFinite || !rect.right.isFinite || !rect.bottom.isFinite { return }
            // Degenerate or distant paths must not reach integer scan conversion.
            let stroke = max(1, SVGViewport.length(fields["stroke-width"], default: 1, relative: diagonal, font: scope.font))
            let margin = 4 * stroke * max(scope.transform.scaleX, scope.transform.scaleY)
            if rect.right < -margin || rect.bottom < -margin ||
                rect.left > Float(scope.layer.width) + margin || rect.top > Float(scope.layer.height) + margin { return }
            if rect.width > Float(Int32.max) || rect.height > Float(Int32.max) { return }
        }
        let strokeWidth = SVGViewport.length(fields["stroke-width"], default: 1, relative: diagonal, font: scope.font)
        let current = fields["color"].flatMap(Self.color) ?? .black
        let fill = try paintStyle(fields["fill"] ?? "black", currentColor: current)
        let stroke = try fields["stroke"].map { try paintStyle($0, currentColor: current) }
        var command = SVGIconRenderer.DrawCommand(
            pathData: path, fill: scope.clip ? .solid(.white) : fill,
            fillOpacity: scope.clip ? 1 : Self.opacity(fields["fill-opacity"]),
            evenOdd: fields[scope.clip ? "clip-rule" : "fill-rule"] == "evenodd",
            stroke: scope.clip ? nil : stroke, strokeWidth: strokeWidth,
            strokeOpacity: Self.opacity(fields["stroke-opacity"]),
            lineCap: fields["stroke-linecap"] ?? "butt", lineJoin: fields["stroke-linejoin"] ?? "miter",
            opacity: 1, transform: [1, 0, 0, 1, 0, 0]
        )
        command.crispEdges = fields["shape-rendering"] == "crispEdges"
        if scope.clip {
            paint(command, in: scope)
            return
        }
        command.miterLimit = max(1, Self.numeric(fields["stroke-miterlimit"], default: 4))
        if let raw = fields["stroke-dasharray"],
           let array = SVGStrokeDash.parseDashArray(raw, diagonal: diagonal), !array.isNone {
            command.dash = .init(
                array: array,
                offset: fields["stroke-dashoffset"].flatMap { SVGStrokeDash.parseDashOffset($0, diagonal: diagonal) } ?? 0,
                pathLength: fields["pathLength"].flatMap(SVGStrokeDash.parsePathLength)
            )
        }
        let fillTile = try target("fill", fields: fields, tag: "pattern")
        let strokeTile = try target("stroke", fields: fields, tag: "pattern")
        let defaults = ["fill", "stroke", "markers"]
        var order: [String] = []
        for part in (fields["paint-order"] ?? "").split(whereSeparator: { $0.isWhitespace }) {
            let name = String(part)
            guard defaults.contains(name), !order.contains(name) else { order = []; break }
            order.append(name)
        }
        if order.isEmpty && fillTile == nil && strokeTile == nil {
            try markers(path, strokeWidth: strokeWidth, in: scope)
            paint(command, in: scope)
            return
        }
        for part in defaults where !order.contains(part) { order.append(part) }
        // Actions are popped in reverse order.
        for part in order.reversed() {
            switch part {
            case "markers":
                try markers(path, strokeWidth: strokeWidth, in: scope)
            case "stroke":
                guard let stroke, stroke != .none, strokeWidth > 0 else { continue }
                var line = command
                line.fill = .none
                if let strokeTile {
                    line.stroke = .solid(.white)
                    try pattern(strokeTile, mask: line, bounds: bounds[id], in: scope)
                } else {
                    work.append(.paint(line, scope))
                }
            default:
                guard command.fill != .none else { continue }
                var shape = command
                shape.stroke = nil
                if let fillTile {
                    shape.fill = .solid(.white)
                    try pattern(fillTile, mask: shape, bounds: bounds[id], in: scope)
                } else {
                    work.append(.paint(shape, scope))
                }
            }
        }
    }

    private func paint(_ command: SVGIconRenderer.DrawCommand, in scope: Scope) {
        guard budget.render else { return }
        let color = scope.fields["color"].flatMap(Self.color) ?? .black
        SVGIconRenderer.rasterize(
            .init(commands: [command], gradients: gradients),
            width: scope.layer.width, height: scope.layer.height, transform: scope.transform,
            currentColor: color, into: &scope.layer.rgba
        )
    }

    private func pattern(_ id: Int, mask command: SVGIconRenderer.DrawCommand, bounds: GRect?, in scope: Scope) throws {
        var fields = attributes[id]
        var seen: Set<Int> = [id]
        var next = document.nodes[id].reference
        while let name = next, let target = document.index.links[name], seen.insert(target).inserted,
              document.nodes[target].tag == "pattern" {
            fields.merge(attributes[target]) { existing, _ in existing }
            next = document.nodes[target].reference
        }
        let bbox = fields["patternUnits"] != "userSpaceOnUse"
        let unitX = bbox ? bounds?.width ?? 0 : 1
        let unitY = bbox ? bounds?.height ?? 0 : 1
        let viewport = scope.viewport ?? canvas
        let width = Self.numeric(fields["width"], relative: bbox ? 1 : viewport.x) * unitX
        let height = Self.numeric(fields["height"], relative: bbox ? 1 : viewport.y) * unitY
        guard width > 0, height > 0 else { return }
        let left = Self.numeric(fields["x"], relative: bbox ? 1 : viewport.x) * unitX + (bbox ? bounds?.left ?? 0 : 0)
        let top = Self.numeric(fields["y"], relative: bbox ? 1 : viewport.y) * unitY + (bbox ? bounds?.top ?? 0 : 0)
        let local = Self.localTransform(fields, key: "patternTransform", viewport: viewport)
        let transform = GTransform.then(local, scope.transform)
        let w = (width * transform.scaleX).rounded(), h = (height * transform.scaleY).rounded()
        guard w.isFinite, h.isFinite, max(w, h) <= Float(budget.limits.effectiveMaxSide) else {
            throw ImageLoadError("SVG pattern tile is too large")
        }
        guard w >= 1, h >= 1, let inverse = transform.inverseForPattern else { return }
        let tile = try budget.layer(width: Int(w), height: Int(h))
        let mask = try budget.layer(width: scope.layer.width, height: scope.layer.height)
        paint(command, in: Scope(layer: mask, transform: scope.transform, fields: scope.fields))
        let units = GTransform.scale(w / width, h / height)
        let toTile = GTransform.then(inverse.postTranslate(-left, -top), units)
        work.append(.pattern(scope.layer, tile, mask, toTile))
        var toPixels = units, size = viewport
        if let box = SVGViewport.box(fields) {
            toPixels = .then(SVGViewport.fit(box, into: SIMD2(width, height), aspect: fields["preserveAspectRatio"]), units)
            size = SIMD2(box.width, box.height)
        } else if fields["patternContentUnits"] == "objectBoundingBox", let bounds {
            toPixels = .then(.scale(bounds.width, bounds.height), units)
            size = SIMD2(repeating: 1)
        }
        work.append(.enter(id, Scope(layer: tile, transform: toPixels, viewport: size), definition: true))
    }

    private func markers(_ path: String, strokeWidth: Float, in scope: Scope) throws {
        let first = try target("marker-start", fields: scope.fields, tag: "marker")
        let mid = try target("marker-mid", fields: scope.fields, tag: "marker")
        let last = try target("marker-end", fields: scope.fields, tag: "marker")
        guard first != nil || mid != nil || last != nil else { return }
        let vertices = try SVGMarkerVertex.collect(path, includeMiddle: mid != nil)
        guard vertices.count > 1 else { return }
        for i in vertices.indices.reversed() {
            let start = i == 0, end = i == vertices.count - 1
            let vertex = vertices[i]
            if (vertex.closes && !end) || (end && vertex.incoming == nil) { continue }
            guard let id = start ? first : end ? last : mid else { continue }
            let fields = attributes[id]
            let scale = fields["markerUnits"] == "userSpaceOnUse" ? 1 : strokeWidth
            let angle = vertex.angle(fields["orient"], first: start, last: end)
            guard scale > 0, angle.isFinite, SVGViewport.length(fields["markerWidth"], default: 3) > 0,
                  SVGViewport.length(fields["markerHeight"], default: 3) > 0 else { continue }
            let sine = sin(angle), cosine = cos(angle)
            // Avoid fractional mask coverage from Float trig at exact quarter turns.
            let rotation = GTransform.fromSinCos(abs(sine) <= Float.ulpOfOne ? 0 : sine,
                                                 abs(cosine) <= Float.ulpOfOne ? 0 : cosine)
            let local = GTransform.then(.scale(scale, scale), rotation)
            let position = local.postTranslate(vertex.point.x, vertex.point.y)
            let transform = GTransform.then(position, scope.transform)
            let marker = Scope(layer: scope.layer, transform: transform, viewport: scope.viewport)
            work.append(.enter(id, marker, definition: true))
        }
    }
}
