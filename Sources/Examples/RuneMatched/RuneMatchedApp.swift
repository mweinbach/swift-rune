import Foundation
import Rune
import RuneKit
import RuneMotion

/// Port of `examples/matched`: shared-element motion with `El.matched`, timed curves
/// (`matchedMotion`, `pressMotion`, `transitionMotion`, `frameMotion`), in-place matched flight
/// (`El.matchedInPlace`) + `El.enterInInstant`, and streaming / mipmapped `Pixels` (`Pixels.replace`,
/// `Pixels.withRGBA`, `ImageCache.rgbaInto`).
private let matchedScenes: [(sky: [UInt8], ground: [UInt8], sun: [UInt8])] = [
    ([255, 166, 120], [58, 40, 92], [255, 236, 170]),
    ([120, 200, 255], [30, 90, 70], [255, 255, 235]),
    ([196, 150, 255], [40, 30, 70], [255, 200, 240]),
    ([255, 214, 120], [120, 60, 30], [255, 250, 220]),
]

private let sceneNames = ["Dusk", "Lake", "Haze", "Dune"]
let matchedBoardSide: UInt32 = 256
private let matchedSegments = ["Overview", "Details", "Activity"]

private func generatePicture(_ index: Int) -> Pixels {
    let w = 320
    let h = 240
    let (sky, ground, sun) = matchedScenes[index]
    var rgba: [UInt8] = []
    rgba.reserveCapacity(w * h * 4)

    func mix(_ a: [UInt8], _ b: [UInt8], _ t: Float) -> [Float] {
        (0..<3).map { k in
            let af = Float(a[k])
            let bf = Float(b[k])
            return af + (bf - af) * t
        }
    }

    for y in 0..<h {
        let v = Float(y) / Float(h)
        for x in 0..<w {
            let u = Float(x) / Float(w)
            let horizon = 0.62 + 0.04 * sinf(u * 6.0 + Float(index))
            let land = max(0.0, min(1.0, (v - horizon) * Float(h) + 0.5))
            let airBase = mix(sky, ground, powf(min(1.0, v / horizon), 2.2) * 0.5)
            let dx = u - 0.3 - 0.12 * Float(index)
            let dy = (v - 0.42) * 0.75
            let d = sqrtf(dx * dx + dy * dy)
            let glow = powf(max(0.0, min(1.0, 1.0 - d / 0.16)), 0.6)
            let air = (0..<3).map { k in
                airBase[k] + (Float(sun[k]) - airBase[k]) * glow
            }
            let soil = mix(ground, [10, 10, 16], max(0.0, v - horizon) * 1.6)
            for k in 0..<3 {
                let px = air[k] + (soil[k] - air[k]) * land
                rgba.append(UInt8(max(0.0, min(255.0, px))))
            }
            rgba.append(255)
        }
    }

    let p = Pixels()
    p.set(width: UInt32(w), height: UInt32(h), rgba: rgba)
    return p
}

func fillCheckerboard(_ buf: inout [UInt8], phase: UInt32) {
    let len = Int(matchedBoardSide * matchedBoardSide * 4)
    if buf.count != len {
        buf = [UInt8](repeating: 0, count: len)
    }
    for y in 0..<matchedBoardSide {
        for x in 0..<matchedBoardSide {
            let v: UInt8 = (x + y + phase) % 2 == 0 ? 0 : 255
            let i = Int((y * matchedBoardSide + x) * 4)
            buf[i] = v
            buf[i + 1] = v
            buf[i + 2] = v
            buf[i + 3] = 255
        }
    }
}

final class MatchedImageCacheBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: ImageCache?

    func set(_ cache: ImageCache) {
        lock.lock()
        self.cache = cache
        lock.unlock()
    }

    func get() -> ImageCache? {
        lock.lock()
        defer { lock.unlock() }
        return cache
    }
}

private final class MatchedSignal: @unchecked Sendable {
    private let cond = NSCondition()
    private var ready = false

    func signal() {
        cond.lock()
        ready = true
        cond.signal()
        cond.unlock()
    }

    func wait(timeout seconds: TimeInterval) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        cond.lock()
        while !ready {
            if !cond.wait(until: deadline) { break }
        }
        cond.unlock()
    }
}

