import Foundation
import Rune
import RuneKit

/// Port of `examples/video-player`: video/audio playback with scrub bar (`Player.seekFast` during
/// drag, exact `Player.seek` on release, slider ARIA + `onStep` + `onSetValue`), off-thread
/// thumbnail filmstrip (`Thumbnails`, hover preview, click-to-seek), frame stepping
/// (`Player.step`, `Player.frameDuration`, `Player.presentedTime`), hardware media keys
/// (`App.mediaKeys`), and macOS output device routing (`Player.setOutputDevice`, `--output-device`).
public final class VideoWakerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var waker: Waker?

    public init() {}

    public func set(_ waker: Waker) {
        lock.lock()
        self.waker = waker
        lock.unlock()
    }

    public func get() -> Waker? {
        lock.lock()
        defer { lock.unlock() }
        return waker
    }
}

public struct VideoPlayerState: @unchecked Sendable {
    public static let width: Float = 480.0
    public static let scrubHeight: Float = 20.0
    public static let knobSize: Float = 12.0
    public static let trackHeight: Float = 4.0
    public static let filmstripCount: Int = 8
    public static let filmstripHeight: Float = 36.0
    public static let previewWidth: Float = 128.0
    public static let previewHeight: Float = 72.0

    public var source: MediaSource
    public var clip: Player
    public var waker: Waker?
    public var wakerBox: VideoWakerBox?
    public var filmstrip: Thumbnails?
    public var hoverThumb: Int?
    public var hidden: Bool
    public var preferredOutput: String?
    public var scrubTarget: Double?
    public var scrubBeforeDrag: Double
    public var lastTime: Double
    public var lastPresented: Double?
    public var lastSeeking: Bool
    public var lastThumbsDone: Int

    public var activeWaker: Waker? {
        waker ?? wakerBox?.get()
    }

    public init(
        clip: Player,
        source: MediaSource? = nil,
        waker: Waker? = nil,
        wakerBox: VideoWakerBox? = nil,
        filmstrip: Thumbnails? = nil,
        hoverThumb: Int? = nil,
        hidden: Bool = false,
        preferredOutput: String? = nil
    ) {
        self.source = source ?? clip.source
        self.clip = clip
        self.waker = waker
        self.wakerBox = wakerBox
        self.filmstrip = filmstrip
        self.hoverThumb = hoverThumb
        self.hidden = hidden
        self.preferredOutput = preferredOutput
        self.scrubTarget = nil
        self.scrubBeforeDrag = 0.0
        self.lastTime = 0.0
        self.lastPresented = nil
        self.lastSeeking = false
        self.lastThumbsDone = 0
    }
}

public enum VideoSource: Sendable, Equatable {
    case file(String)
    case url(String)
}

