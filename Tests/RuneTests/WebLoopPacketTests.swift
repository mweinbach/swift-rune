import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Browser loop packets")
struct WebLoopPacketTests {
    private func frame() -> RenderFrame {
        let items = (0..<8).map { x in
            RenderInstance(rect: [Float(x * 20), 10, 12, 14], fill: [0.9, 0, 0, 1], params: [0, KIND_RECT, 0, 1])
        }
        var frame = RenderFrame(width: 240, height: 100, instances: items)
        frame.instanceStream = InstanceStream(paint: 1, generation: UploadSerial.next(), scaleBits: Float(1).bitPattern,
                                              viewportBits: .zero, textEmitKey: 0, glyphResets: 1)
        frame.imagePageRevisions = [7, 2]
        frame.glyphPageRevisions = [3, 4]
        return frame
    }

    private func packet(_ scene: RenderFrame, _ base: WebLoopPacket.Base?, serial: UInt64 = 2,
                        extended: Bool = true) -> WebLoopPacket? {
        WebLoopPacket(scene: scene, previous: base, next: .init(scene: scene, serial: serial),
                      paint: CyclePaint(), simple: false, extended: extended)
    }

    @Test func sparseWirePreservesEveryLaneAndClearColor() throws {
        var scene = frame()
        let base = try #require(WebLoopPacket.Base(scene: scene, serial: 2))
        var stream = try #require(scene.instanceStream)
        scene.clearColor = [0.25, 0.5, 0, 1]
        scene.instances[1].rect.x += 15
        scene.instances[6].fill.z = Float(bitPattern: 0x80000000)
        stream.recordPatch([1, 6])
        scene.instanceStream = stream
        let update = try #require(packet(scene, base))
        #expect(update.byteCount == 40 + 132 * 2)
        var words = [UInt32](repeating: 0, count: update.byteCount / 4)
        words.withUnsafeMutableBytes { update.write(scene: scene, paint: CyclePaint(), to: $0.baseAddress!) }
        #expect(Array(words.prefix(6)) == [0x32435352, 240, 100, 2, 8, 2])
        #expect(Array(words[6..<10]) == [Float(0.25).bitPattern, Float(0.5).bitPattern, 0, Float(1).bitPattern])
        for (i, index) in [1, 6].enumerated() {
            let offset = 10 + i * 33
            #expect(words[offset] == UInt32(index))
            let expected = withUnsafeBytes(of: scene.instances[index]) { Array($0.bindMemory(to: UInt32.self)) }
            #expect(Array(words[(offset + 1)..<(offset + 33)]) == expected)
        }
        var marked = [UInt8](repeating: 0, count: 65)
        marked.withUnsafeMutableBytes {
            WebCyclePacket.markFullPaint($0.baseAddress!, byteCount: 61, serial: 0x01020304, opacityOnly: false)
        }
        #expect(marked[12] == 64 && marked[13] == 64)
        #expect(Array(marked.suffix(4)) == [4, 3, 2, 1])
    }

    @Test func staleDenseOrUnsafePatchesNeedAnOrdinaryFrame() throws {
        let first = frame()
        let base = try #require(WebLoopPacket.Base(scene: first, serial: 2))
        var next = first
        next.instanceStream?.recordPatch([1, 3])
        #expect(packet(next, base) != nil)
        #expect(packet(next, nil) == nil)
        #expect(packet(next, base, extended: false) == nil)
        #expect(packet(next, base, serial: 9) == nil)
        for slots: [UInt32] in [[2, 2], [3, 1], [8], [.max], Array(0..<8)] {
            var invalid = first
            invalid.instanceStream?.recordPatch(slots)
            #expect(packet(invalid, base) == nil)
        }
        for edit: (inout RenderFrame) -> Void in [
            { $0.imageRevision &+= 1 }, { $0.glyphGeneration &+= 1 },
            { $0.glyphPageRevisions[1] &+= 1 }, { $0.imagePageRevisions[1] &+= 1 },
            { $0.srgbBlend.toggle() }, { $0.fadeStops = [1, 0] },
            { $0.instanceStream?.recordPatch([2]) }
        ] {
            var invalid = next
            edit(&invalid)
            #expect(packet(invalid, base) == nil)
        }
        var resized = base
        resized.width += 1
        #expect(packet(next, resized) == nil)
        var clearOnly = first
        clearOnly.clearColor = [0.2, 0.2, 0.2, 1]
        clearOnly.instanceStream?.recordPatch([])
        #expect(packet(clearOnly, base)?.byteCount == 40)
    }

    @Test func browserNegotiatesMovingSlotsAndKeepsLegacyOpacityPackets() throws {
        enum Motion { case pulse, liveOpacity, slide }
        for motion in [Motion.pulse, .liveOpacity, .slide] {
            let alpha = Tween<Float>.linear(from: 0.2, to: 0.85, duration: 1)
            let curve = LoopSpec.slide(period: 2, from: Vec2(-0.5, 0), to: Vec2(1.5, 0)).easing(.linear)
            let spec = AppSpec(size: Vec2(150, 80), state: ()) { _, _ in
                var strip: El<Void> = el().key("strip").absolute(x: 10, y: 4).size(40, 16).bg(.white)
                switch motion {
                case .pulse:
                    let pulse = Cycle(period: 1, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], fps: Cycle.displayRate)
                    strip = strip.a11yHidden().looping(.cycle(pulse))
                case .liveOpacity: strip = strip.liveOpacity(alpha.binding)
                case .slide: strip = strip.looping(curve)
                }
                return el().sizeFull().child(el().absolute(x: 15, y: 12).size(100, 24).bg(.black).clipSoft(0).child(strip))
            }
            let host = WebAppHost(spec: spec)
            let browser = WebBrowserSession(host)
            let first = try host.renderGPUFrame(at: 0, allowCycle: true)
            let paint = try #require(browser.cycles(extended: true).paint)
            let base = try #require(WebLoopPacket.Base(scene: first, serial: paint.serial))
            let next = try host.renderGPUFrame(at: 1.0 / 60, allowCycle: true)
            let info = browser.cycles(extended: true)
            #expect(info.sampled)
            #expect((browser.cycles().paint != nil) == (motion == .pulse))
            let current = try #require(info.paint)
            let update = try #require(WebLoopPacket(scene: next, previous: base, next: .init(scene: next, serial: current.serial),
                                                    paint: current, simple: info.simple, extended: true))
            #expect(update.opacityOnly == (motion == .pulse))
            #expect(!update.indices.isEmpty)
        }
    }
}