struct MatchedState: Sendable {
    var picked: Int = 0
    var zoomed: Bool = false
    var timed: Bool = false
    var pictures: [Pixels] = (0..<4).map(generatePicture)
    var mipsMode: Bool = false
    var inPlaceMode: Bool = false
    var segment: Int = 0
    var toast: UInt32? = nil
    var toastSeq: UInt32 = 0
    var cache: ImageCache? = nil
    var cacheBox: MatchedImageCacheBox? = nil
    var streamed: Pixels = Pixels()
    var mipmapped: Pixels = Pixels()
    var spare: [UInt8] = []
    var frame: UInt32 = 0
    var reused: UInt32 = 0

    mutating func stepStream(waitMips: Bool) {
        frame &+= 1
        let len = Int(matchedBoardSide * matchedBoardSide * 4)
        var buf = spare
        spare = []
        let wasReused = buf.capacity >= len
        fillCheckerboard(&buf, phase: frame)
        let mipBytes = buf
        spare = streamed.replace(width: matchedBoardSide, height: matchedBoardSide, rgba: buf)
        if wasReused {
            reused &+= 1
        }
        if waitMips {
            let sig = MatchedSignal()
            let localCache = ImageCache(wake: { sig.signal() })
            localCache.rgbaInto(mipmapped, width: matchedBoardSide, height: matchedBoardSide, data: mipBytes)
            sig.wait(timeout: 10.0)
        } else if let activeCache = cache ?? cacheBox?.get() {
            activeCache.rgbaInto(mipmapped, width: matchedBoardSide, height: matchedBoardSide, data: mipBytes)
        }
    }

    mutating func enterMips(waitMips: Bool) {
        mipsMode = true
        if streamed.size == (0, 0) {
            // Prime three frames: frame 1 fills `streamed`, frame 2 hands frame 1's buffer back into
            // `spare`, and frame 3 reuses `spare` with zero reallocation.
            stepStream(waitMips: false)
            stepStream(waitMips: false)
            stepStream(waitMips: waitMips)
        }
    }
}

func toggleMatchedToast(_ s: inout MatchedState, _ tx: inout Tx) {
    tx.instant()
    if s.toast != nil {
        s.toast = nil
    } else {
        s.toastSeq &+= 1
        s.toast = s.toastSeq
    }
}

private func tileEl(_ s: MatchedState, _ i: Int) -> El<MatchedState> {
    let id = "tile-\(i + 1)"
    var t: El<MatchedState> = el()
        .key(id)
        .matched(id)
        .grow(1)
        .rounded(20)
        .clip(true)
        .bg(.black)
        .onClick { state in
            if state.zoomed {
                state.zoomed = false
            } else {
                state.picked = i
                state.zoomed = true
            }
        }
        .child(el().sizeFull().pixelsFit(s.pictures[i], .fill).surfaceSnapCropOrigin())
        .child(
            text("\(i + 1)  \(sceneNames[i])")
                .font(TextStyle(size: 22, weight: 600))
                .color(.white)
                .absolute(x: 18, y: 14)
        )

    if s.timed {
        t = t
            .matchedMotion(.tween(duration: 0.24, easing: .easeInOut))
            .press(Color.white.alpha(0.10))
            .pressScale(0.97)
            .pressMotion(
                .tween(duration: 0.12, easing: .easeOut),
                .tween(duration: 0.16, easing: .easeOut)
            )
    }

    if s.picked == i {
        var ring: El<MatchedState> = el()
            .absolute(x: 0, y: 0)
            .sizeFull()
            .rounded(20)
            .border(3, .white)
        if s.timed {
            ring = ring
                .transition(.opacity)
                .transitionMotion(
                    .tween(duration: 0.18, easing: .easeOut),
                    .tween(duration: 0.16, easing: .easeOut)
                )
        }
        t = t.child(ring)
    }
    return t
}

private func mipsCard(
    title: String,
    subtitle: String,
    pixels: Pixels,
    theme: ThemeTokens
) -> El<MatchedState> {
    col()
        .grow(1)
        .p(18)
        .gap(14)
        .rounded(16)
        .bg(theme.card)
        .border(1, theme.cardBorder)
        .child(text(title).font(TextStyle(size: 16, weight: 600)).color(theme.text))
        .child(text(subtitle).font(Tok.Typography.label).color(theme.textSecondary))
        .child(
            row()
                .gap(16)
                .itemsEnd()
                .child(
                    col()
                        .gap(6)
                        .child(el().size(37, 37).rounded(4).clipRounded(4).pixels(pixels))
                        .child(text("37×37 pt").font(Tok.Typography.label).color(theme.textSecondary))
                )
                .child(
                    col()
                        .gap(6)
                        .child(el().size(64, 64).rounded(6).clipRounded(6).pixels(pixels))
                        .child(text("64×64 pt").font(Tok.Typography.label).color(theme.textSecondary))
                )
                .child(
                    col()
                        .gap(6)
                        .child(el().size(112, 112).rounded(8).clipRounded(8).pixels(pixels))
                        .child(text("112×112 pt").font(Tok.Typography.label).color(theme.textSecondary))
                )
        )
}

