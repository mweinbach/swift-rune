import Foundation
import Rune
import RuneKit

public struct VideoTilesState: Sendable {
    fileprivate final class Lifetime: Sendable {}
    fileprivate let lifetime = Lifetime()

    public static let tileWidth: UInt32 = 640
    public static let tileHeight: UInt32 = 360

    public var tiles: [NativeSurface]
    public var frameTick: UInt64 = 0

    /// Swift's responsive demo offsets the phase of each synthetic tile.
    /// The upstream grid presents the same video frame on four surfaces.
    public var responsive: Bool

    public init(tileCount: Int = 4, initialTick: UInt64 = 0, responsive: Bool = false) {
        self.tiles = (0..<tileCount).map { _ in NativeSurface() }
        self.frameTick = initialTick
        self.responsive = responsive
        pushFrames(tick: initialTick)
    }

    public func pushFrames(tick: UInt64) {
        Self.pushFrames(to: tiles, tick: tick, responsive: responsive)
    }

    fileprivate static func pushFrames(to tiles: [NativeSurface], tick: UInt64, responsive: Bool) {
        let bytes = ByteFrame.synthetic(width: Self.tileWidth, height: Self.tileHeight, index: tick)
        for (i, tile) in tiles.enumerated() {
            let frame = responsive && i != 0
                ? ByteFrame.synthetic(width: Self.tileWidth, height: Self.tileHeight, index: tick &+ UInt64(i))
                : bytes
            let frameId = responsive ? tick &+ 1 : tick
            #if os(macOS)
            if let pb = try? CoreVideoPixelBuffer.fromBytes(frame) {
                try? tile.push(pb, frameId: frameId)
                continue
            }
            #endif
            try? tile.pushBytes(frame, frameId: frameId)
        }
    }
}

@main
public enum RuneVideoTilesApp {
    public static func videoTilesView(_ s: VideoTilesState, _ cx: inout Cx<VideoTilesState>) -> El<VideoTilesState> {
        if !s.responsive {
            var grid: El<VideoTilesState> = col().key("tiles").gap(8).p(8)
            for y in 0..<2 {
                var strip: El<VideoTilesState> = row().gap(8)
                for x in 0..<2 where s.tiles.indices.contains(y * 2 + x) {
                    strip = strip.child(el().key("tile-\(x)-\(y)").size(320, 180).rounded(8)
                        .nativeSurface(s.tiles[y * 2 + x], .fit))
                }
                grid = grid.child(strip)
            }
            return grid
        }

        let t = Tok.theme(dark: true)

        func tileEl(_ idx: Int) -> El<VideoTilesState> {
            let surfaceEl: El<VideoTilesState> = el().nativeSurface(s.tiles[idx], .fit).sizeFull()
            return el()
                .key("tile-\(idx)")
                .grow(1)
                .hFull()
                .rounded(8)
                .clip(true)
                .bg(t.card)
                .child(surfaceEl)
        }

        let topRow: El<VideoTilesState> = row()
            .grow(1)
            .gap(8)
            .child(tileEl(0))
            .child(tileEl(1))
        let bottomRow: El<VideoTilesState> = row()
            .grow(1)
            .gap(8)
            .child(tileEl(2))
            .child(tileEl(3))

        return col()
            .sizeFull()
            .p(8)
            .gap(8)
            .bg(t.bg)
            .child(topRow)
            .child(bottomRow)
    }

    public static func makeSpec(
        arguments: [String] = Array(CommandLine.arguments.dropFirst())
    ) -> AppSpec<VideoTilesState> {
        let parsed = ToolingArgs.parse(arguments)
        let responsive = ["responsive", "initial", "frame-30"].contains(parsed.sceneName ?? "")
        let state = VideoTilesState(responsive: responsive)
        let isHeadless = parsed.isHeadlessRequested || arguments.contains("--headless")

        return AppSpec<VideoTilesState>(
            title: responsive ? "Video tiles (2x2 NativeSurface)" : "Video tiles",
            size: responsive ? Vec2(820, 500) : Vec2(664, 384),
            dark: true,
            state: state,
            setup: { waker in
                for tile in state.tiles {
                    tile.setWaker { waker.wake() }
                }
                guard !isHeadless else { return }
                #if !os(WASI)
                // Keep the surfaces alive for each write without retaining the app state.
                let producer = Thread { [weak lifetime = state.lifetime, tiles = state.tiles, responsive = state.responsive] in
                    var tick: UInt64 = 1
                    while lifetime != nil && !Thread.current.isCancelled {
                        VideoTilesState.pushFrames(to: tiles, tick: tick, responsive: responsive)
                        Thread.sleep(forTimeInterval: responsive ? 1.0 / 60.0 : 0.016)
                        tick &+= 1
                    }
                }
                producer.name = "video-tiles-producer"
                producer.start()
                #endif
            },
            view: videoTilesView
        )
        .scene("responsive") { s in s.responsive = true }
        .scene("initial") { s in
            s.responsive = true
            s.frameTick = 0
            s.pushFrames(tick: 0)
        }
        .scene("frame-30") { s in
            s.responsive = true
            s.frameTick = 30
            s.pushFrames(tick: 30)
        }
    }

    @MainActor
    public static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let (_, extra) = ToolingProcessArgs.parseSplit(args)
        if extra.contains("--bench-native") {
            _ = try VideoTilesBench.runNativeBench()
            return
        }
        try RuneApp.run(makeSpec(arguments: args), arguments: args)
    }
}
