import Foundation
#if os(Android)
import Android
#endif

public extension PopupMenuStyle {
    /// Serializes optional `PopupMenuStyle` overrides into a CSS-ready JSON object for `rune-web-popup.mjs` (`#2152`).
    func toWebJSONObject() -> [String: Any]? {
        var out: [String: Any] = [:]
        func cssColor(_ c: Color) -> String {
            func encode(_ lin: Float) -> Int {
                let v = max(0, min(1, lin))
                let srgb = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0 / 2.4) - 0.055
                return Int((srgb * 255.0).rounded())
            }
            let r = encode(c.r), g = encode(c.g), b = encode(c.b)
            if c.a >= 0.999 {
                return "rgb(\(r), \(g), \(b))"
            }
            let alpha = (Double(max(0, min(1, c.a))) * 1000.0).rounded() / 1000.0
            return "rgba(\(r), \(g), \(b), \(alpha))"
        }
        if let background { out["background"] = cssColor(background) }
        if let text { out["text"] = cssColor(text) }
        if let muted { out["muted"] = cssColor(muted) }
        if let separator { out["separator"] = cssColor(separator) }
        if let highlight { out["highlight"] = cssColor(highlight) }
        if let fontFamily, !fontFamily.isEmpty { out["fontFamily"] = WebURLSecurity.escapeCSSFontFamily(fontFamily) }
        if let fontSize, fontSize.isFinite, fontSize > 0 { out["fontSize"] = fontSize }
        if let lineHeight, lineHeight.isFinite, lineHeight > 0 { out["lineHeight"] = lineHeight }
        if let padding, padding.isFinite, padding >= 0 { out["padding"] = padding }
        if let cornerRadius, cornerRadius.isFinite, cornerRadius >= 0 { out["cornerRadius"] = cornerRadius }
        if let itemCornerRadius, itemCornerRadius.isFinite, itemCornerRadius >= 0 { out["itemCornerRadius"] = itemCornerRadius }
        return out.isEmpty ? nil : out
    }
}

/// Presents each queued menu once and pairs answers with the window and menu that opened it.
@MainActor
final class WebPopupSession<State> {
    private let host: WebAppHost<State>
    private var serial: UInt64 = 0
    private var showing: String?
    /// Optional app-configured popup menu style (`PopupMenuStyle`, `#2152`).
    var style: PopupMenuStyle?

    init(_ host: WebAppHost<State>, style: PopupMenuStyle? = nil) {
        self.host = host
        self.style = style
    }

    /// Clamps a menu's anchor position inside the active visual viewport band (`#2572`).
    static func clampToVisualViewport(
        x: Float,
        y: Float,
        viewportWidth: Float,
        visualTop: Float,
        visualBottom: Float,
        margin: Float = 8
    ) -> (x: Float, y: Float) {
        let clampedX = max(margin, min(x, max(margin, viewportWidth - margin)))
        let minY = visualTop + margin
        let maxY = max(minY, visualBottom - margin)
        let clampedY = max(minY, min(y, maxY))
        return (clampedX, clampedY)
    }

    func take() -> Data? {
        let runtime = host.runtime
        if showing != nil && runtime.popupIsOpen { return nil }
        let needsHide = showing != nil
        showing = nil
        while let next = runtime.takePopup() {
            guard case .success(let show) = next else { continue }
            let rawX: Float, rawY: Float, width: Float
            switch show.anchor {
            case .point(let px, let py): (rawX, rawY, width) = (px, py, 0)
            case .rect(let rect):
                let positioned = show.menu.entries.contains {
                    guard case .item(let item) = $0 else { return false }
                    return item.id == show.menu.selectedId
                }
                (rawX, rawY, width) = (rect.left, positioned ? rect.top : rect.bottom, rect.width)
            }
            var x = rawX
            var y = rawY
            if let vv = host.visualViewport {
                let clamped = Self.clampToVisualViewport(
                    x: x,
                    y: y,
                    viewportWidth: runtime.viewport.x,
                    visualTop: vv.top,
                    visualBottom: vv.bottom
                )
                x = clamped.x
                y = clamped.y
            }
            serial &+= 1
            let token = String(serial)
            var payload: [String: Any] = [
                "menu": show.menu.toJSONObject(),
                "token": token,
                "x": x,
                "y": y,
                "minWidth": width,
                "dark": runtime.systemDark,
            ]
            if let styleObj = style?.toWebJSONObject() {
                payload["style"] = styleObj
            }
            if let vv = host.visualViewport {
                payload["visualViewport"] = [vv.top, vv.bottom, vv.layoutHeight]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
                try? runtime.resolvePopup(nil)
                continue
            }
            showing = token
            return data
        }
        return needsHide ? Data("{}".utf8) : nil
    }

    func answer(_ id: String?, token: String?) -> Bool {
        guard let token, showing == token, host.runtime.popupIsOpen else { return false }
        showing = nil
        do { try host.runtime.resolvePopup(id) }
        catch { try? host.runtime.resolvePopup(nil) }
        // Restore active text field focus when the popup closes (`#1805`).
        host.syncField(activate: true)
        return true
    }

    func secondaryClaim() -> Data? {
        let runtime = host.runtime
        var claim = ["kind": runtime.secondaryClaim()]
        if runtime.selectionState.coordinator.phase.selection != nil,
           let text = runtime.copySelectionText(), !text.isEmpty {
            claim["selection"] = text
        }
        let point = runtime.pointerPosition
        var index = runtime.hitTest(at: point, predicate: { _ in true })?.node.index
        while let i = index {
            let node = runtime.flatNodes[i]
            if node.el.isSecure || node.el.handlers.editLens != nil { break }
            if let link = runtime.linkIndex(atPath: node.path, at: point),
               node.el.textLinks.indices.contains(link) {
                let raw = node.el.textLinks[link].id
                if let safe = WebURLSecurity.checkHref(raw) {
                    claim["href"] = safe
                }
                break
            }
            if let url = node.el.linkURL {
                if let safe = WebURLSecurity.checkHref(url) {
                    claim["href"] = safe
                }
                break
            }
            if claim["text"] == nil { claim["text"] = node.el.plainText }
            index = node.parentIndex
        }
        return try? JSONEncoder().encode(claim)
    }
}
