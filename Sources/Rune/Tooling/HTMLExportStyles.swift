import Foundation
import RuneTaffy

extension HTMLCSSExporter {
    private static func gridTrack(_ track: GridTrack) -> String {
        switch track {
        case .auto: "auto"
        case .minContent: "min-content"
        case .maxContent: "max-content"
        case .px(let points): px(max(0, points))
        case .fr(let share): "\(num(max(0, share)))fr"
        case .percent(let fraction): "\(num(max(0, fraction) * 100))%"
        case .fitContent(let limit): "fit-content(\(px(max(0, limit))))"
        case .minmax(let minimum, let maximum): "minmax(\(gridTrack(minimum)),\(gridTrack(maximum)))"
        }
    }

    private static func gridTemplate(_ tracks: [GridTrack], repeating mode: GridAutoColumnsMode?) -> String? {
        switch mode {
        case .autoFit(let minimum)?: return "repeat(auto-fit,minmax(\(px(max(0, minimum))),1fr))"
        case .autoFill(let minimum)?: return "repeat(auto-fill,minmax(\(px(max(0, minimum))),1fr))"
        case nil: return tracks.isEmpty ? nil : tracks.map(gridTrack).joined(separator: " ")
        }
    }

    private static func gridIdentifier(_ name: String) -> Bool {
        guard let first = name.utf8.first, !(48...57).contains(first), !["auto", "span", "initial", "inherit", "unset"].contains(name) else {
            return false
        }
        return name.utf8.allSatisfy { b in
            b == 45 || b == 95 || (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
        }
    }

    private static func gridPlacement(_ place: GridPlacement) -> String {
        switch place {
        case .auto: "auto"
        case .line(let line): line == 0 ? "auto" : String(line)
        case .span(let count): "span \(max(1, count))"
        case .lineSpan(let line, let count): "\(line == 0 ? "auto" : String(line)) / span \(max(1, count))"
        case .area(let name): gridIdentifier(name) ? name : "auto"
        }
    }

    /// Keep grid item placement even when the item itself lays out its children as a flexbox.
    static func gridCSS(_ style: LayoutStyle, into d: inout [Decl]) {
        func align(_ alignment: AlignItems) -> String {
            switch alignment {
            case .normal: "normal"
            case .flexStart: "flex-start"
            case .flexEnd: "flex-end"
            case .selfStart: "self-start"
            case .selfEnd: "self-end"
            case .start: "start"
            case .end: "end"
            case .center: "center"
            case .baseline: "baseline"
            case .stretch: "stretch"
            }
        }
        func distribute(_ alignment: JustifyContent) -> String {
            switch alignment {
            case .normal: "normal"
            case .flexStart: "flex-start"
            case .flexEnd: "flex-end"
            case .stretch: "stretch"
            case .start: "start"
            case .end: "end"
            case .center: "center"
            case .spaceBetween: "space-between"
            case .spaceAround: "space-around"
            case .spaceEvenly: "space-evenly"
            }
        }
        if style.displayMode == .grid, let grid = style.grid {
            if let columns = gridTemplate(grid.templateColumns, repeating: grid.autoColumnsMode) {
                d.append(Decl("grid-template-columns", columns))
            }
            if let rows = gridTemplate(grid.templateRows, repeating: grid.autoRowsMode) {
                d.append(Decl("grid-template-rows", rows))
            }
            if grid.autoColumns != [.auto], let columns = gridTemplate(grid.autoColumns, repeating: nil) {
                d.append(Decl("grid-auto-columns", columns))
            }
            if grid.autoRows != [.auto], let rows = gridTemplate(grid.autoRows, repeating: nil) {
                d.append(Decl("grid-auto-rows", rows))
            }
            if grid.autoFlow != .row {
                let axis = grid.autoFlow.isColumn ? "column" : "row"
                d.append(Decl("grid-auto-flow", axis + (grid.autoFlow.isDense ? " dense" : "")))
            }
            if let count = grid.templateAreas.first?.count, count > 0,
               grid.templateAreas.allSatisfy({ $0.count == count && $0.allSatisfy { $0 == "." || gridIdentifier($0) } }) {
                d.append(Decl("grid-template-areas", grid.templateAreas.map { "\"\($0.joined(separator: " "))\"" }.joined(separator: " ")))
            }
            if grid.justifyItems != .stretch { d.append(Decl("justify-items", align(grid.justifyItems))) }
            if grid.justifyContent != .start, style.justifyContent == .start {
                d.append(Decl("justify-content", distribute(grid.justifyContent)))
            }
            if grid.alignContent != .start, style.alignContent == nil {
                d.append(Decl("align-content", distribute(grid.alignContent)))
            }
        }
        if let item = style.gridItem {
            func placement(_ property: String, _ start: GridPlacement, _ end: GridPlacement?) {
                guard start != .auto || end != nil else { return }
                let value = gridPlacement(start)
                d.append(Decl(property, value + (end.map { " / " + gridPlacement($0) } ?? "")))
            }
            if let area = item.area, gridIdentifier(area) {
                d.append(Decl("grid-area", area))
            } else {
                placement("grid-column", item.column, item.columnEnd)
                placement("grid-row", item.row, item.rowEnd)
            }
            if let alignment = item.justifySelf { d.append(Decl("justify-self", align(alignment))) }
        }
    }

    /// The family is a quoted CSS string in a style element. HTML entity encoding
    /// alone cannot prevent a quotation mark from terminating a CSS string.
    static func safeFamily(_ value: String) -> String {
        let forbidden = CharacterSet(charactersIn: "\"'\\;{}<>").union(.controlCharacters)
        let name = String(value.unicodeScalars.filter { !forbidden.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "var(--rune-sans)" : "\"\(name)\""
    }

    static func tiledImage<State>(_ el: El<State>) -> String? {
        guard let wrap = el._cold?.pixelsWrap, wrap.rect.count == 4,
              wrap.rect.allSatisfy(\.isFinite), wrap.rect[2] > 0, wrap.rect[3] > 0,
              let url = el.pixelsPayload?.sourceURLString.flatMap(WebURLSecurity.checkImageURL) else { return nil }
        let p = wrap.rect.map(px)
        let repeatMode = wrap.mode == .repeat ? "repeat" : "no-repeat"
        return "url(\"\(url)\") \(p[0]) \(p[1]) / \(p[2]) \(p[3]) \(repeatMode)"
    }

    static func slantCSS(_ slope: Float, size: (Float, Float)) -> String? {
        guard slope.isFinite, slope != 0, size.0.isFinite, size.1.isFinite, size.0 > 0, size.1 > 0 else { return nil }
        let lean = px(min(abs(slope) * size.1, size.0))
        return slope > 0 ? "polygon(\(lean) 0,100% 0,calc(100% - \(lean)) 100%,0 100%)"
                         : "polygon(0 0,calc(100% - \(lean)) 0,100% 100%,\(lean) 100%)"
    }
}
