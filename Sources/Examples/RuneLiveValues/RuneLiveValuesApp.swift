/// Live-bound opacity, cursor offset, needle rotation, and wrapped/truncated live text updated
/// at 60–120 Hz from background threads without rebuilding the view (`examples/live-values`).
import Foundation
import Rune
import RuneMotion

public func formatLiveCaption(angle: Float, tick: UInt64) -> String {
    String(format: "Angle %.2f rad at tick %03llu (wrapped live caption)", angle, tick)
}

public func formatLiveTicker(angle: Float, tick: UInt64) -> String {
    let degrees = angle * (180.0 / Float.pi)
    return String(format: "Needle %.0f deg — frame %03llu / 480", degrees, tick)
}

public struct LiveValuesState: Sendable {
    public var levels: [Float]
    public var cursors: [Vec2]
    public var angle: Float = 0.0
    public var caption: String
    public var ticker: String
    public var tick: UInt64 = 0
    public var liveLevels: [Live<Float>]
    public var liveCursors: [Live<Vec2>]
    public var liveAngle: Live<Float>
    public var liveCaption: LiveText
    public var liveTicker: LiveText
    public var rebuild: Bool = false
    public var smooth: Bool = false
    public var fixedSceneTick: Bool = false

    public init(rebuild: Bool = false) {
        self.levels = Array(repeating: 0.5, count: 16)
        self.cursors = Array(repeating: .zero, count: 4)
        self.angle = 0.0
        self.caption = formatLiveCaption(angle: 0.0, tick: 0)
        self.ticker = formatLiveTicker(angle: 0.0, tick: 0)
        self.liveLevels = (0..<16).map { _ in Live<Float>(0.5) }
        self.liveCursors = (0..<4).map { _ in Live<Vec2>(.zero) }
        self.liveAngle = Live<Float>(0.0)
        self.liveCaption = LiveText(formatLiveCaption(angle: 0.0, tick: 0))
        self.liveTicker = LiveText(formatLiveTicker(angle: 0.0, tick: 0))
        self.rebuild = rebuild
        sample(tick: 0)
    }

    public mutating func sample(tick: UInt64) {
        self.tick = tick
        if tick % 2 == 0 {
            for i in 0..<16 {
                let v = 0.5 + 0.45 * sinf(Float(tick) / 120.0 * 3.0 + Float(i))
                levels[i] = v
            }
        }
        for i in 0..<4 {
            let t = Float(tick) / 120.0 + Float(i)
            cursors[i] = Vec2(
                250.0 + 180.0 * sinf(t),
                190.0 + 120.0 * cosf(t * 0.7)
            )
        }
        angle = Float(tick) / 120.0 * (2.0 * Float.pi) * 0.5
        if tick % 4 == 0 {
            caption = formatLiveCaption(angle: angle, tick: tick)
            ticker = formatLiveTicker(angle: angle, tick: tick)
        }
        if !rebuild {
            for i in 0..<16 {
                liveLevels[i].set(levels[i])
            }
            for i in 0..<4 {
                liveCursors[i].set(cursors[i])
            }
            liveAngle.set(angle)
            if tick % 4 == 0 {
                liveCaption.set(caption)
                liveTicker.set(ticker)
            }
        }
    }
}

