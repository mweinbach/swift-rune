// crates/rune/src/input/keycaps.rs
import Foundation
import RuneRef

/// A second tree keeps screencast keys and pointer feedback independent of
/// the app's layout, input, trace, and accessibility hierarchy.
final class HeadlessInputOverlay {
    private struct Badge: Equatable {
        let id: UInt64
        let label: String
    }

    private struct Ripple: Equatable {
        let id: UInt64
        let x: Float
        let y: Float
    }

    private struct Scene: Equatable {
        var badges = [Badge]()
        var ripples = [Ripple]()
        var corner = KeycapsCorner.bottomLeft
        var dark = false
    }

    private var keycaps = Keycaps()
    private var nextRipple: UInt64 = 0
    private var presses: [(ripple: Ripple, t: Double)] = []
    private var runtime: Runtime<Scene>?
    private var layer: RefScene?
    private var pixels: Frame?

    func presented(_ key: String) -> [Float]? { runtime?.presented(key)?.rect }

    func note(_ step: ScriptStep, point: Vec2, time: Double) {
        switch step.action {
        case .down:
            presses.append((Ripple(id: nextRipple, x: point.x, y: point.y), time))
            nextRipple &+= 1
        case .keyDown(let event), .keyRepeat(let event), .physicalKey(_, let event, _):
            keycaps.key(at: step.t, event: event)
        case .physical(let physical):
            if case let .key(code, mods, true, _, _, _) = physical,
               let shortcut = try? ParsedShortcut.fromPhysicalKey(code, mods: mods) {
                keycaps.chord(at: step.t, physical: shortcut)
            }
        case .shortcut(let chord): keycaps.chord(at: step.t, shortcut: chord)
        default: break
        }
    }

    private static func view(_ state: Scene, _ cx: inout Cx<Scene>) -> El<Scene> {
        var badges: El<Scene> = col().gap(8).children(state.badges.map { badge($0, dark: state.dark) })
        let margin: Float = 24
        switch state.corner {
        case .bottomLeft: badges = badges.itemsStart().pin(bottom: margin, left: margin)
        case .bottom: badges = badges.itemsCenter().pin(right: 0, bottom: margin, left: 0)
        case .bottomRight: badges = badges.itemsEnd().pin(right: margin, bottom: margin)
        case .topLeft: badges = badges.itemsStart().pin(top: margin, left: margin)
        case .top: badges = badges.itemsCenter().pin(top: margin, right: 0, left: 0)
        case .topRight: badges = badges.itemsEnd().pin(top: margin, right: margin)
        }
        return el().sizeFull().child(badges).children(state.ripples.map(ripple))
    }

    private static func badge(_ badge: Badge, dark: Bool) -> El<Scene> {
        let fill = oklcha(dark ? 0.22 : 0.99, 0, 0, 0.96)
        let border = oklcha(dark ? 1 : 0, 0, 0, dark ? 0.16 : 0.12)
        let ink = dark ? Color.white : oklcha(0.2, 0, 0, 1)
        let shadow = oklcha(0, 0, 0, dark ? 0.4 : 0.18)
        return el().key("cap-\(badge.id)").px(12).py(6).rounded(9)
            .bg(fill).border(1, border).shadow(y: 4, blur: 14, color: shadow)
            .child(text(badge.label).font(TextStyle(size: 18, weight: 600)).color(ink))
            .transition(.asymmetric(insertion: .scale(0.85), removal: .opacity).holdLayout())
    }

    private static func ripple(_ press: Ripple) -> El<Scene> {
        let radius: Float = 14
        return el().key("ripple-\(press.id)").absolute(x: press.x - radius, y: press.y - radius)
            .size(2 * radius, 2 * radius).rounded(radius)
            .bg(oklcha(0.5, 0, 0, 0.3)).border(2, oklcha(1, 0, 0, 0.95))
            .shadow(y: 0, blur: 6, color: oklcha(0, 0, 0, 0.55))
            .transition(.asymmetric(insertion: .scale(0.4), removal: .scale(2.2)))
    }