private func mipsView(_ s: MatchedState, theme: ThemeTokens) -> El<MatchedState> {
    let sample = s.streamed.withRGBA { w, h, bytes in
        "\(w)×\(h) px · pixel[0]=(\(bytes[0]), \(bytes[1]), \(bytes[2]), \(bytes[3]))"
    } ?? "empty"
    let streamInfo = "frame \(s.frame) · recycled \(s.reused)× · with_rgba: \(sample)"
    let hasMipRaw = s.mipmapped.withRGBA { _, _, _ in () } != nil
    let mipSize = s.mipmapped.size
    let mipInfo = "\(mipSize.width)×\(mipSize.height) px · with_rgba: \(hasMipRaw ? "Some(())" : "None")"
    let nextBtn: El<MatchedState> = el()
        .key("next-frame")
        .px(12)
        .py(6)
        .rounded(8)
        .bg(theme.card)
        .border(1, theme.cardBorder)
        .role(.button)
        .label("Next frame")
        .onClick { state in
            state.stepStream(waitMips: false)
        }
        .child(text("Next frame (R)").font(Tok.Typography.label).color(theme.text))

    return col()
        .key("mips-stage")
        .wFull()
        .grow(1)
        .gap(16)
        .child(
            row()
                .gap(12)
                .itemsCenter()
                .child(text("256×256 1 px checkerboard downscaled on one Pixels handle").font(Tok.Typography.label).color(theme.textSecondary))
                .child(nextBtn)
        )
        .child(
            row()
                .wFull()
                .grow(1)
                .gap(16)
                .child(mipsCard(title: "Pixels::replace (unmipped stream)", subtitle: streamInfo, pixels: s.streamed, theme: theme))
                .child(mipsCard(title: "ImageCache::rgba_into (mipmapped)", subtitle: mipInfo, pixels: s.mipmapped, theme: theme))
        )
}

