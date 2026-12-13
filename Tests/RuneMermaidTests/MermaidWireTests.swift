import Testing
import Rune
@testable import RuneMermaid

@Suite("Mermaid guest protocol")
struct MermaidWireTests {
    private typealias Wire = MermaidWire

    @Test func requestsCarryCompleteStyleAndStreamingState() throws {
        var theme = MermaidTheme.neutral(dark: true)
            .maxItems(106).analyticFills(true)
            .pathBudget(PathBudget(maxCurvesPerBand: 19, maxTotalCurves: 201))
        theme.font.family = .custom("Diagram Font Ω")
        theme.font.italic = true
        theme.font.letterSpacing = -0.25
        theme.font.opticalSize = .fixed(13.5)
        theme.maxWidth = .infinity
        let memory = SteadyMemory(layouts: [
            SteadyMemo(rank: [0, 2], along: [12.5, nil], depth: [0, 4], ids: ["left", "右"]),
        ], turned: true, origin: Vec2(-0.5, 2), size: Vec2(32, 48))
        let bytes = try Wire.encodeStyleRequest(theme, hover: (.neighbours, .white), previous: memory)
        #expect(bytes.starts(with: [77, 68, 48, 49, 1]))
        let request = try Wire.decodeStyleRequest(bytes)
        #expect(request.style == theme)
        #expect(request.hover?.0 == .neighbours)
        #expect(request.hover?.1 == .white)
        let held = try #require(request.previous)
        #expect(held.size == memory.size)
        #expect(held.origin == memory.origin)
        #expect(held.turned)
        #expect(held.layouts.first?.rank == memory.layouts.first?.rank)
        #expect(held.layouts.first?.along == memory.layouts.first?.along)
        #expect(held.layouts.first?.ids == memory.layouts.first?.ids)
        #expect(held.layouts.first?.depth == memory.layouts.first?.depth)
        #expect(try Wire.encodeStyleRequest(request.style, hover: request.hover, previous: held) == bytes)
    }

    @Test func invalidWidthsAndRanksAreRejected() throws {
        var style = MermaidTheme.neutral(dark: false)
        for width: Float in [0, 680, .infinity] {
            style.maxWidth = width
            let decoded = try Wire.decodeStyleRequest(Wire.encodeStyleRequest(style))
            #expect(decoded.style.maxWidth == width)
        }
        style.maxWidth = -1
        #expect(throws: Wire.Failure.negativeDimension) { try Wire.encodeStyleRequest(style) }
        for width: Float in [.nan, -.infinity] {
            style.maxWidth = width
            #expect(throws: Wire.Failure.nonFiniteFloat) { try Wire.encodeStyleRequest(style) }
        }
        style.maxWidth = 100
        let excess = SteadyMemory(layouts: [SteadyMemo(rank: [Wire.maxNodes + 1])])
        #expect(throws: Wire.Failure.limitExceeded) { try Wire.encodeStyleRequest(style, previous: excess) }
        let limit = SteadyMemory(layouts: [SteadyMemo(rank: [Wire.maxNodes])])
        let decoded = try Wire.decodeStyleRequest(Wire.encodeStyleRequest(style, previous: limit))
        #expect(decoded.previous?.layouts.first?.rank == [Wire.maxNodes])
    }

