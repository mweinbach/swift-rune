// SPDX-License-Identifier: MIT
import Testing
@testable import Rune

@Suite struct WaylandOutputTests {
    private let fallback = WaylandOutput.ResolvedOutput(
        position: (100, 200), size: (1280, 720), scale: 1.25
    )

    @Test func transformedFractionalDisplaysUseLogicalOriginsAndContinuousBounds() {
        let transforms: [WaylandOutput.Transform] = [
            .normal, .rotate90, .rotate180, .rotate270, .flipped,
            .flipped90, .flipped180, .flipped270,
        ]
        for transform in transforms {
            for divisor: Int32 in [1, 2, 3, 4, 5, 6] {
                let rotated = transform.swapsAxes
                let raw = WaylandOutput.RawOutput(
                    mode: (1920 * divisor, 1080 * divisor), transform: transform,
                    geometryPosition: (0, 0), integerScale: 2,
                    logicalPosition: (-1536, 100),
                    logicalSize: rotated ? (864, 1536) : (1536, 864)
                )
                let result = WaylandOutput.resolve(raw: raw, fallback: fallback)
                #expect(result.position.0 == -1536)
                #expect(result.position.1 == 100)
                #expect(result.scale == Double(divisor) * 1.25)
                #expect(Double(result.size.0) / result.scale == (rotated ? 864 : 1536))
                #expect(Double(result.size.1) / result.scale == (rotated ? 1536 : 864))
                if !rotated {
                    #expect(Double(result.position.0) + Double(result.size.0) / result.scale == 0)
                }
            }
        }
    }

    @Test func physicalLayoutAndPartialSnapshotsPreserveValidFallbacks() {
        #expect(WaylandOutput.resolve(raw: nil, fallback: fallback) == fallback)
        var raw = WaylandOutput.RawOutput(mode: (2560, 1440), transform: .rotate270,
                                         integerScale: 2, logicalSize: (1440, 2560))
        let physical = WaylandOutput.resolve(raw: raw, fallback: fallback)
        #expect(physical.size.0 == 1440)
        #expect(physical.size.1 == 2560)
        #expect(physical.scale == 2)
        raw.mode = (-1, 0)
        raw.integerScale = -1
        raw.logicalSize = (0, 700)
        #expect(WaylandOutput.resolve(raw: raw, fallback: fallback) == fallback)
        var invalid = fallback
        invalid.scale = .infinity
        #expect(WaylandOutput.resolve(raw: raw, fallback: invalid).scale == 1)
    }

    @Test func logicalAndPhysicalMetadataPublishOnlyAtDoneBoundaries() throws {
        var outputs = WaylandOutput.OutputTracker(hasXdgManager: true)
        outputs.addOutput(name: 7, version: 4)
        outputs.onGeometry(name: 7, pos: (0, 0), transform: .normal)
        outputs.onMode(name: 7, width: 2560, height: 1440)
        outputs.onScale(name: 7, factor: 2)
        outputs.onXdgPosition(name: 7, pos: (1920, 0))
        outputs.onXdgSize(name: 7, size: (1707, 960))
        #expect(outputs.committed(name: 7) == nil)
        outputs.onWlDone(name: 7)
        let initial = try #require(outputs.committed(name: 7))
        #expect(initial.logicalSize?.0 == 1707)
        outputs.onGeometry(name: 7, pos: (0, 0), transform: .rotate90)
        outputs.onXdgPosition(name: 7, pos: (1920, 100))
        outputs.onXdgSize(name: 7, size: (960, 1707))
        #expect(outputs.committed(name: 7) == initial)
        outputs.onWlDone(name: 7)
        #expect(outputs.committed(name: 7)?.transform == .rotate90)
        #expect(outputs.committed(name: 7)?.logicalPosition?.1 == 100)
        outputs.onXdgPosition(name: 7, pos: (0, 0))
        outputs.onXdgDone(name: 7)
        #expect(outputs.committed(name: 7)?.logicalPosition?.0 == 0)
        let removed = outputs.removeOutput(name: 7)
        #expect(removed)
        #expect(outputs.committed(name: 7) == nil)
    }

    @Test func missingLateAndRemovedOutputManagersAllCommit() {
        for step in 0...2 {
            var outputs = WaylandOutput.OutputTracker(hasXdgManager: step != 0)
            outputs.addOutput(name: 3, version: 4)
            outputs.onMode(name: 3, width: 1920, height: 1080)
            #expect(outputs.committed(name: 3) == nil)
            outputs.onWlDone(name: 3)
            if step != 0 { #expect(outputs.committed(name: 3) == nil) }
            if step == 1 { outputs.finishInitialRoundtrip() }
            if step == 2 { outputs.setHasXdgManager(false) }
            #expect(outputs.committed(name: 3)?.mode?.0 == 1920)
        }
    }
}
