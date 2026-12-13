#if !RuneKitCoreOnly || RuneKitChart
import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Chart label planning and measured width")
struct ChartLabelsTests {
    @Test func f32BoundaryKeepsExactlyFittingPair() {
        let plot: Float = 18.057998657226562
        let widths: [Float?] = [1.03, 1.03]
        let plan = ChartLabel.plan(bands: 2, widths: widths, plot: plot)
        #expect(plan.map(\.index) == [0, 1])
        #expect(ChartLabel.plan(bands: 2, widths: widths, plot: plot - 0.001).count == 1)
    }

    @Test func emptyOrSparseListsAndPrelayoutEstimates() {
        #expect(ChartLabel.plan(bands: 0, widths: [], plot: 200).isEmpty)
        #expect(ChartLabel.plan(bands: 5, widths: [], plot: 200).isEmpty)
        #expect(ChartLabel.plan(bands: 5, widths: [nil, nil, nil, nil, nil], plot: 200).isEmpty)
        #expect(ChartLabel.plan(bands: 1, widths: [30], plot: 20) == [.init(index: 0, alignment: .center)])
        #expect(ChartLabel.plan(bands: 5, widths: [nil, nil, 24, nil, nil], plot: 150) ==
            [.init(index: 2, alignment: .center)])
        #expect(ChartLabel.plan(bands: 2, widths: [nil, 24], plot: nil, limit: 1) ==
            [.init(index: 1, alignment: .center)])
        #expect(ChartLabel.plan(bands: 30, widths: Array(repeating: 20, count: 30), plot: .nan).count == 10)
        #expect(chartLabelStride(Int.max, Int.max) == 1)
    }

    private func checked(_ widths: [Float?], _ plot: Float, _ limit: Int? = nil) throws -> [ChartLabel] {
        let labels = ChartLabel.plan(bands: widths.count, widths: widths, plot: plot, limit: limit)
        #expect(labels.count <= (limit ?? ChartLabel.defaultLimit))
        var previous: (index: Int, end: Float)?
        for label in labels {
            let width = try #require(widths[label.index])
            let span = ChartLabel.span(label.index, bands: widths.count, width: width, plot: plot)
            #expect(label.alignment == span.alignment)
            if let previous {
                #expect(label.index > previous.index)
                #expect(span.start >= previous.end + ChartLabel.minimumGap - 0.001)
                if label.index < widths.count - 1 { #expect(span.end <= plot + 0.5) }
            }
            previous = (label.index, span.end)
        }
        return labels
    }

    @Test func endpointsAndStrideFitAllWidths() throws {
        let widths: [Float?] = Array(repeating: 30, count: 60)
        #expect(try checked(widths, 50) == [.init(index: 0, alignment: .start)])
        #expect(try checked(widths, 80) ==
            [.init(index: 0, alignment: .start), .init(index: 59, alignment: .end)])
        let narrow = try checked(widths, 230)
        let medium = try checked(widths, 400)
        let wide = try checked(widths, 1000)
        #expect(narrow.count >= 3 && narrow.count < medium.count)
        #expect(medium.count < wide.count && wide.count == ChartLabel.defaultLimit)
        #expect(narrow.first?.index == 0 && narrow.last?.index == 59)
        for w in stride(from: 10, through: 1200, by: 13) {
            #expect(try !checked(widths, Float(w)).isEmpty)
        }
    }

    @Test func explicitCapAndUnevenWidths() throws {
        let widths: [Float?] = Array(repeating: 30, count: 60)
        #expect(try checked(widths, 1000, 0).isEmpty)
        #expect(try checked(widths, 1000, 1).count == 1)
        #expect(try checked(widths, 1000, 2).map(\.index) == [0, 59])
        #expect(try checked(widths, 1000, 4).count == 4)
        #expect(try checked(widths, 1400, 20).count > ChartLabel.defaultLimit)
        #expect(try checked(widths, 200, 20).count < ChartLabel.defaultLimit)
        #expect(try checked([20, 150, 20, 20, 20], 200).map(\.index) == [0, 2, 4])
        #expect(try !checked(Array(repeating: 30, count: 2000), 240, 2000).isEmpty)
    }

    @Test func widthCacheRejectsInvalidMeasurementsAndJitter() {
        var cache = ChartPlotWidths()
        for width: Float in [.nan, .infinity, 0, -10] {
            let changed = cache.update("cpu", width: width)
            #expect(!changed && cache.width(for: "cpu") == nil)
        }
        let inserted = cache.update("cpu", width: 200)
        let jitter = cache.update("cpu", width: 200.4)
        #expect(inserted && !jitter && cache.width(for: "cpu") == 200)
        let resized = cache.update("cpu", width: 200.8)
        #expect(resized && cache.width(for: "cpu") == 200.8)
        for n in 0..<512 { _ = cache.update("other\(n)", width: 40) }
        #expect(cache.width(for: "cpu") == nil)
        #expect(cache.width(for: "other511") == 40)
    }

    private struct Model {
        var width: Float = 230
        var count: Int = 60
        var limit: Int?
        var hovered: Int? = 7
        var rtl = false
    }

    private func runtime(_ model: Model = Model()) -> Runtime<Model> {
        Runtime(state: model, viewport: Vec2(1200, 400)) { state, _ in
            let format = state.rtl ? "س %02d" : "12:%02d"
            let labels = (0..<state.count).map { String(format: format, $0) }
            let series = (0..<state.count).map { Float($0 % 10) * 10 }
            var chart = LineChart<Model>("cpu").label("CPU").labels(labels)
                .series("CPU", series).hovered(state.hovered)
            if let limit = state.limit { chart = chart.maxXLabels(limit) }
            return col().itemsStart().child(col().dir(state.rtl ? .rtl : .ltr).w(state.width)
                .child(chart.build(Kit.neutral(dark: true))))
        }
    }

    private func rendered(_ runtime: Runtime<Model>) throws -> [Int] {
        _ = runtime.frame(at: 0)
        runtime.settleAll()
        _ = runtime.frame(at: 1.0 / 60)
        _ = runtime.frame(at: 2.0 / 60)
        let nodes = runtime.elements().filter { !$0.exiting }
        let plot = try #require(nodes.first { $0.key == "cpu-plot" }).rect
        if runtime.state.width == 230 { #expect(plot[2] > 150 && plot[2] <= 230) }
        let labels = nodes.filter { $0.key?.hasPrefix("cpu-x-") == true }.sorted { $0.rect[0] < $1.rect[0] }
        var ids = [Int]()
        var end: Float?
        for node in labels {
            let rect = node.rect
            let key = try #require(node.key)
            ids.append(try #require(Int(key.dropFirst(6))))
            #expect(rect[2] > 0)
            if labels.count > 1 {
                #expect(rect[0] >= plot[0] - 1)
                #expect(rect[0] + rect[2] <= plot[0] + plot[2] + 1)
            }
            if let end { #expect(rect[0] >= end + ChartLabel.minimumGap - 1) }
            end = rect[0] + rect[2]
        }
        return ids
    }

    @Test func fittedLabelsLeaveReadoutAndEveryAccessibleBandIntact() throws {
        let rt = runtime()
        let narrow = try rendered(rt)
        #expect(!narrow.isEmpty && narrow.count < ChartLabel.defaultLimit)
        #expect(!narrow.contains(7))
        func assertReadout() {
            let tree = rt.accessibilityJSON(pretty: false)
            #expect(tree.contains("\"12:07\""))
            #expect(tree.contains("\"12:07: CPU 70\""))
            #expect(tree.contains("\"12:59: CPU 90\""))
            #expect(rt.elements().filter { $0.key?.hasPrefix("cpu-band-") == true && !$0.exiting }.count == 60)
        }
        assertReadout()
        rt.update { state, _ in state.width = 480 }
        let medium = try rendered(rt)
        #expect(medium.count > narrow.count)
        rt.update { state, _ in state.width = 1000 }
        #expect(try rendered(rt).count == ChartLabel.defaultLimit)
        rt.update { state, _ in state.limit = 0 }
        #expect(try rendered(rt).isEmpty)
        #expect(rt.elements().allSatisfy { $0.key != "x-axis" || $0.exiting })
        assertReadout()
        rt.update { state, _ in state.limit = 4 }
        #expect(try rendered(rt).count == 4)
        rt.update { state, _ in state.width = 230; state.limit = 20 }
        #expect(try rendered(rt).count < ChartLabel.defaultLimit)
    }

    @Test func physicalRTLLabelsDoNotOverlap() throws {
        let rt = runtime(Model(hovered: nil, rtl: true))
        let labels = try rendered(rt)
        #expect(labels.count >= 2 && labels.count < ChartLabel.defaultLimit)
        #expect(labels == labels.sorted(by: >))
    }

    @Test func singleAndEmptyCharts() throws {
        let rt = runtime(Model(width: 120, count: 1, hovered: nil))
        #expect(try rendered(rt) == [0])
        rt.update { state, _ in state.count = 0 }
        #expect(try rendered(rt).isEmpty)
    }
}
#endif
