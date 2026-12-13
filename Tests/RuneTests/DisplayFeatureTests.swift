import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Foldable window display features")
struct DisplayFeatureTests {
    @Test func constructorsAndPredicatesUseWindowPoints() {
        let crease = DisplayFeature.fromEdges(
            left: 410, top: 20, right: 410, bottom: 680, kind: .fold, state: .halfOpened)
        #expect(crease == .fold([410, 20, 0, 660], orientation: .vertical, state: .halfOpened))
        #expect(crease.isBook && crease.isHalfOpened && crease.isVertical)
        #expect(crease.isSeparating && !crease.isOccluding)
        #expect(crease.right == 410 && crease.bottom == 680)
        let hinge = DisplayFeature.fromEdges(
            left: 0, top: 325, right: 720, bottom: 349, kind: .hinge, state: .flat)
        #expect(hinge.isHorizontal && hinge.isFlat && !hinge.isTabletop)
        #expect(hinge.isOccluding && hinge.isSeparating)
        let changed = hinge.withOcclusion(.none).withSeparating(false)
        #expect(!changed.isOccluding && !changed.isSeparating)
        #expect(hinge.isOccluding && hinge.isSeparating)
        #expect(DisplayFeature.fold([0, 50, 800, 0], orientation: .horizontal, state: .halfOpened).isTabletop)
        #expect(!DisplayFeature.fold([10, 0, 0, 12], orientation: .vertical, state: .flat).isSeparating)
    }

    @Test func sanitizesBoundsAndPreservesHostOcclusion() {
        var raw = DisplayFeature.hinge([0, 0, 30, 450], orientation: .vertical, state: .flat)
        raw.bounds = [-0.0, -.infinity, -1, .nan]
        let clean = raw.sanitized()
        #expect(clean.bounds == .zero)
        #expect(clean.bounds.x.bitPattern == 0)
        #expect(clean.isOccluding)
        #expect(DisplayFeature.fromEdges(
            left: -20, top: -40, right: 10, bottom: 30, kind: .hinge, state: .flat
        ).bounds == [0, 0, 10, 30])
    }

    @Test func previewSkipsMalformedEntriesIndependently() {
        let entries = [
            " fold , vertical , half-opened , 400 , 0 , 0 , 800 ",
            "HINGE,h,FLAT,0,360.5,720,24",
            "bad,vertical,flat,0,0,0,0", "fold,diagonal,flat,0,0,0,0", "fold,v,closed,0,0,0,0",
            "fold,v,flat,-1,0,0,800", "fold,v,flat,NaN,0,0,800", "fold,v,flat,0,0,0,inf",
            "fold,v,flat,0,0,0", "fold,v,flat,0,0,0,800,extra", "", "fold,H,half_opened,0,-0.0,600,0"
        ]
        let features = DisplayFeature.parseEnv(entries.joined(separator: ";"))
        #expect(features == [
            .fold([400, 0, 0, 800], orientation: .vertical, state: .halfOpened),
            .hinge([0, 360.5, 720, 24], orientation: .horizontal, state: .flat),
            .fold([0, 0, 600, 0], orientation: .horizontal, state: .halfOpened)
        ])
        #expect(features.last?.bounds.y.bitPattern == 0)
        #expect(DisplayFeature.parseEnv(" ; ; ").isEmpty)
        #expect(DisplayFeature.parseEnv("fold,v,halfopened,10,0,0,900").first?.isBook == true)
    }

    @Test func hostChangesRefreshMemoLayoutAndClearThePreview() throws {
        var renders = 0
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(800, 600), pixelScale: 1) { _, cx in
            let feature = cx.displayFeatures().first
            let child: El<Int> = memo("pane", deps: 0) {
                renders += 1
                let origin = feature.map { $0.isVertical ? Vec2($0.right, 0) : Vec2(0, $0.bottom) } ?? .zero
                return el().absolute(x: origin.x, y: origin.y).size(80, 40).frameMotion(.instant)
            }
            return col().sizeFull().child(child)
        }
        #expect(runtime.displayFeatures() == DisplayFeature.preview)
        runtime.setDisplayFeatures([])
        _ = runtime.frame(at: 0)
        #expect(runtime.find("pane") == Vec2(40, 20))
        let hinge = DisplayFeature.hinge([390, 0, 20, 600], orientation: .vertical, state: .flat)
        #expect(runtime.setDisplayFeatures([hinge]))
        _ = runtime.frame(at: 0.1)
        #expect(runtime.find("pane") == Vec2(450, 20))
        let count = runtime.viewCommitCount
        let builds = renders
        var duplicate = hinge
        duplicate.bounds.y = -.infinity
        #expect(!runtime.setDisplayFeatures([duplicate]))
        _ = runtime.frame(at: 0.2)
        #expect(runtime.viewCommitCount == count)
        #expect(renders == builds)
        #expect(runtime.setDisplayFeatures([.fold([0, 300, 800, 0], orientation: .horizontal, state: .halfOpened)]))
        _ = runtime.frame(at: 0.3)
        #expect(runtime.find("pane") == Vec2(40, 320))
        #expect(runtime.setDisplayFeatures([]))
        _ = runtime.frame(at: 0.4)
        #expect(runtime.displayFeatures().isEmpty)
        #expect(runtime.find("pane") == Vec2(40, 20))
        #expect(renders >= 4)
    }
}
