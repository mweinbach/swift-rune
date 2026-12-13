#if os(WASI) && RUNE_BROWSER_ASSETS
import Rune
import RuneMermaid

private let graph = "%% comment\n---\ntitle: Trip\n---\nflowchart TD\n A[Start] -->|ok| B[Finish]"
nonisolated(unsafe) private var diagramWakes = 0

/// Browser conformance for the lazily loaded, isolated Mermaid parser.
@MainActor @_cdecl("rune_mermaid_probe")
public func runeMermaidProbe(_ operation: Int32) -> Int32 {
    switch operation {
    case 0:
        guard !supportedMermaid("kanban\n  foo"), !mayDrawMermaid("kanban"),
              mayDrawMermaid("%%{init: ..."), webReadyGeneration() == 0,
              case .failure(.unsupportedDiagram("kanban")) = tryRenderSvg("kanban"),
              case .failure(.empty) = tryRenderSvg("  \n")
        else { return -1 }
        setWebWaker { diagramWakes += 1 }
        return 1
    case 1:
        guard !supportedMermaid(graph), mayDrawMermaid(graph),
              case .failure(.moduleUnavailable) = tryPrepareMermaidDrawing(graph),
              case .failure(.moduleUnavailable) = tryRenderSvg(graph)
        else { return -2 }
        return 2
    case 2:
        guard webReadyGeneration() > 0 else { return 0 }
        guard webReadyGeneration() == 1, diagramWakes == 1 else { return -3 }
        guard supportedMermaid(graph), !supportedWith(graph, style: .neutral(dark: false).maxItems(1))
        else { return -4 }
        guard let model = prepareMermaidDrawing(graph) else { return -5 }
        let labels = model.labels().map(\.text)
        guard labels.contains("Trip"), labels.contains("Start"), labels.contains("Finish"),
              let repeatModel = prepareMermaidDrawing(graph), model.sameLayout(repeatModel)
        else { return -6 }
        let drawn: MermaidDrawing<Int> = model.draw { _ in [] }
        guard drawn.size.x > 0, drawn.size.y > 0,
              model.toSvg().contains("Finish"), drawn.toSvgBare().contains("Start")
        else { return -7 }
        guard let svg = renderSvg("sequenceDiagram\nAlice->>Bob: Hello"),
              svg.contains("<svg"), svg.contains("Alice")
        else { return -8 }
        let streaming: El<Int>? = renderMermaidStreaming(graph)
        let steady: El<Int>? = renderMermaidStreamed(graph + "\nB --> C")
        guard streaming != nil, steady != nil else { return -9 }
        // A real guest parser limit retains the last drawing only while
        // growing the same open fence. Closing it restores ordinary errors.
        let style = MermaidTheme.neutral(dark: true).maxItems(3)
        let fence = FenceId(document: 7, index: 1, offset: 0)
        let start = "flowchart TD\n A --> B\n"
        let over = start + " B --> C\n"
        func update(_ source: String) -> FenceDrawing<Int>? {
            try? tryRenderStreamingFence(source, style: style, hover: .edges,
                                         color: style.text, fence: fence).get()
        }
        guard update(start)?.held == false, update(over)?.held == true,
              update(start + " %% fixed\n")?.held == false else { return -15 }
        forgetFence(fence)
        guard update(over) == nil else { return -16 }
        forgetFence(fence)
        // Each family exercises a distinct subset of the scene wire format.
        let families = [
            "---\ntitle: Flow Title\n---\nflowchart TD\nA --> B",
            "---\ntitle: Seq Title\n---\nsequenceDiagram\nA->>B: hi",
            "---\ntitle: State Title\n---\nstateDiagram-v2\nIdle --> Busy",
            "---\ntitle: Class Title\n---\nclassDiagram\nA <|-- B",
            "---\ntitle: ER Title\n---\nerDiagram\nCUSTOMER ||--o{ ORDER : places",
            "---\ntitle: Gantt Title\n---\ngantt\nTask :2024-01-01, 2d",
            "---\ntitle: Pie Title\n---\npie\n\"A\" : 10\n\"B\" : 20",
            "---\ntitle: Mindmap Title\n---\nmindmap\n  root\n    child",
            "---\ntitle: Timeline Title\n---\ntimeline\n2024 : Launch",
            "---\ntitle: Journey Title\n---\njourney\nsection Day\nTea: 5: Me",
            "---\ntitle: Git Title\n---\ngitGraph\ncommit id: \"init\"",
            "---\ntitle: Quadrant Title\n---\nquadrantChart\nPoint A: [0.5, 0.5]",
            "---\ntitle: XY Title\n---\nxychart-beta\nx-axis [a, b]\nbar [1, 2]",
            "---\ntitle: Sankey Title\n---\nsankey-beta\nA,B,10",
            "---\ntitle: Block Title\n---\nblock-beta\nA B",
            "---\ntitle: Req Title\n---\nrequirementDiagram\nrequirement r {\nid: 1\n}",
            "---\ntitle: C4 Title\n---\nC4Context\nPerson(u, \"User\")",
            "classDiagram-v2\nA <|-- B",
        ]
        let dark = MermaidTheme.neutral(dark: true).analyticFills(true)
        for (index, source) in families.enumerated() {
            guard supportedMermaid(source),
                  let model = prepareMermaidDrawing(source, theme: dark, hover: (.neighbours, .white))
            else { return -100 - Int32(index) }
            let drawing: MermaidDrawing<Int> = model.draw { _ in [] }
            guard drawing.size.x > 0, drawing.size.y > 0, model.toSvgBare().contains("<svg")
            else { return -200 - Int32(index) }
        }
        return 3
    case 3:
        setWebMermaidURL("  nonexistent-diagram.wasm  ")
        guard webReadyGeneration() == 2, diagramWakes == 2, !supportedMermaid(graph),
              case .failure(.moduleUnavailable) = tryPrepareMermaidDrawing(graph)
        else { return -10 }
        return 4
    case 4:
        guard webReadyGeneration() >= 3 else { return 0 }
        guard !mayDrawMermaid(graph), !supportedMermaid(graph), diagramWakes == 3
        else { return -11 }
        setWebMermaidURL("mermaid.wasm")
        guard mayDrawMermaid(graph), !supportedMermaid(graph) else { return -12 }
        return 5
    case 5:
        guard webReadyGeneration() >= 5 else { return 0 }
        guard supportedMermaid(graph), prepareMermaidDrawing(graph) != nil,
              webReadyGeneration() == 5, diagramWakes == 5 else { return -13 }
        return 6
    default: return -14
    }
}
#endif
