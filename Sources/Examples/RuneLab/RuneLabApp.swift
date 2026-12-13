import Foundation
import OpenCodeTheme
import Rune
import RuneDemoRendering
import RuneMotion
import RuneFX

enum Grab {
    case lamp(Vec2)
    case card(Vec2)
    case lens(Vec2)
    case key(Int)
}

enum LabShotKind: Equatable, Sendable {
    case ripple
    case rippleCard
    case ping
    case shockwave
    case zap
    case sparkles
}

struct LabShot: Sendable {
    let kind: LabShotKind
    let at: Vec2
    let t0: Float
}

struct LabPerf {
    var cpuMs: Float = 0.0
    var gpuMs: Float? = nil
    var draws: UInt32 = 0
    var live: Bool = false
}

struct LabState {
    var scene: LabScene = .lamp
    var reduced: Bool = false
    var vals: [[Float]] = defaultKnobValues()
    var now: Double = 0.0
    var perf: LabPerf = LabPerf()
    var lamp: Vec2 = lampRest
    var keys: [Animated<Float>] = (0..<keyCount).map { _ in Animated<Float>(0.0) }
    var recording: Bool = true
    var uploading: Bool = true
    var neonOn: Bool = true
    var shots = OneShots<LabShot>(cap: 8)
    var card: Animated<Vec2> = Animated<Vec2>(cardRest)
    var cardVelocity = VelocityTracker<Vec2>()
    var lens: Vec2 = lensRest
    var grab: Grab? = nil

    var draggingCard: Bool {
        if case .card = grab { return true }
        return false
    }

    /// The held value of an Animated card is constant. Shutter samples
    /// during a drag follow the measured trajectory through that value.
    func cardPosition(at time: Double) -> Vec2 {
        guard draggingCard else { return card.sample(at: time) }
        let p = card.target
        let v = cardVelocity.velocity()
        let dt = Float(time - now)
        return Vec2(p.x + v.x * dt, p.y + v.y * dt)
    }

    func k(_ scene: LabScene, _ id: String) -> Float {
        guard let i = knobSpecs(for: scene).firstIndex(where: { $0.id == id }) else {
            fatalError("No knob \(id) in \(scene.id)")
        }
        return vals[scene.idx][i]
    }

    func on(_ scene: LabScene, _ id: String) -> Bool {
        k(scene, id) > 0.5
    }

    mutating func select(_ scene: LabScene) {
        if self.scene != scene {
            self.scene = scene
            self.grab = nil
        }
    }
}

private func onLabKey(_ s: inout LabState, _ e: KeyEvent, _ tx: inout Tx) -> Bool {
    let all = LabScene.allCases
    let i = s.scene.idx
    switch e.key {
    case .arrowUp:
        s.select(all[(i + all.count - 1) % all.count])
        return true
    case .arrowDown:
        s.select(all[(i + 1) % all.count])
        return true
    default:
        return false
    }
}

@main
enum RuneLabApp {
    static func configuredHotShadersURL(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if let idx = arguments.firstIndex(of: "--hot-shaders"), idx + 1 < arguments.count {
            return URL(fileURLWithPath: arguments[idx + 1])
        }
        if let raw = environment["RUNE_HOT_SHADERS"], !raw.isEmpty {
            return URL(fileURLWithPath: raw)
        }
        return nil
    }

    static func makeApp(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> App<LabState> {
        let gfx = LabGfx()
        let app = App<LabState>(
            title: "Rune Lab",
            size: Vec2(1320, 800),
            minSize: Vec2(1080, 640),
            state: LabState(),
            view: labView
        )
        .compositor(gfx)
        .onFrameObservationWhen(FrameGate(true)) { gfx.observe($0) }
        .font(OpenCodeTheme.monoMediumFont)
        .families(["Inter", "IBM Plex Mono"])
        .modifierKeys(true)
        .onKey(onLabKey)
        .poll { s, t, _ in
            let moved = s.now != t
            s.now = t
            s.shots.prune(at: Float(t), life: 3)
            return moved && (s.shots.isAnimating(at: Float(t), life: 3)
                || !s.card.isSettled(at: t) || s.keys.contains { !$0.isSettled(at: t) })
        }
        .scene("lamp") { s, _ in s.scene = .lamp }
        .scene("flashlight") { s, _ in s.scene = .flashlight }
        .scene("gi") { s, _ in s.scene = .gi }
        .scene("keys") { s, _ in s.scene = .keys }
        .scene("godrays") { s, _ in s.scene = .godRays }
        .scene("glow") { s, _ in s.scene = .glow }
        .scene("pulses") { s, _ in s.scene = .pulses }
        .scene("electric") { s, _ in s.scene = .electric }
        .scene("fire") { s, _ in s.scene = .fire }
        .scene("motion") { s, _ in s.scene = .motion }
        .scene("lens") { s, _ in s.scene = .lens }
        .scene("lens-frost") { s, _ in
            s.scene = .lens
            if let i = knobSpecs(for: .lens).firstIndex(where: { $0.id == "frost" }) {
                s.vals[LabScene.lens.idx][i] = 1.0
            }
        }
        .scene("lens-veil") { s, _ in
            s.scene = .lens
            let setKnob: (inout [Float], String, Float) -> Void = { vals, id, v in
                if let i = knobSpecs(for: .lens).firstIndex(where: { $0.id == id }) {
                    vals[i] = v
                }
            }
            setKnob(&s.vals[LabScene.lens.idx], "frost", 1.0)
            setKnob(&s.vals[LabScene.lens.idx], "frost_sigma", 28.0)
            setKnob(&s.vals[LabScene.lens.idx], "veil", 0.6)
        }
        .scene("extras") { s, _ in s.scene = .extras }
        .scene("motion-thrown") { s, _ in
            s.scene = .motion
            s.card.set(Vec2(-60, 300))
            s.card.release(
                velocity: Vec2(2400, -900),
                target: Vec2(470, 160),
                curve: .spring(Spring(duration: 0.6, bounce: 0)),
                at: 0.0
            )
        }
        .scene("fire-reduced") { s, _ in
            s.scene = .fire
            s.reduced = true
        }

        if let shaderDir = configuredHotShadersURL(arguments: arguments, environment: environment) {
            let handle = app.handle()
            if let watcher = try? ShaderSourceRegistry.shared.watchDirectory(
                shaderDir,
                onReload: { key, source, url in
                    gfx.enqueueShaderReload(key: key, source: source, url: url)
                    handle.hotSwap(options: HotSwapOptions(settleMode: .keepScroll, reset: []))
                },
                onError: { err in
                    handle.setHotOverlay(.failed([err]))
                }
            ) {
                LabShaderWatcherRetainer.retain(watcher)
            }
        }
        return app
    }

    static func main() throws {
        try makeApp().runDemo()
    }
}

private final class LabShaderWatcherRetainer: @unchecked Sendable {
    private static let shared = LabShaderWatcherRetainer()
    private let lock = NSLock()
    private var watchers: [HotFileWatcher] = []
    static func retain(_ w: HotFileWatcher) {
        shared.lock.lock()
        shared.watchers.append(w)
        shared.lock.unlock()
    }
}
