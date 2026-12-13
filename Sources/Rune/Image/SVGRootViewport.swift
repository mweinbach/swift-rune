import Foundation

/// The outer viewport has two sizes. Percentage lengths are resolved before
/// missing dimensions can be restored from the document's painted geometry.
internal struct SVGRootViewport {
    let document: SVGDocument
    let intrinsic: SIMD2<Float>
    private let canvas: SIMD2<Float>
    private let projection: GTransform

    /// A missing or unrecognized length uses the default of 100%.
    /// Preserve Swift's existing support for quarter-millimetre units.
    private static func length(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if Float(value) != nil { return value }
        for unit in ["%", "px", "pt", "pc", "in", "cm", "mm", "Q", "em", "ex"] where value.hasSuffix(unit) {
            return Float(value.dropLast(unit.count)) == nil ? nil : value
        }
        return nil
    }

    static func initial(_ fields: SVGAttributes, box: GRect?, fontSize: String?) -> SIMD2<Float> {
        let font = SVGViewport.length(fontSize, default: 12, relative: 12)
        let width = length(fields["width"])
        let height = length(fields["height"])
        func axis(_ value: String?, _ reference: Float) -> Float {
            guard let value else { return reference }
            if value.hasSuffix("Q"), let number = Float(value.dropLast()) { return number * (96 / 101.6) }
            return SVGViewport.length(value, default: .nan, relative: reference, font: font)
        }
        var w = axis(width, box?.width ?? 100)
        var h = axis(height, box?.height ?? 100)
        if let box {
            if height == nil && width != nil { h = box.height * w / box.width }
            if width == nil && height != nil { w = box.width * h / box.height }
        }
        return SIMD2(w, h)
    }

    init(_ bytes: Data) throws {
        var subCount = 0
        let document = try ImageSVGSecurity.prepareDocument(bytes, subCount: &subCount)
        let fields = document.nodes[0].attributes
        let box = SVGViewport.box(fields)
        if let raw = fields["viewBox"] {
            let parts = raw.split { $0.isWhitespace || $0 == "," }
            guard parts.count == 4, parts.allSatisfy({ Float($0)?.isFinite == true }),
                  let box, box.width > 0, box.height > 0 else {
                throw ImageLoadError("invalid SVG viewBox")
            }
        }
        let restore = box == nil && ["width", "height"].contains {
            Self.length(fields[$0])?.hasSuffix("%") ?? true
        }
        let styled = restore || !document.stylesheet.rules.isEmpty || fields["style"] != nil
            ? document.styledAttributes() : nil
        let root = styled?[0] ?? fields
        let initial = Self.initial(fields, box: box, fontSize: root["font-size"])
        guard initial.x.isFinite, initial.y.isFinite, initial.x > 0, initial.y > 0 else {
            throw ImageLoadError("invalid SVG dimensions")
        }
        let fit = box.map { SVGViewport.fit($0, into: initial, aspect: root["preserveAspectRatio"]) } ?? .identity
        let transform = SVGImageRenderer.localTransform(root, viewport: initial, root: true)
        let projection = GTransform.then(fit, transform)
        var size = initial
        if restore, let styled, root["display"] != "none", SVGViewport.matches(root) {
            if let extents = try SVGImageRenderer.contentExtents(document, attributes: styled, transform: projection),
               extents.x > 0, extents.y > 0 {
                size = extents
            }
            if root["background-color"].flatMap(SVGImageRenderer.color) != nil {
                size = SIMD2(max(initial.x, size.x), max(initial.y, size.y))
            }
        }
        self.document = document
        self.projection = projection
        canvas = initial
        intrinsic = size
    }

    /// Compose the viewBox fit, root transform and uniform output scaling
    /// in that order. Rounding the allocation must not stretch either axis.
    func transform(scale: Float, shift: SIMD2<Float> = .zero) throws -> GTransform {
        let outer = GTransform(xx: scale, yy: scale, tx: shift.x, ty: shift.y)
        let result = GTransform.then(projection, outer)
        guard result.xx.isFinite, result.xy.isFinite, result.yx.isFinite,
              result.yy.isFinite, result.tx.isFinite, result.ty.isFinite else {
            throw ImageLoadError("invalid SVG transform")
        }
        return result
    }

    /// A browser's default outer size differs from the fallback viewport
    /// used during preflight. Preserve percentage resolution on the original
    /// SVG while sizing the outer image to its inferred content bounds.
    var browserMarkup: String {
        var fields = document.nodes[0].attributes
        let markup = document.markup
        guard fields["viewBox"] == nil, let end = markup.firstIndex(of: ">") else { return markup }
        let viewBox = "viewBox=\"0 0 \(intrinsic.x) \(intrinsic.y)\""
        if canvas == intrinsic {
            return "<svg \(viewBox)" + markup.dropFirst(4)
        }
        fields["width"] = String(canvas.x)
        fields["height"] = String(canvas.y)
        fields["overflow"] = "visible"
        fields.removeValue(forKey: "x")
        fields.removeValue(forKey: "y")
        var outer = "<svg xmlns=\"\(SVGDocument.namespace)\" xmlns:xlink=\"\(SVGDocument.xlink)\" \(viewBox)><svg"
        let ordered = fields.sorted { $0.key < $1.key }.map { (name: $0.key, value: $0.value) }
        SVGIconScanner.appendAttributes(ordered, to: &outer)
        if markup[..<end].last == "/" { outer += "/" }
        outer += markup[end...]
        outer += "</svg>"
        return outer
    }
}
