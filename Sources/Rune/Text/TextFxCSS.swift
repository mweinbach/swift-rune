import Foundation

// MARK: - CSS export for text gradients, glyph strokes, and drop shadows
//
// `runtime/web/export/css.rs` `text()` deltas of upstream 3d3438bcd (`background-clip: text`
// linear gradient) and 49a215ed3 (`-webkit-text-stroke` + `paint-order`, `text-shadow`).

extension HTMLCSSExporter {
    /// Appends `El.textGradient`, `El.textStroke`, and `El.textShadow` declarations.
    static func textFxCSS<State>(_ el: El<State>, into d: inout [Decl]) {
        guard el.runtimeExtraCount > 0 else { return }
        if let grad = el.textGradientSpec, !grad.isEmpty {
            let stops = grad.stops.map { "\(color($0.color)) \(num($0.position * 100))%" }
            d.append(Decl("background-image", "linear-gradient(\(num(grad.angle * 180 / .pi))deg,\(stops.joined(separator: ",")))"))
            d.append(Decl("background-origin", "content-box"))
            d.append(Decl("-webkit-background-clip", "text"))
            d.append(Decl("background-clip", "text"))
            d.append(Decl("-webkit-text-fill-color", "transparent"))
        }
        if let st = el.textStrokeSpec, st.width > 0, st.color.a > 0 {
            d.append(Decl("-webkit-text-stroke", "\(px(st.width * 2)) \(color(st.color))"))
            d.append(Decl("paint-order", "stroke fill"))
        }
        let shadows = el.textShadowSpecs.filter { $0.color.a > 0 }
            .map { "\(px($0.x)) \(px($0.y)) \(px($0.blur)) \(color($0.color))" }
        if !shadows.isEmpty {
            d.append(Decl("text-shadow", shadows.joined(separator: ", ")))
        }
    }
}