@main
public enum RuneVideoPlayerApp {
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "ogg"]

    public static func defaultVideoPath() -> String {
        let candidate = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // RuneVideoPlayer
            .deletingLastPathComponent() // Examples
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Tests/RuneTests/Fixtures/rgbw.mp4")
            .path
        if FileManager.default.fileExists(atPath: candidate) {
            return candidate
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/RuneTests/Fixtures/rgbw.mp4")
            .path
    }

    public static func parseFullOptions(
        arguments: [String],
        overrideSource: VideoSource? = nil
    ) -> (audio: Bool, source: VideoSource, outputDevice: String?) {
        let (_, extra) = ToolingProcessArgs.parseSplit(arguments)
        var audio = false
        var url: String? = nil
        var path: String? = nil
        var outputDevice: String? = nil

        var i = 0
        while i < extra.count {
            let arg = extra[i]
            if arg == "--audio" {
                audio = true
            } else if arg == "--output-device", i + 1 < extra.count {
                let uid = extra[i + 1]
                outputDevice = uid.isEmpty ? nil : uid
                i += 1
            } else if arg.hasPrefix("--output-device=") {
                let uid = String(arg.dropFirst("--output-device=".count))
                outputDevice = uid.isEmpty ? nil : uid
            } else if arg == "--url", i + 1 < extra.count {
                url = extra[i + 1]
                i += 1
            } else if arg.hasPrefix("--url=") {
                url = String(arg.dropFirst("--url=".count))
            } else if !arg.hasPrefix("-"), path == nil {
                path = arg
            }
            i += 1
        }

        let resolvedSource: VideoSource
        if let overrideSource {
            resolvedSource = overrideSource
        } else if let url {
            resolvedSource = .url(url)
        } else {
            resolvedSource = .file(path ?? defaultVideoPath())
        }
        if !audio {
            let raw: String
            switch resolvedSource {
            case .file(let p): raw = p
            case .url(let u): raw = u
            }
            let ext = URL(fileURLWithPath: raw).pathExtension.lowercased()
            if audioExtensions.contains(ext) {
                audio = true
            }
        }
        return (audio, resolvedSource, outputDevice)
    }

    public static func parseOptions(
        arguments: [String],
        overrideSource: VideoSource? = nil
    ) -> (audio: Bool, source: VideoSource) {
        let full = parseFullOptions(arguments: arguments, overrideSource: overrideSource)
        return (full.audio, full.source)
    }

    public static func makePlayer(
        arguments: [String] = Array(CommandLine.arguments.dropFirst()),
        overrideSource: VideoSource? = nil
    ) -> Player {
        let (audio, source, outputDevice) = parseFullOptions(arguments: arguments, overrideSource: overrideSource)
        let clip: Player
        if audio {
            let target: String
            switch source {
            case .file(let p): target = p
            case .url(let u): target = u
            }
            clip = Player.audio(target, playing: false, looping: false, muted: false, volume: 1.0, rate: 1.0)
        } else {
            switch source {
            case .file(let p):
                clip = Player.new(.file(URL(fileURLWithPath: p, isDirectory: false)))
            case .url(let u):
                clip = Player.new(.url(URL(string: u) ?? URL(fileURLWithPath: u, isDirectory: false)))
            }
            clip.setLooping(true)
            clip.play()
        }
        if let uid = outputDevice {
            clip.setOutputDevice(uid)
        }
        return clip
    }

    public static func statusLabel(for state: PlayerState) -> String {
        switch state {
        case .loading:
            return "Loading"
        case .ready:
            return "Paused, tap to play"
        case .playing:
            return "Playing, tap to pause"
        case .ended:
            return "Ended, tap to replay"
        case .failed(let message):
            return message
        }
    }

    /// Starts the filmstrip thumbnail batch once the clip's duration is known, off the UI thread.
    @discardableResult
    public static func ensureFilmstrip(_ s: inout VideoPlayerState) -> Bool {
        if s.clip.isAudio || s.filmstrip != nil {
            return false
        }
        guard let dur = s.clip.duration, dur > 0.0 else {
            return false
        }
        let count = VideoPlayerState.filmstripCount
        let times = (0..<count).map { (Double($0) + 0.5) * dur / Double(count) }
        var req = Thumbnails.request(s.source)
            .times(times)
            .maxSize(160)
            .precision(.nearestKeyframe)
        if let waker = s.activeWaker {
            req = req.waker(waker)
        }
        s.filmstrip = req.start()
        return true
    }

    public static func poll(_ s: inout VideoPlayerState, _ now: Double, _ tx: inout Tx) -> Bool {
        _ = now
        let startedStrip = s.activeWaker != nil && ensureFilmstrip(&s)
        let playing = s.clip.isPlaying
        let seeking = s.clip.isSeeking
        if playing || seeking {
            tx.wakeAfter(0.033)
        }
        let time = s.clip.time
        let presented = s.clip.presentedTime
        let thumbsDone = s.filmstrip?.completed ?? 0
        let changed = startedStrip
            || abs(time - s.lastTime) > 1e-3
            || presented != s.lastPresented
            || seeking != s.lastSeeking
            || thumbsDone != s.lastThumbsDone
        s.lastTime = time
        s.lastPresented = presented
        s.lastSeeking = seeking
        s.lastThumbsDone = thumbsDone
        return changed
    }

    public static func handleMediaKey(_ mediaKey: MediaKey, state: inout VideoPlayerState) {
        let clip = state.clip
        switch mediaKey {
        case .playPause:
            clip.toggle()
        case .play:
            clip.play()
        case .pause:
            clip.pause()
        case .stop:
            clip.pause()
            clip.seek(to: 0.0)
        case .next, .fastForward:
            clip.seek(to: clip.time + 5.0)
        case .previous, .rewind:
            clip.seek(to: max(0.0, clip.time - 5.0))
        }
    }

    public static func onKey(_ state: inout VideoPlayerState, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
        _ = tx
        let clip = state.clip
        switch event.key {
        case .space, .text(" "):
            clip.toggle()
            return true
        case .text("m"), .text("M"):
            clip.setMuted(!clip.isMuted)
            return true
        case .text("v"), .text("V"):
            clip.setVolume(clip.volume > 0 ? 0.0 : 1.0)
            return true
        case .text("d"), .text("D"):
            let next: String? = clip.outputDevice != nil ? nil : state.preferredOutput
            clip.setOutputDevice(next)
            return true
        case .text("l"), .text("L"):
            clip.setLooping(!clip.isLooping)
            return true
        case .text("0"):
            clip.seek(to: 0.0)
            return true
        case .text("h"), .text("H"):
            state.hidden.toggle()
            return true
        case .text(",") where !clip.isAudio:
            clip.step(by: -1)
            return true
        case .text(".") where !clip.isAudio:
            clip.step(by: 1)
            return true
        case .arrowLeft where !clip.isPlaying && !clip.isAudio:
            clip.step(by: -1)
            return true
        case .arrowRight where !clip.isPlaying && !clip.isAudio:
            clip.step(by: 1)
            return true
        case .arrowLeft:
            clip.seek(to: max(0.0, clip.time - 5.0))
            return true
        case .arrowRight:
            clip.seek(to: clip.time + 5.0)
            return true
        case .text(let name):
            if let mk = MediaKey.parse(name) {
                handleMediaKey(mk, state: &state)
                return true
            }
            return false
        default:
            return false
        }
    }

    private static func scrubBar(_ s: VideoPlayerState, _ t: ThemeTokens) -> El<VideoPlayerState> {
        let width = VideoPlayerState.width
        let scrubH = VideoPlayerState.scrubHeight
        let knob = VideoPlayerState.knobSize
        let trackH = VideoPlayerState.trackHeight
        let rawDur = s.clip.duration ?? 0.0
        let duration = rawDur > 0.0 ? rawDur : 0.0
        let shownTime = min(max(s.scrubTarget ?? s.clip.time, 0.0), max(duration, 0.0))
        let progress: Float = duration > 0.0 ? Float(min(max(shownTime / duration, 0.0), 1.0)) : 0.0
        let travel = width - knob
        let step = duration > 0.0 ? min(max(duration / 20.0, 0.1), 5.0) : 1.0
        let toTime: (Float, Double) -> Double = { x, dur in
            Double(min(max((x - knob * 0.5) / travel, 0.0), 1.0)) * dur
        }
        let valueText = duration > 0.0
            ? String(format: "%.2f / %.2f s", shownTime, duration)
            : String(format: "%.2f s", shownTime)

        return el()
            .key("scrub")
            .role(.slider)
            .label("Playback position")
            .rangeValue(shownTime, min: 0.0, max: max(duration, 1e-6))
            .rangeStep(step)
            .a11yValue(valueText)
            .onStep { state, steps, _ in
                guard let dur = state.clip.duration, dur > 0.0 else { return }
                let next = min(max(state.clip.time + Double(steps) * step, 0.0), dur)
                state.clip.seek(to: next)
            }
            .onSetValue { state, value, _ in
                state.clip.seek(to: value)
            }
            .size(width, scrubH)
            .onPointerMoveLocal { (state: inout VideoPlayerState, p: PointerEvent, _) in
                if let strip = state.filmstrip, !strip.isEmpty {
                    let frac = min(max(p.x / width, 0.0), 0.9999)
                    let idx = min(Int(frac * Float(strip.count)), strip.count - 1)
                    state.hoverThumb = idx
                }
            }
            .onHoverChange { state, inside, _ in
                if !inside {
                    state.hoverThumb = nil
                }
            }
            .onDrag { state, d, tx in
                guard let dur = state.clip.duration, dur > 0.0 else { return }
                let target = toTime(d.local.x, dur)
                switch d.phase {
                case .down:
                    state.scrubBeforeDrag = state.clip.time
                    state.scrubTarget = target
                    state.clip.seekFast(to: target)
                case .move:
                    state.scrubTarget = target
                    state.clip.seekFast(to: target)
                    tx.instant()
                case .up:
                    state.scrubTarget = nil
                    let finalTime = d.isCancelled ? state.scrubBeforeDrag : target
                    state.clip.seek(to: finalTime)
                }
            }
            .child(
                el()
                    .key("scrub-track")
                    .size(width, trackH)
                    .absolute(x: 0, y: (scrubH - trackH) * 0.5)
                    .rounded(trackH * 0.5)
                    .bg(t.controlTrack)
                    .a11yHidden()
            )
            .child(
                el()
                    .key("scrub-fill")
                    .size(knob * 0.5 + progress * travel, trackH)
                    .absolute(x: 0, y: (scrubH - trackH) * 0.5)
                    .rounded(trackH * 0.5)
                    .bg(t.indicator)
                    .a11yHidden()
            )
            .child(
                el()
                    .key("scrub-knob")
                    .size(knob, knob)
                    .absolute(x: progress * travel, y: (scrubH - knob) * 0.5)
                    .rounded(knob * 0.5)
                    .bg(t.indicator)
                    .a11yHidden()
            )
    }

    private static func filmstripRow(
        _ s: VideoPlayerState,
        strip: Thumbnails,
        _ t: ThemeTokens
    ) -> El<VideoPlayerState> {
        let width = VideoPlayerState.width
        let filmH = VideoPlayerState.filmstripHeight
        let prevW = VideoPlayerState.previewWidth
        let prevH = VideoPlayerState.previewHeight
        let count = max(strip.count, 1)
        let tileW = width / Float(count)
        let allFailed = strip.isDone && !strip.isEmpty && strip.frames.allSatisfy { $0.error != nil }

        var stripRow: El<VideoPlayerState> = row()
            .key("filmstrip")
            .role(.group)
            .label("Video filmstrip")
            .size(width, filmH)
            .clipRounded(6)

        for (i, thumb) in strip.frames.enumerated() {
            let seekT = thumb.requestedTime
            var tile: El<VideoPlayerState> = el()
                .key("thumb-\(i)")
                .role(.button)
                .label(String(format: "Seek to %.2f s", seekT))
                .size(tileW, filmH)
                .onClick { state in
                    state.clip.seek(to: seekT)
                }
                .onHoverChange { state, inside, _ in
                    if inside {
                        state.hoverThumb = i
                    } else if state.hoverThumb == i {
                        state.hoverThumb = nil
                    }
                }
            if thumb.hasSucceeded {
                tile = tile.pixelsFit(thumb.pixels, .fill)
            } else {
                tile = tile.bg(t.controlTrack)
            }
            stripRow = stripRow.child(tile)
        }

        var boxCol: El<VideoPlayerState> = col().w(width).gap(4).child(stripRow)
        if allFailed, let err = strip.frame(0)?.error {
            boxCol = boxCol.child(text(err).font(Tok.Typography.label).color(t.textSecondary))
        }

        if let idx = s.hoverThumb, let thumb = strip.frame(idx) {
            let shownT = thumb.actualTime ?? thumb.requestedTime
            let caption: String = if let err = thumb.error {
                String(format: "%.2f s · %@", shownT, err)
            } else {
                String(format: "%.2f s", shownT)
            }
            let previewBox: El<VideoPlayerState> = if thumb.hasSucceeded {
                el()
                    .key("hover-thumb-image")
                    .size(prevW, prevH)
                    .rounded(6)
                    .pixelsFit(thumb.pixels, .fit)
            } else {
                el()
                    .key("hover-thumb-image")
                    .size(prevW, prevH)
                    .rounded(6)
                    .bg(t.controlTrack)
            }
            let centerX = (Float(idx) + 0.5) * tileW
            let cardW = prevW + 8.0
            let cardX = min(max(centerX - cardW * 0.5, 0.0), max(width - cardW, 0.0))
            boxCol = boxCol.child(
                col()
                    .key("hover-thumb-preview")
                    .role(.group)
                    .label("Thumbnail preview")
                    .absolute(x: cardX, y: -(prevH + VideoPlayerState.scrubHeight + 34.0))
                    .px(4)
                    .py(4)
                    .gap(2)
                    .itemsCenter()
                    .rounded(8)
                    .bg(t.bg)
                    .child(previewBox)
                    .child(text(caption).font(Tok.Typography.label).color(t.textSecondary))
            )
        }

        return boxCol
    }

    public static func videoPlayerView(_ s: VideoPlayerState, _ cx: inout Cx<VideoPlayerState>) -> El<VideoPlayerState> {
        let t = Tok.theme(dark: true)
        let baseLabel = statusLabel(for: s.clip.state)
        let label: String
        if s.clip.isSeeking {
            label = "\(baseLabel) · Seeking"
        } else if let dur = s.clip.duration, dur > 0.0 {
            let shown = s.scrubTarget ?? s.clip.time
            label = String(format: "%@ · %.2f / %.2f s", baseLabel, shown, dur)
        } else {
            label = baseLabel
        }

        var root: El<VideoPlayerState> = col()
            .sizeFull()
            .center()
            .gap(10)
            .bg(t.bg)

        if !s.clip.isAudio {
            let (natW, natH) = s.clip.size ?? (16, 9)
            let viewH = VideoPlayerState.width * Float(natH) / Float(max(1, natW))
            let frame: El<VideoPlayerState> = el()
                .key("video")
                .label(s.clip.isPlaying ? "Pause" : "Play")
                .w(VideoPlayerState.width)
                .h(viewH)
                .rounded(10)
                .onClick { state in
                    state.clip.toggle()
                }
            root = root.child(s.hidden ? frame.bg(t.card) : frame.video(s.clip, .fit))
            root = root.child(scrubBar(s, t))
        } else {
            // Preserve `"progress"` wrapper key alongside upstream `"scrub"` bar for audio parity tests.
            root = root.child(el().key("progress").child(scrubBar(s, t)))
        }

        if let strip = s.filmstrip {
            root = root.child(filmstripRow(s, strip: strip, t))
        }

        root = root.child(
            text(label)
                .font(Tok.Typography.body)
                .color(t.textSecondary)
                .onClick { state in
                    state.clip.toggle()
                }
        )

        if !s.clip.isAudio {
            var readout: [String] = []
            if let pts = s.clip.presentedTime {
                if let fd = s.clip.frameDuration, fd > 0.0 {
                    let index = UInt64(max(0.0, floor(pts / fd + 1e-6)))
                    readout.append(String(format: "Frame %llu · %.3f s", index, pts))
                } else {
                    readout.append(String(format: "Shown %.3f s", pts))
                }
            }
            if let fd = s.clip.frameDuration, fd > 0.0 {
                readout.append(String(format: "%.2f fps (%.1f ms)", 1.0 / fd, fd * 1000.0))
            }
            func stepBtn(_ key: String, _ title: String, _ a11y: String, _ delta: Int32) -> El<VideoPlayerState> {
                el()
                    .key(key)
                    .role(.button)
                    .label(a11y)
                    .px(8)
                    .py(4)
                    .rounded(6)
                    .bg(t.controlTrack)
                    .onClick { state in
                        state.clip.step(by: delta)
                    }
                    .child(text(title).font(Tok.Typography.label).color(t.text))
            }
            var controls: El<VideoPlayerState> = row()
                .gap(8)
                .itemsCenter()
                .child(stepBtn("step-back", "-1f", "Previous frame", -1))
                .child(stepBtn("step-forward", "+1f", "Next frame", 1))
            if !readout.isEmpty {
                controls = controls.child(
                    text(readout.joined(separator: " · "))
                        .key("frame-readout")
                        .font(Tok.Typography.label)
                        .color(t.textSecondary)
                )
            }
            root = root.child(controls)
        }

        if let uid = s.clip.outputDevice {
            root = root.child(text("Output: \(uid)").font(Tok.Typography.label).color(t.textSecondary))
        } else if s.preferredOutput != nil {
            root = root.child(text("Output: system default").font(Tok.Typography.label).color(t.textSecondary))
        }

        return root
    }

    public static func makeSpec(
        arguments: [String] = Array(CommandLine.arguments.dropFirst()),
        overrideSource: VideoSource? = nil
    ) -> AppSpec<VideoPlayerState> {
        let (_, _, preferredOutput) = parseFullOptions(arguments: arguments, overrideSource: overrideSource)
        let clip = makePlayer(arguments: arguments, overrideSource: overrideSource)
        let wakerBox = VideoWakerBox()
        return AppSpec<VideoPlayerState>(
            title: "Video player",
            size: Vec2(520, 440),
            dark: true,
            state: VideoPlayerState(clip: clip, wakerBox: wakerBox, preferredOutput: preferredOutput),
            setup: { waker in
                wakerBox.set(waker)
                clip.setWaker { waker.wake() }
            },
            poll: poll,
            onKey: onKey,
            view: videoPlayerView
        )
        .scene("playing") { state in
            state.hidden = false
            state.clip.play()
        }
        .scene("paused") { state in
            state.hidden = false
            state.clip.pause()
        }
        .scene("hidden") { state in
            state.hidden = true
            state.clip.pause()
            // The hidden preview has no mounted surface to pull its paused frame.
            if !MediaPlaybackGate.isEnabled && state.source.isFile {
                _ = state.clip.pull(clock: 0, wake: nil)
            }
        }
    }

    public static func makeApp(
        arguments: [String] = Array(CommandLine.arguments.dropFirst()),
        overrideSource: VideoSource? = nil
    ) -> App<VideoPlayerState> {
        let (_, _, preferredOutput) = parseFullOptions(arguments: arguments, overrideSource: overrideSource)
        let clip = makePlayer(arguments: arguments, overrideSource: overrideSource)
        let wakerBox = VideoWakerBox()
        return App<VideoPlayerState>(
            title: "Video player",
            size: Vec2(520, 440),
            dark: true,
            state: VideoPlayerState(clip: clip, wakerBox: wakerBox, preferredOutput: preferredOutput),
            view: videoPlayerView
        )
        .mediaKeys(true)
        .setup { waker in
            wakerBox.set(waker)
            clip.setWaker { waker.wake() }
        }
        .poll(poll)
        .onKey(onKey)
        .scene("playing") { state, _ in
            state.hidden = false
            state.clip.play()
        }
        .scene("paused") { state, _ in
            state.hidden = false
            state.clip.pause()
        }
        .scene("hidden") { state, _ in
            state.hidden = true
            state.clip.pause()
            // The hidden preview has no mounted surface to pull its paused frame.
            if !MediaPlaybackGate.isEnabled && state.source.isFile {
                _ = state.clip.pull(clock: 0, wake: nil)
            }
        }
    }

    @MainActor
    public static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        try RuneApp.run(makeApp(arguments: args), arguments: args)
    }
}
