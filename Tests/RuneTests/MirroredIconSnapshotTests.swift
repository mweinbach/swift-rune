import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Snapshot and GPU icon orientation")
struct MirroredIconSnapshotTests {
    @Test(arguments: [false, true], [false, true])
    func rotationOrderAgrees(rtl: Bool, mirror: Bool) throws {
        let shape = SVGIcon(viewBox: 24, paths: ["M4 12 H18 M13 6 L19 12 L13 18"], strokeWidth: 2)
        for angle: Float in [0, .pi / 4] {
            let rt = Runtime(state: 0, viewport: Vec2(200, 140), pixelScale: 2) { _, _ -> El<Int> in
                col().size(200, 140).dir(rtl ? .rtl : .ltr).child(
                    icon(shape, size: 16).key("arrow").mirrorInRtl(mirror).iconRotation(angle)
                )
            }
            let snapshot = rt.frameSnapshot(at: 0).snapshot
            let arrow = try #require(rt.flatNodes.first { $0.key == "arrow" })
            let gpuTurn = rt.scene.get(arrow.nodeId, Props.ICON_TURN) ?? arrow.el.iconRotation
            let reflected = rtl && mirror
            #expect(arrow.mirroredInRtl == reflected)
            #expect(gpuTurn == (reflected ? -angle : angle))
            var stack: [[Float]?] = []
            var checked = false
            for command in snapshot.commands {
                switch command {
                case .pushTransform(let transform): stack.append(transform)
                case .pushOpacityGroup, .pushClip: stack.append(nil)
                case .pop: _ = stack.popLast()
                case .icon(let icon):
                    let transform = stack.compactMap { $0 }.last
                    #expect((transform != nil) == reflected)
                    #expect(icon.rotation == angle)
                    if angle == 0 { #expect(icon.rotation.sign == .plus) }
                    // Compare the direction of the unit vector at the tip.
                    let before: Float = reflected ? -1 : 1
                    let gpu = SIMD2(cos(gpuTurn), sin(gpuTurn)) * before
                    let after = transform?.first ?? 1
                    let projected = SIMD2(cos(icon.rotation) * after, sin(icon.rotation))
                    #expect(abs(gpu.x - projected.x) < 0.00001)
                    #expect(abs(gpu.y - projected.y) < 0.00001)
                    checked = true
                default: break
                }
            }
            #expect(checked)
        }
    }
}