private func inPlaceView(_ s: MatchedState, theme: ThemeTokens) -> El<MatchedState> {
    let accent = Tok.accent(0, dark: true)
    var bgRow: El<MatchedState> = row().key("seg-bg").absolute(x: 4, y: 4).size(352, 32)
    for k in 0..<matchedSegments.count {
        var slot: El<MatchedState> = el().key("seg-slot-\(k)").grow(1).hFull()
        if s.segment == k {
            var pill: El<MatchedState> = el()
                .key("seg-pill-\(k)")
                .matched("seg-pill")
                .matchedInPlace()
                .wFull()
                .hFull()
                .rounded(7)
                .bg(accent)
            if s.timed {
                pill = pill.matchedMotion(.tween(duration: 0.22, easing: .easeInOut))
            }
            slot = slot.child(pill)
        }
        bgRow = bgRow.child(slot)
    }

    var labelRow: El<MatchedState> = row().key("seg-labels").absolute(x: 4, y: 4).size(352, 32)
    for (k, name) in matchedSegments.enumerated() {
        let active = s.segment == k
        labelRow = labelRow.child(
            el()
                .key("seg-btn-\(k)")
                .grow(1)
                .hFull()
                .center()
                .role(.tab)
                .label(name)
                .checked(active)
                .positionInSet(k + 1, size: matchedSegments.count)
                .onClick { state in state.segment = k }
                .child(text(name).font(Tok.Typography.label).color(active ? .white : theme.textSecondary))
        )
    }

    let segmented: El<MatchedState> = el()
        .key("seg-track")
        .size(360, 40)
        .rounded(10)
        .clipRounded(10)
        .bg(theme.controlOff)
        .role(.tabList)
        .label("View mode")
        .child(bgRow)
        .child(labelRow)

    let segCard: El<MatchedState> = col()
        .key("seg-card")
        .wFull()
        .p(18)
        .gap(12)
        .rounded(16)
        .bg(theme.card)
        .border(1, theme.cardBorder)
        .child(text("In-place matched flight (El::matched_in_place)").font(TextStyle(size: 16, weight: 600)).color(theme.text))
        .child(text("The selection pill flies in its destination's paint order behind all segment labels, staying inside the rounded clip.").font(Tok.Typography.label).color(theme.textSecondary))
        .child(segmented)

    let toastBtn: El<MatchedState> = el()
        .key("toast-btn")
        .px(12)
        .py(6)
        .rounded(8)
        .bg(theme.controlOff)
        .border(1, theme.cardBorder)
        .role(.button)
        .label("Toggle toast")
        .onClick(toggleMatchedToast)
        .child(text("Toggle toast (Space)").font(Tok.Typography.label).color(theme.text))

    let instantBar: El<MatchedState> = row()
        .key("instant-counter")
        .gap(10)
        .itemsCenter()
        .child(
            el()
                .key("instant-bar-track")
                .w(44)
                .h(6)
                .rounded(3)
                .bg(theme.controlOff)
                .child(
                    el()
                        .key("instant-bar")
                        .w(Float((s.toastSeq % 4) + 1) * 11.0)
                        .h(6)
                        .rounded(3)
                        .bg(accent)
                        .motionIntent(.step)
                )
        )
        .child(
            text("Instant commits: \(s.toastSeq)")
                .key("instant-count")
                .w(140)
                .font(Tok.Typography.label)
                .color(theme.textSecondary)
                .motionIntent(.cut)
        )

    var toastSlot: El<MatchedState> = row().key("toast-slot").wFull().h(42).itemsCenter()
    if let n = s.toast {
        toastSlot = toastSlot.child(
            el()
                .key("instant-toast-\(n)")
                .px(14)
                .py(10)
                .rounded(10)
                .bg(accent.alpha(0.18))
                .border(1, accent.alpha(0.45))
                .role(.status)
                .liveRegion(.polite)
                .motionIntent(.cut)
                .transition(
                    Transition.scale(0.95)
                        .combined(with: Transition.offset(x: 0, y: 6))
                        .combined(with: .opacity)
                )
                .enterInInstant()
                .child(text("Toast #\(n) entered during Tx::instant()").font(Tok.Typography.label).color(theme.text))
        )
    }

    let toastCard: El<MatchedState> = col()
        .key("toast-card")
        .wFull()
        .p(18)
        .gap(12)
        .rounded(16)
        .bg(theme.card)
        .border(1, theme.cardBorder)
        .child(text("Entrance in an instant commit (El::enter_in_instant)").font(TextStyle(size: 16, weight: 600)).color(theme.text))
        .child(text("Clicking commits with Tx::instant(): the bar snaps and dismissal unmounts at once, while the new toast still plays its entrance.").font(Tok.Typography.label).color(theme.textSecondary))
        .child(row().gap(14).itemsCenter().child(toastBtn).child(instantBar))
        .child(toastSlot)

    return col()
        .key("in-place-stage")
        .wFull()
        .grow(1)
        .gap(16)
        .child(segCard)
        .child(toastCard)
}