    /// Step even on frames whose pixels are not requested. This preserves
    /// the animation's phase when a snapshot follows a burst of typing.
    func advance(viewport: Vec2, args: ToolingArgs, at time: Double, dark: Bool, srgbBlend: Bool) {
        guard args.keysCorner != nil || args.showPointer else { return }
        presses.removeAll { time - $0.t >= 0.12 }
        let visible = keycaps.visible(at: time)
        let next = Scene(
            badges: args.keysCorner == nil ? [] : visible.map { Badge(id: $0.id, label: $0.label) },
            ripples: args.showPointer ? presses.map(\.ripple) : [],
            corner: args.keysCorner ?? .bottomLeft, dark: args.keysThemeDark ?? dark
        )
        let rt: Runtime<Scene>
        if let runtime {
            rt = runtime
            if rt.viewport != viewport || rt.pixelScale != args.pixelScale {
                rt.setViewport(viewport, pixelScale: args.pixelScale)
            }
        } else {
            rt = Runtime(state: Scene(), viewport: viewport, pixelScale: args.pixelScale,
                         systemDark: true, view: Self.view)
            rt.clearColor = .transparent
            runtime = rt
        }
        if rt.srgbBlend != srgbBlend { rt.setSrgbBlend(srgbBlend, at: time) }
        // The overlay's update belongs to the beginning of this interval.
        // Rune commits the new badges and then advances frame(dt), so the
        // insertion gets the same elapsed time as the app's captured frame.
        if rt.state != next { rt.update { state, _ in state = next } }
        pixels = nil
        let frame = rt.frame(at: time)
        layer = frame.primitives.isEmpty ? nil : frame
    }

    /// The overlay texture uses the destination's working color space and
    /// premultiplied coverage. Reading it never reads back the app texture.
    func texture() throws -> Frame? {
        guard let layer else { return nil }
        if let pixels { return pixels }
        let values = try RuneRef.renderPremultiplied(layer, surfaces: [])
        var bytes = [UInt8](repeating: 0, count: values.count * 4)
        for (i, value) in values.enumerated() where value.w > 0 {
            let p = i * 4
            bytes[p] = CapturePixels.byte(value.x)
            bytes[p + 1] = CapturePixels.byte(value.y)
            bytes[p + 2] = CapturePixels.byte(value.z)
            bytes[p + 3] = CapturePixels.byte(value.w)
        }
        let result = Frame(width: layer.width, height: layer.height, rgba: bytes)
        pixels = result
        return result
    }

    /// CPU companions and native output use the same premultiplied layer.
    func paint(_ image: Frame) throws -> Frame {
        guard let fg = try texture(), let layer else { return image }
        return Self.paint(fg, over: image, srgbBlend: layer.srgbBlend)
    }

    /// Recording may deliver the pixels several frames after the keycap or
    /// pointer press was sampled. Use the layer captured with that frame.
    static func paint(_ fg: Frame, over image: Frame, srgbBlend: Bool) -> Frame {
        let width = min(fg.width, image.width), height = min(fg.height, image.height)
        var result = image
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * fg.width + x) * 4
                if fg.rgba[p + 3] == 0 { continue }
                let q = (y * image.width + x) * 4
                let alpha = Float(fg.rgba[p + 3]) / 255
                let behind = Float(image.rgba[q + 3]) / 255 * (1 - alpha)
                let out = alpha + behind
                for c in 0..<3 {
                    let byte = image.rgba[q + c]
                    let base = srgbBlend ? Float(byte) / 255 : CapturePixels.srgbDecodeTable[Int(byte)]
                    let mixed = (Float(fg.rgba[p + c]) / 255 + base * behind) / out
                    result.rgba[q + c] = CapturePixels.byte(srgbBlend ? mixed : Color.extendedSrgbEncode(mixed))
                }
                result.rgba[q + 3] = CapturePixels.byte(out)
            }
        }
        return result
    }
}
