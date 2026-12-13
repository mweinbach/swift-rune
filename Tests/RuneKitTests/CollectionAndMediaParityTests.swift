import Foundation
import Rune
import Testing
@testable import RuneKit

@Suite("Collection and media behavior")
struct CollectionAndMediaParityTests {
    @Test func structuredNotesPreserveWhitespaceAndParseGroupedCounts() {
        let source = "\n\n  lead  \n\n> [!warning]   disk  \n>   indented\n>\n> 注\n\n" +
            "~~~size\nswift +10,202 −100 · txt +15 -2 · md +x -n/a · 4 files\n~~~\n\n  end  \n\n"
        let size = NoteSizeBar(parts: [("swift", 10_202, 100), ("txt", 15, 2), ("md", 0, 0)], files: "4 files")
        let expected: [NotePiece] = [
            .markdown("  lead  "), .callout(label: "warning", body: "disk\n  indented\n\n注"),
            .size(size), .markdown("  end  ")
        ]
        #expect(NoteParser.parse(source) == expected)
        #expect(NoteParser.parse(source.replacingOccurrences(of: "\n", with: "\r\n")) == expected)
        #expect(NoteParser.parse(" \n \n> [!note] x \n\t\n") == [.callout(label: nil, body: "x")])
    }

    #if !RuneKitCoreOnly || RuneKitWheelPicker
    @Test func wheelEndScansBackwardsAndStopsAtFirstEnabledItem() {
        var visited: [Int] = []
        let last = edgeEnabledIndex(last: true, len: 10_000) {
            visited.append($0)
            return $0 >= 9998
        }
        #expect(last == 9997)
        #expect(visited == [9999, 9998, 9997])
        #expect(stepEnabledIndex(nil, delta: -1, len: 10_000, looping: false) { $0 >= 9998 } == last)
    }
    #endif

    #if !RuneKitCoreOnly || RuneKitNodeGraph
    @Test func connectionValidationHonorsEndpointOrderAndNormalizedLimits() {
        let source = GraphNode("source", "Source", .zero).port(.output("o", "Out").maxConnections(1))
        let target = GraphNode("target", "Target", Vec2(100, 100)).port(.input("i", "In").maxConnections(1))
        let output = PortEndpoint("source", "o")
        let input = PortEndpoint("target", "i")
        let missing = PortEndpoint("source", "missing")
        let edge = GraphEdge("a", from: output, to: input)
        let nodes = [source, target]
        let rules = ConnectionRules(allowParallelEdges: true)
        let failed = validateConnection(nodes: nodes, edges: [], missing, .init("absent", "x"))
        #expect(failed == .failure(.missingPort(missing)))
        #expect(validateConnection(nodes: nodes, edges: [edge], input, output) == .failure(.duplicateEdge))
        let full = validateConnection(nodes: nodes, edges: [edge], input, output, rules: rules)
        #expect(full == .failure(.portFull(endpoint: output, limit: 1)))
        #expect(!hasCycle(nodes, [edge]))
        #expect(wouldCreateCycle([edge], from: target.id, to: source.id))
    }
    #endif

    #if !RuneKitCoreOnly || RuneKitMediaViewer
    @Test func freehandPressurePreservesEmptySingleAndVariableSamples() {
        func paint(_ pressures: [Float]) -> [Float] {
            var viewer = MediaViewerState()
            let points = pressures.enumerated().map {
                NormPoint(Float($0.offset + 1) * 0.1, 0.5, pressure: $0.element)
            }
            let stroke = AnnotationStroke(id: 1, frame: 0, kind: .freehand(points), color: .white, strokeWidth: 0.1)
            viewer.addAnnotation(stroke)
            viewer.prepareBuild(.neutral(dark: true), viewport: Vec2(640, 360))
            return viewer.surfaces.primary.get().ops.compactMap {
                switch $0 {
                case .stroke(_, _, let width, _, _), .segment(_, _, let width, _, _): width
                default: nil
                }
            }
        }
        #expect(paint([]).isEmpty)
        let single = paint([0.5])
        #expect(single.count == 1)
        #expect(paint([0.5, 0.51, 0.49]) == single)
        let varying = paint([0.5, 0.1, 1])
        #expect(varying.count == 2)
        #expect((varying.first ?? 0) < (varying.last ?? 0))
    }
    #endif
}