func matchedView(_ s: MatchedState, _ cx: inout Cx<MatchedState>) -> El<MatchedState> {
    let theme = Tok.theme(dark: true)
    let hintText: String = if s.mipsMode {
        "r next frame    m back to grid"
    } else if s.inPlaceMode {
        "1–3 segment    space toast (Tx::instant)    t curves    i back to grid"
    } else {
        "1–4 pick    ↩ zoom    esc back    t curves    i in-place    m mips"
    }
    let hint: El<MatchedState> = text(hintText)
        .font(Tok.Typography.label)
        .color(theme.textSecondary)

    var bar: El<MatchedState> = el()
        .key("pick-bar")
        .w(Float(s.picked + 1) * 24.0)
        .h(4)
        .rounded(2)
        .bg(Tok.accent(0, dark: true))
    if s.timed {
        bar = bar.frameMotion(.tween(duration: 0.20, easing: .easeOut))
    }
    let pickTrack: El<MatchedState> = el()
        .key("pick-track")
        .w(96)
        .h(4)
        .rounded(2)
        .bg(theme.controlOff)
        .child(bar)

    var modeBtn: El<MatchedState> = row()
        .key("mode")
        .gap(8)
        .px(10)
        .py(4)
        .rounded(8)
        .bg(theme.card)
        .press(theme.text.alpha(0.12))
        .pressScale(0.97)
        .onClick { state in state.timed.toggle() }
        .child(text("Spring").font(Tok.Typography.label).color(!s.timed ? theme.text : theme.textSecondary))
        .child(text("Timed").font(Tok.Typography.label).color(s.timed ? Tok.accent(0, dark: true) : theme.textSecondary))
    if s.timed {
        modeBtn = modeBtn.pressMotion(
            .tween(duration: 0.12, easing: .easeOut),
            .tween(duration: 0.16, easing: .easeOut)
        )
    }

    let header: El<MatchedState> = row()
        .wFull()
        .centerY()
        .justifyBetween()
        .child(hint)
        .child(row().gap(12).centerY().child(pickTrack).child(modeBtn))

    let stage: El<MatchedState>
    if s.mipsMode {
        stage = mipsView(s, theme: theme)
    } else if s.inPlaceMode {
        stage = inPlaceView(s, theme: theme)
    } else {
        var stageCol: El<MatchedState> = col()
            .key("stage")
            .wFull()
            .grow(1)
            .minH(0)
        if s.zoomed {
            stageCol = stageCol.child(tileEl(s, s.picked))
        } else {
            func pair(_ a: Int) -> El<MatchedState> {
                row()
                    .key("row-\(a)")
                    .grow(1)
                    .minH(0)
                    .gap(12)
                    .child(tileEl(s, a))
                    .child(tileEl(s, a + 1))
            }
            var grid: El<MatchedState> = col()
                .key("grid")
                .grow(1)
                .minH(0)
                .gap(12)
                .transition(.scale(0.96))
                .child(pair(0))
                .child(pair(2))
            if s.timed {
                grid = grid.transitionMotion(
                    .tween(duration: 0.20, easing: .easeOut),
                    .tween(duration: 0.18, easing: .easeOut)
                )
            }
            stageCol = stageCol.child(grid)
        }
        stage = stageCol
    }

    return col()
        .sizeFull()
        .p(24)
        .gap(14)
        .bg(theme.bg)
        .child(header)
        .child(stage)
}

func matchedOnKey(_ state: inout MatchedState, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
    switch event.key {
    case .text(let t) where t.lowercased() == "m":
        if state.mipsMode {
            state.mipsMode = false
        } else {
            state.inPlaceMode = false
            state.enterMips(waitMips: false)
        }
        return true
    case .text(let t) where t.lowercased() == "i":
        state.inPlaceMode.toggle()
        if state.inPlaceMode { state.mipsMode = false }
        return true
    case .text(let t) where state.mipsMode && t.lowercased() == "r":
        state.stepStream(waitMips: false)
        return true
    case .text(let t) where state.inPlaceMode:
        if t == " " {
            toggleMatchedToast(&state, &tx)
            return true
        }
        if let n = Int(t), (1...3).contains(n) {
            state.segment = n - 1
            return true
        }
        if t.lowercased() == "t" {
            state.timed.toggle()
            return true
        }
        return false
    case .space where state.inPlaceMode:
        toggleMatchedToast(&state, &tx)
        return true
    case .text(let t) where !state.mipsMode && !state.inPlaceMode && !state.zoomed:
        if let n = Int(t), (1...4).contains(n) {
            state.picked = n - 1
            return true
        }
        if t.lowercased() == "t" {
            state.timed.toggle()
            return true
        }
        return false
    case .text(let t) where !state.mipsMode && t.lowercased() == "t":
        state.timed.toggle()
        return true
    case .enter where !state.mipsMode && !state.inPlaceMode:
        state.zoomed = true
        return true
    case .escape where state.mipsMode:
        state.mipsMode = false
        return true
    case .escape where state.inPlaceMode:
        state.inPlaceMode = false
        return true
    case .escape:
        state.zoomed = false
        return true
    default:
        return false
    }
}

@main
enum RuneMatchedApp {
    static func makeSpec() -> AppSpec<MatchedState> {
        let cacheBox = MatchedImageCacheBox()
        var initialState = MatchedState()
        initialState.cacheBox = cacheBox
        return AppSpec<MatchedState>(
            title: "Matched",
            size: Vec2(720, 480),
            state: initialState,
            setup: { waker in
                cacheBox.set(ImageCache(wake: { waker.wake() }))
            },
            onKey: matchedOnKey,
            view: matchedView
        )
        .scene("grid") { _ in }
        .scene("one") { $0.zoomed = true }
        .scene("timed") { $0.timed = true }
        .scene("in-place") {
            $0.inPlaceMode = true
            $0.mipsMode = false
        }
        .scene("mips") {
            $0.enterMips(waitMips: true)
        }
    }

    static func main() throws {
        try RuneApp.run(makeSpec())
    }
}