    @Test func everyGuestErrorHasASceneAndSVGRepresentation() throws {
        let variants: [MermaidError] = [
            .empty, .unsupportedDiagram(header: "custom"),
            .itemLimitExceeded(diagram: "sequenceDiagram", limit: 1, kind: "participants"),
            .depthLimitExceeded(diagram: "flowchart", limit: 32),
            .layoutLimitExceeded(diagram: "stateDiagram-v2"),
            .noItems(diagram: "mindmap", line: 2, statement: "broken"),
            .internalError, .moduleUnavailable,
        ]
        for (number, error) in variants.enumerated() {
            for kind: Wire.Kind in [.svg, .scene] {
                var writer = Wire.Writer(kind)
                if kind == .scene { try writer.flag(false) }
                try writer.flag(false)
                try writer.byte(UInt8(number))
                switch error {
                case let .unsupportedDiagram(header): try writer.string(header)
                case let .itemLimitExceeded(name, limit, _):
                    try writer.string(name)
                    try writer.count(limit)
                    try writer.byte(1)
                case let .depthLimitExceeded(name, limit):
                    try writer.string(name)
                    try writer.count(limit)
                case let .layoutLimitExceeded(name): try writer.string(name)
                case let .noItems(name, line, statement):
                    try writer.string(name)
                    try writer.flag(true)
                    try writer.count(try #require(line))
                    try writer.flag(true)
                    try writer.string(try #require(statement))
                case .empty, .internalError, .moduleUnavailable: break
                }
                if kind == .scene {
                    let value = try Wire.decodeSceneResult(writer.bytes, font: .init())
                    guard case let .failure(actual) = value.result else {
                        Issue.record("expected a scene error")
                        continue
                    }
                    #expect(actual == error)
                } else {
                    guard case let .failure(actual) = try Wire.decodeSVGResult(writer.bytes) else {
                        Issue.record("expected an SVG error")
                        continue
                    }
                    #expect(actual == error)
                }
            }
        }
    }

    /// A compact independent fixture with an analytic fill, emoji code,
    /// lit label reference, negative derived line height and zero-width stroke.
    private func packet(
        start: Int = 0, hoverIndex: Int = 0, scale: Float = 0.75,
        commandCount: Int = 3
    ) throws -> [UInt8] {
        var out = Wire.Writer(.scene)
        try out.flag(true)
        try out.steady(SteadyMemory(turned: true, size: Vec2(90, 100)))
        try out.flag(true)
        try out.flag(true)
        try out.string("Head")
        try out.flag(true)
        try out.point(Vec2(24, 16))
        try out.point(Vec2(60, 80))
        try out.point(Vec2(90, 100))
        try out.float(scale)
        try out.color(.white)
        try out.color(.black)
        try out.point(Vec2(-2, -3))
        try out.count(1)
        try out.string("piece")
        try out.byte(1)
        try out.point(Vec2(2, 3))
        try out.point(Vec2(4, 5))
        try out.flag(true)
        try out.flag(false)
        try out.count(1)
        try out.byte(2)
        try out.point(Vec2(1, 2))
        try out.color(.white)
        try out.flag(true)
        try out.budget(.default)
        try out.count(commandCount)
        try out.byte(0)
        try out.point(.zero)
        try out.byte(1)
        try out.point(Vec2(2, 0))
        try out.byte(4)
        try out.count(1)
        try out.string("name")
        try out.byte(2)
        try out.string("🎨")
        try out.flag(false)
        try out.count(1)
        try out.count(start)
        try out.count(4)
        try out.point(Vec2(1, 3))
        try out.point(Vec2(16, 13))
        try out.float(13)
        try out.float(400)
        try out.float(-1)
        try out.flag(true)
        try out.color(.white)
        try out.flag(false)
        try out.byte(1)
        try out.count(1)
        try out.string("hit")
        try out.point(Vec2(2, 3))
        try out.point(Vec2(20, 24))
        try out.flag(false)
        try out.count(0)
        try out.count(1)
        try out.count(hoverIndex)
        try out.count(1)
        try out.byte(1)
        try out.flag(false)
        try out.float(0)
        try out.byte(1)
        try out.color(.white)
        try out.count(2)
        try out.point(.zero)
        try out.point(Vec2(4, 5))
        return out.bytes
    }

    @Test func sceneDecoderPreservesGeometryAndPresentation() throws {
        var font = TextStyle()
        font.family = .custom("Test Family")
        let reply = try Wire.decodeSceneResult(packet(), font: font)
        let scene = try reply.result.get()
        #expect(reply.steady?.size == Vec2(90, 100))
        #expect(reply.steady?.turned == true)
        #expect(scene.size == Vec2(60, 80))
        #expect(scene.full == Vec2(90, 100))
        #expect(scene.scale == 0.75)
        #expect(scene.title == "Head")
        #expect(scene.titleSize == Vec2(24, 16))
        #expect(scene.pieces.first?.analytic == true)
        #expect(scene.pieces.first?.shapes.count == 1)
        #expect(scene.labels.first?.text == "🎨")
        #expect(scene.labels.first?.font.family == font.family)
        #expect(scene.labels.first?.font.lineHeight == nil)
        #expect(scene.labels.first?.font.italic == true)
        #expect(scene.labelKeys.first?.key == "name")
        #expect(scene.hovers.first?.labels == [0])
        #expect(scene.ops.count == 1)
        #expect(scene.opsOffset == Vec2(-2, -3))
    }

    @Test func malformedPayloadsFailBeforeTheyReachRendering() throws {
        let font = TextStyle()
        let bytes = try packet()
        for count in 0..<bytes.count {
            do {
                _ = try Wire.decodeSceneResult(Array(bytes.prefix(count)), font: font)
                Issue.record("accepted truncation at byte \(count)")
            } catch {}
        }
        #expect(throws: Wire.Failure.trailingBytes) { try Wire.decodeSceneResult(bytes + [0], font: font) }
        #expect(throws: Wire.Failure.badMagic) { try Wire.decodeSceneResult([0, 0, 0, 0, 2], font: font) }
        #expect(throws: Wire.Failure.badKind) { try Wire.decodeSVGResult(bytes) }
        #expect(throws: Wire.Failure.nonPositiveScale) { try Wire.decodeSceneResult(packet(scale: 0), font: font) }
        #expect(throws: Wire.Failure.invalidCodeRange) { try Wire.decodeSceneResult(packet(start: 1), font: font) }
        #expect(throws: Wire.Failure.invalidLabelIndex) { try Wire.decodeSceneResult(packet(hoverIndex: 1), font: font) }
        #expect(throws: Wire.Failure.limitExceeded) {
            try Wire.decodeSceneResult(packet(commandCount: Wire.maxCommands + 1), font: font)
        }
        #expect(throws: Wire.Failure.invalidUTF8) {
            try Wire.decodeSVGResult(Wire.magic + [3, 1, 1, 0, 0, 0, 0xff])
        }
        #expect(throws: Wire.Failure.invalidTag) { try Wire.decodeSVGResult(Wire.magic + [3, 2]) }
        #expect(throws: Wire.Failure.limitExceeded) { try Wire.decodeStyleRequest(.init(repeating: 0, count: Wire.maxStyle + 1)) }
        var nan = try Wire.encodeStyleRequest(.neutral(dark: false))
        nan.replaceSubrange(5..<9, with: [0, 0, 0xc0, 0x7f])
        #expect(throws: Wire.Failure.nonFiniteFloat) { try Wire.decodeStyleRequest(nan) }
    }
}