public func liveValuesView(_ s: LiveValuesState, _ cx: inout Cx<LiveValuesState>) -> El<LiveValuesState> {
    let green = Color(r: 0.1, g: 0.8, b: 0.4, a: 1.0)
    let dialRing = Color(r: 0.2, g: 0.26, b: 0.32, a: 1.0)
    let fg = Color(r: 0.88, g: 0.92, b: 0.96, a: 1.0)
    let muted = Color(r: 0.56, g: 0.64, b: 0.72, a: 1.0)
    var grid: El<LiveValuesState> = col().gap(20)
    for y in 0..<4 {
        var line: El<LiveValuesState> = row().gap(24)
        for x in 0..<4 {
            let i = y * 4 + x
            let ring: El<LiveValuesState> = el()
                .key("speaker-\(i)")
                .size(64, 64)
                .rounded(32)
                .border(3, green)
            line = line.child(
                s.rebuild
                    ? ring.opacity(s.levels[i])
                    : ring.liveOpacity(s.liveLevels[i].binding)
            )
        }
        grid = grid.child(line)
    }

    let baseNeedle: El<LiveValuesState> = el()
        .key("needle")
        .absolute(x: 50, y: 10)
        .size(4, 42)
        .rounded(2)
        .bg(green)
        .origin(0.5, 1.0)
    let needle: El<LiveValuesState> = if s.rebuild {
        baseNeedle.rotate(s.angle)
    } else if s.smooth {
        baseNeedle.liveRotation(s.liveAngle.smooth(Spring(duration: 0.16, bounce: 0)))
    } else {
        baseNeedle.liveRotation(s.liveAngle)
    }

    let dial: El<LiveValuesState> = el()
        .key("dial")
        .size(104, 104)
        .rounded(52)
        .border(2, dialRing)
        .child(needle)
        .child(el().absolute(x: 48, y: 48).size(8, 8).rounded(4).bg(fg))

    let captionBase: El<LiveValuesState> = s.rebuild
        ? text(s.caption)
        : liveText(s.liveCaption)
    let caption: El<LiveValuesState> = captionBase
        .key("live-caption")
        .size(120, 40)
        .maxLines(2)
        .font(TextStyle(size: 12, weight: 400).features("'tnum' 1"))
        .color(fg)

    let tickerBase: El<LiveValuesState> = s.rebuild
        ? text(s.ticker)
        : liveText(s.liveTicker)
    let ticker: El<LiveValuesState> = tickerBase
        .key("live-ticker")
        .size(120, 18)
        .truncate()
        .font(TextStyle(size: 11, weight: 500).features("'tnum' 1"))
        .color(muted)

    let sidebar: El<LiveValuesState> = col()
        .w(120)
        .gap(16)
        .child(dial)
        .child(caption)
        .child(ticker)

    let layout: El<LiveValuesState> = row()
        .p(40)
        .gap(32)
        .child(grid)
        .child(sidebar)

    var root: El<LiveValuesState> = el()
        .bg(Color(r: 0.018, g: 0.024, b: 0.03, a: 1.0))
        .size(560, 440)
        .onClick { state in
            state.sample(tick: state.tick + 12)
        }
        .child(layout)

    for i in 0..<4 {
        let p = s.cursors[i]
        let cursor: El<LiveValuesState> = el()
            .key("cursor-\(i)")
            .size(12, 18)
            .rounded(3)
            .bg(green)

        if s.rebuild {
            root = root.child(cursor.pin(top: p.y, left: p.x))
        } else {
            let pinned = cursor.pin(top: 0, left: 0)
            if s.smooth {
                root = root.child(pinned.liveOffset(s.liveCursors[i].smooth(Spring(duration: 0.16, bounce: 0))))
            } else {
                root = root.child(pinned.liveOffset(s.liveCursors[i].binding))
            }
        }
    }

    return root
}

@main
public enum RuneLiveValuesApp {
    public static func makeSpec(
        arguments: [String] = Array(CommandLine.arguments.dropFirst()),
        windowed: Bool = false
    ) -> AppSpec<LiveValuesState> {
        let rebuildMode = arguments.contains("--rebuild")
        let initialState = LiveValuesState(rebuild: rebuildMode)
        let levels = initialState.liveLevels
        let cursors = initialState.liveCursors
        let angle = initialState.liveAngle
        let caption = initialState.liveCaption
        let ticker = initialState.liveTicker

        return AppSpec(
            title: "Live values",
            size: Vec2(560, 440),
            state: initialState,
            setup: { _ in
                guard windowed && !rebuildMode else { return }
                Thread.detachNewThread {
                    let start = Date()
                    for tick in 1...480 {
                        let target = start.addingTimeInterval(Double(tick) / 120.0)
                        let delay = target.timeIntervalSinceNow
                        if delay > 0 {
                            Thread.sleep(forTimeInterval: delay)
                        }
                        if tick % 2 == 0 {
                            for i in 0..<16 {
                                let v = 0.5 + 0.45 * sinf(Float(tick) / 120.0 * 3.0 + Float(i))
                                levels[i].set(v)
                            }
                        }
                        for i in 0..<4 {
                            let t = Float(tick) / 120.0 + Float(i)
                            cursors[i].set(Vec2(
                                250.0 + 180.0 * sinf(t),
                                190.0 + 120.0 * cosf(t * 0.7)
                            ))
                        }
                        let rad = Float(tick) / 120.0 * (2.0 * Float.pi) * 0.5
                        angle.set(rad)
                        if tick % 4 == 0 {
                            caption.set(formatLiveCaption(angle: rad, tick: UInt64(tick)))
                            ticker.set(formatLiveTicker(angle: rad, tick: UInt64(tick)))
                        }
                    }
                }
            },
            poll: { state, t, tx in
                if (windowed && !state.rebuild) || state.fixedSceneTick {
                    return false
                }
                let tick = UInt64((min(t, 4.0) * 120.0).rounded())
                guard tick != state.tick else { return false }
                state.sample(tick: tick)
                tx.instant()
                return state.rebuild
            },
            onKey: { state, ev, _ in
                if case .space = ev.key {
                    state.smooth.toggle()
                    return true
                }
                if case .text("r") = ev.key {
                    state.sample(tick: state.tick + 12)
                    return true
                }
                return false
            },
            view: liveValuesView
        )
        .scene("smooth") { $0.smooth = true }
        .scene("mid") {
            $0.fixedSceneTick = true
            $0.sample(tick: 120)
        }
    }

    public static func main() throws {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let filteredArgs = rawArgs.filter { $0 != "--rebuild" }
        let isHeadless = ToolingArgs.parse(filteredArgs).isHeadlessRequested
        try RuneApp.run(makeSpec(arguments: rawArgs, windowed: !isHeadless), arguments: filteredArgs)
    }
}
