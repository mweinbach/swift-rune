import Foundation
import Rune

#if os(WASI) && RUNE_BROWSER_TEXT
// Only this example imports the proof callbacks. Keep its counters out of
// the normal renderer and use the actual submission's byte counts.
@_extern(wasm, module: "rune_text", name: "pose_proof_frame")
private func reportPoseFrame(_ draws: UInt32, _ views: UInt32, _ wheelFrames: UInt64, _ poseFrames: UInt64,
                             _ writes: UInt64, _ bytes: UInt64, _ rejected: UInt64,
                             _ rejections: UnsafePointer<UInt64>?, _ count: Int, _ gpu: Int32)
@_extern(wasm, module: "rune_text", name: "pose_proof_encoded")
private func reportPoseEncoded(_ seq: UInt64, _ updateMs: Double, _ encodeMs: Double)
#endif

extension WebHelloProofs {
    private static func poseCard(_ index: Int, dark: Bool) -> El<Bool> {
        let theme = Tok.theme(dark: dark)
        let accent = Color(r: 0.18 + Float(index * 7 % 10) * 0.05,
                           g: 0.24 + Float(index * 3 % 8) * 0.05,
                           b: 0.42 + Float(index * 5 % 6) * 0.05)
        let digits = String("00\(index)".suffix(3))
        return row().key("card-\(index)").wFull().h(44).px(12).gap(10).centerY().rounded(8).bg(theme.card)
            .child(el().size(18, 18).rounded(4).bg(accent))
            .child(text("Row \(digits) — retained pose scroll proof item").font(Tok.Typography.body)
                .color(theme.text).grow())
            .child(el().px(8).py(3).rounded(4).bg(accent)
                .child(text("#\(digits)").font(Tok.Typography.label).color(.white)))
    }

    static func makePoseProofApp(retained: Bool, gpuFirst: Bool, arguments: [String] = []) -> App<Bool> {
        #if os(WASI) && RUNE_BROWSER_TEXT
        var views: UInt32 = 0, draws: UInt32 = 0
        #endif
        var app = App(title: "Pose Proof", size: Vec2(480, 640), state: retained) { retained, cx in
            #if os(WASI) && RUNE_BROWSER_TEXT
            views &+= 1
            #endif
            let dark = cx.systemDark
            let theme = Tok.theme(dark: dark)
            let rows = (0..<120).map { poseCard($0, dark: dark) }
            let list = col().wFull().py(12).px(12).gap(6).children(rows)
            var scroller = col().key("pose-scroll").wFull().grow().shrink().scroll().child(list)
            if retained {
                let height: Float = 120 * 44 + 119 * 6 + 24
                let spec = RetainedLayerSpec(id: 1).withScroll(.vertical(.vertical(0, height), initialY: 0))
                scroller = scroller.retainedLayer(spec)
            }
            let header: El<Bool> = row().key("pose-header").wFull().h(48).px(16).centerY().bg(theme.card)
                .child(text("Pose Proof Header").font(Tok.Typography.title).color(theme.text))
            let footer: El<Bool> = row().key("pose-footer").wFull().h(40).px(16).centerY().bg(theme.card)
                .child(text("Pose Proof Footer").font(Tok.Typography.label).color(theme.textSecondary))
            return col().sizeFull().bg(theme.bg).children([header, scroller, footer])
        }.args(arguments)
        if gpuFirst { app = app.cpuFirst(.off) }
        #if os(WASI) && RUNE_BROWSER_TEXT
        app = app.onFrameEncoded { frame in
            reportPoseEncoded(frame.seq, frame.updateMs, frame.encodeMs)
        }.onFrameDrawn { runtime in
            draws &+= 1
            let t = runtime.presentPoseTelemetry()
            t.rejections.withUnsafeBufferPointer { counts in
                reportPoseFrame(draws, views, t.wheelFramesTotal, t.poseOnlyFrames, t.poseOnly16bWrites,
                                t.poseOnlyBytesWritten, t.rejectedTotal, counts.baseAddress, counts.count,
                                runtime.rendererKind() == .gpu ? 1 : 0)
            }
        }
        #endif
        return app
    }
}
