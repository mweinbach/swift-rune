import Foundation

extension SVGDocument {
    static let referenceLimit = 4096
    static let resourceDepthLimit = 32
    static let hrefChainLimit = 64
    static let trefLimit = 256
    static let trefLookupLimit = 2_000_000
    static let trefByteLimit = 256 << 10

    /// A use element resolves against the first XML id. Render resources use
    /// the last reachable SVG definition, ignoring unknown shadowing tags.
    struct Indexes {
        var first: [String: Int] = [:]
        var links: [String: Int] = [:]
        var templates: [Int: Int] = [:]

        init(_ nodes: [Element]) throws {
            var skipChildren = [Bool](repeating: false, count: nodes.count)
            var inText = skipChildren
            for (i, node) in nodes.enumerated() {
                if let id = node.id, first[id] == nil { first[id] = i }
                let isText = node.parent.map { inText[$0] } ?? false
                let skip = node.parent.map { skipChildren[$0] } ?? false
                if skip || node.tag.isEmpty || node.tag == "style" ||
                    (isText && !["tspan", "tref", "textPath", "a"].contains(node.tag)) {
                    skipChildren[i] = true
                    continue
                }
                skipChildren[i] = node.tag == "use" || node.tag == "tref"
                inText[i] = isText || node.tag == "text"
                if node.feImageTarget || node.definition {
                    if let id = node.id { links[id] = i }
                    if let id = node.attributes["xlink:id"] { links[id] = i }
                }
            }
            for (i, node) in nodes.enumerated() {
                let gradient = node.tag == "linearGradient" || node.tag == "radialGradient"
                guard gradient || node.tag == "pattern" || node.tag == "filter" else { continue }
                var seen: Set<Int> = [i]
                var reference = node.reference
                let needsContent = !node.children.contains(where: { !nodes[$0].tag.isEmpty })
                while let id = reference {
                    guard seen.count <= SVGDocument.hrefChainLimit else {
                        throw ImageLoadError("SVG <\(node.tag)> exceeds maximum href chain length of \(SVGDocument.hrefChainLimit)")
                    }
                    guard let next = links[id], seen.insert(next).inserted else { break }
                    let target = nodes[next]
                    if gradient {
                        guard target.tag == "linearGradient" || target.tag == "radialGradient" else { break }
                    } else if target.tag != node.tag { break }
                    if needsContent, templates[i] == nil, target.children.contains(where: { !nodes[$0].tag.isEmpty }) {
                        templates[i] = next
                    }
                    reference = target.reference
                }
            }
        }
    }

    /// Counts are saturated because rejected inputs can represent exponential
    /// expansion, including on 32-bit browser builds.
    private struct Cost {
        var parseNodes = 1
        var depth = 0
        var trefs = 0
        var trefBytes = 0
        var textBytes = 0
        var inlineDeclarations = 0
        var inlineScan = 0
        var cssWork = 0
        var renderNodes = 1
        var references = 0
        var resourceDepth = 0
        var inherited = [Int](repeating: 0, count: SVGStylesheet.Property.allCases.count)

        static func sum(_ a: Int, _ b: Int, times: Int = 1) -> Int {
            let (amount, overflow) = b.multipliedReportingOverflow(by: times)
            if overflow || amount > Int.max - a { return .max }
            return a + amount
        }

        mutating func addParse(_ item: Cost) {
            parseNodes = Self.sum(parseNodes, item.parseNodes)
            depth = max(depth, item.depth)
            trefs = Self.sum(trefs, item.trefs)
            trefBytes = Self.sum(trefBytes, item.trefBytes)
            textBytes = Self.sum(textBytes, item.textBytes)
            inlineDeclarations = Self.sum(inlineDeclarations, item.inlineDeclarations)
            inlineScan = Self.sum(inlineScan, item.inlineScan)
            cssWork = Self.sum(cssWork, item.cssWork)
        }

        mutating func addRender(_ item: Cost) {
            renderNodes = Self.sum(renderNodes, item.renderNodes)
            references = Self.sum(references, item.references)
            resourceDepth = max(resourceDepth, item.resourceDepth)
            for index in inherited.indices { inherited[index] = Self.sum(inherited[index], item.inherited[index]) }
        }

        mutating func chargeResource(_ resource: Cost, times: Int) {
            guard times > 0 else { return }
            renderNodes = Self.sum(renderNodes, resource.renderNodes, times: times)
            references = Self.sum(references, resource.references + 1, times: times)
            resourceDepth = max(resourceDepth, resource.resourceDepth + 1)
        }

        func check(maxDepth: Int, maxBytes: Int, docNodes: Int, sheetScan: Int) throws {
            guard parseNodes <= ImageSVGSecurity.maxSVGNodes, renderNodes <= ImageSVGSecurity.maxSVGNodes else {
                throw ImageLoadError("SVG exceeds maximum node count of \(ImageSVGSecurity.maxSVGNodes)")
            }
            guard depth <= maxDepth + 1 else { throw ImageLoadError("SVG exceeds maximum nesting depth of \(maxDepth)") }
            guard references <= SVGDocument.referenceLimit else {
                throw ImageLoadError("SVG exceeds maximum resource reference count of \(SVGDocument.referenceLimit)")
            }
            guard resourceDepth <= SVGDocument.resourceDepthLimit else {
                throw ImageLoadError("SVG exceeds maximum resource nesting depth of \(SVGDocument.resourceDepthLimit)")
            }
            guard trefs <= SVGDocument.trefLimit else {
                throw ImageLoadError("SVG exceeds maximum <tref> count of \(SVGDocument.trefLimit)")
            }
            guard trefs <= SVGDocument.trefLookupLimit / max(1, docNodes) else {
                throw ImageLoadError("SVG exceeds maximum <tref> lookup budget")
            }
            guard trefBytes <= min(SVGDocument.trefByteLimit, maxBytes) else {
                throw ImageLoadError("SVG <tref> expansion exceeds maximum byte budget")
            }
            guard textBytes <= maxBytes else { throw ImageLoadError("SVG text expansion exceeds maximum byte budget") }
            guard inlineDeclarations <= ImageSVGSecurity.maxSVGNodes else {
                throw ImageLoadError("SVG exceeds maximum expanded inline style declaration count")
            }
            try SVGStylesheet.checkScan(Self.sum(sheetScan, inlineScan))
            guard cssWork <= SVGStylesheet.matchLimit else { throw SVGStylesheet.matchFailure }
        }
    }

    private struct Plan {
        var cost = Cost()
        var use: Int?
        var template: Int?
        var feImage: Int?
        var filterFunctions = 0
        var inherits = [false, false, false, true, true, true, true, true]
        var resources: [(SVGStylesheet.Property, Int)] = []

        mutating func include(
            _ refs: [SVGStylesheet.Reference], sheet: Bool, links: [String: Int],
            nodes: [Element], visiting: Set<Int>
        ) throws {
            for reference in refs {
                let property = reference.property
                if !sheet { inherits[property.rawValue] = false }
                switch reference.target {
                case .inherit: inherits[property.rawValue] = true
                case .concrete: break
                case .filterFunction: filterFunctions += 1
                case .url(let id):
                    if let target = links[id], !visiting.contains(target), property.accepts(nodes[target].tag) {
                        resources.append((property, target))
                    }
                }
                if filterFunctions + resources.count > SVGDocument.referenceLimit {
                    throw ImageLoadError("SVG exceeds maximum resource reference count of \(SVGDocument.referenceLimit)")
                }
            }
        }

        func finish(_ node: Element, nodes: [Element], memo: [Cost?]) -> Cost {
            var result = cost
            if let use {
                if let target = memo[use] {
                    result.addParse(target)
                    result.addRender(target)
                }
            } else {
                for child in node.children {
                    guard let item = memo[child] else { continue }
                    result.addParse(item)
                    if !nodes[child].definition { result.addRender(item) }
                }
            }
            result.depth += 1
            if let template, let target = memo[template] { result.addRender(target) }
            if let feImage, let target = memo[feImage] { result.chargeResource(target, times: 1) }
            for property in [SVGStylesheet.Property.mask, .clipPath, .filter] {
                let index = property.rawValue
                result.inherited[index] = Cost.sum(result.inherited[index], 1)
            }
            result.references = Cost.sum(
                result.references, filterFunctions, times: result.inherited[SVGStylesheet.Property.filter.rawValue]
            )
            for (property, id) in resources {
                guard let resource = memo[id] else { continue }
                result.chargeResource(resource, times: result.inherited[property.rawValue])
            }
            for index in inherits.indices where !inherits[index] { result.inherited[index] = 0 }
            return result
        }
    }

    private enum Visit {
        case enter(Int)
        case exit(Int, Plan)
    }

    func checkBudget(maxDepth: Int, maxBytes: Int) throws {
        let style = stylesheet
        var subtreeBytes: [Int] = []
        if nodes.contains(where: { $0.tag == "tref" }) {
            subtreeBytes = nodes.map { $0.text.utf8.count }
            for i in nodes.indices.reversed() {
                if let parent = nodes[i].parent { subtreeBytes[parent] = Cost.sum(subtreeBytes[parent], subtreeBytes[i]) }
            }
        }
        var workByDepth: [Int: Int] = [:]
        var memo = [Cost?](repeating: nil, count: nodes.count)
        var visiting: Set<Int> = []
        var steps: [Visit] = [.enter(0)]
        var unexpandedWork = 0
        while let step = steps.popLast() {
            switch step {
            case .enter(let id):
                guard memo[id] == nil, visiting.insert(id).inserted else { continue }
                let node = nodes[id]
                var plan = Plan()
                if !node.tag.isEmpty, node.tag != "style" {
                    if !style.rules.isEmpty {
                        if workByDepth[node.depth] == nil { workByDepth[node.depth] = try style.matchWork(depth: node.depth) }
                        plan.cost.cssWork = workByDepth[node.depth] ?? 0
                        unexpandedWork += plan.cost.cssWork
                        guard unexpandedWork <= SVGStylesheet.matchLimit else { throw SVGStylesheet.matchFailure }
                    }
                    if ["text", "tspan", "a", "textPath"].contains(node.tag) { plan.cost.textBytes = node.text.utf8.count }
                    if node.tag == "tref" {
                        plan.cost.trefs = 1
                        for key in ["href", "xlink:href"] {
                            if let value = node.attributes[key], value.hasPrefix("#"),
                               let target = index.first[String(value.dropFirst())] {
                                plan.cost.trefBytes = max(plan.cost.trefBytes, subtreeBytes[target])
                            }
                        }
                    }
                    if node.shape {
                        for property in [SVGStylesheet.Property.fill, .stroke, .markerStart, .markerEnd] {
                            plan.cost.inherited[property.rawValue] = 1
                        }
                        plan.cost.inherited[SVGStylesheet.Property.markerMid.rawValue] = node.midVertices()
                    }
                    for (key, value) in node.attributes {
                        let refs = try SVGStylesheet.references(key, value, concrete: true)
                        try plan.include(refs, sheet: false, links: index.links, nodes: nodes, visiting: visiting)
                    }
                    if let inline = style.inline[id] {
                        plan.cost.inlineDeclarations = inline.entries.count
                        plan.cost.inlineScan = inline.scanBytes
                        try plan.include(inline.references, sheet: false, links: index.links, nodes: nodes, visiting: visiting)
                    }
                    for rule in style.rules where !rule.declarations.references.isEmpty {
                        if rule.selector.components.last?.matches(node) != false {
                            try plan.include(rule.declarations.references, sheet: true, links: index.links, nodes: nodes, visiting: visiting)
                        }
                    }
                    if node.tag == "use", let name = node.reference, let target = index.first[name], !visiting.contains(target) {
                        plan.use = target
                    } else if node.tag == "pattern" || node.tag == "filter" {
                        if let target = index.templates[id], !visiting.contains(target) { plan.template = target }
                    } else if node.tag == "feImage", let name = node.reference, let target = index.links[name],
                              !visiting.contains(target), nodes[target].feImageTarget {
                        plan.feImage = target
                    }
                }
                steps.append(.exit(id, plan))
                if let target = plan.use { steps.append(.enter(target)) }
                else { for child in node.children { steps.append(.enter(child)) } }
                if let target = plan.template { steps.append(.enter(target)) }
                if let target = plan.feImage { steps.append(.enter(target)) }
                var scheduled: Set<Int> = []
                for (_, target) in plan.resources where memo[target] == nil && scheduled.insert(target).inserted {
                    steps.append(.enter(target))
                }
            case .exit(let id, let plan):
                visiting.remove(id)
                let result = plan.finish(nodes[id], nodes: nodes, memo: memo)
                try result.check(maxDepth: maxDepth, maxBytes: maxBytes, docNodes: documentNodes, sheetScan: style.scanBytes)
                memo[id] = result
            }
        }
    }
}

extension SVGDocument.Element {
    /// Charge implicit path segments, compact arc flags and up to four cubic
    /// pieces per elliptical arc when estimating the number of middle markers.
    func midVertices() -> Int {
        switch tag {
        case "circle", "ellipse": return 4
        case "rect": return 8
        case "polyline", "polygon", "path": break
        default: return 0
        }
        let path = tag == "path"
        let bytes = Array((attributes[path ? "d" : "points"] ?? "").utf8)
        var index = 0
        var arity = path ? 0 : 2
        var argument = 0
        var segments = 0
        func digits() -> Bool {
            let first = index
            while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
            return index > first
        }
        scan: while index < bytes.count {
            let byte = bytes[index]
            if byte == 44 || byte == 32 || (9...13).contains(byte) { index += 1; continue }
            if path && ((65...90).contains(byte) || (97...122).contains(byte)) {
                index += 1
                argument = 0
                switch Character(Unicode.Scalar(byte & 0xdf)) {
                case "M", "L", "T": arity = 2
                case "H", "V": arity = 1
                case "S", "Q": arity = 4
                case "C": arity = 6
                case "A": arity = 7
                case "Z": segments += 1; arity = 0
                default: break scan
                }
                continue
            }
            if arity == 0 { break }
            if arity == 7 && (argument == 3 || argument == 4) {
                if byte != 48 && byte != 49 { break }
                index += 1
            } else {
                if byte == 43 || byte == 45 { index += 1 }
                var valid = digits()
                if index < bytes.count && bytes[index] == 46 { index += 1; valid = digits() || valid }
                if !valid { break }
                if index < bytes.count && (bytes[index] == 69 || bytes[index] == 101) {
                    index += 1
                    if index < bytes.count && (bytes[index] == 43 || bytes[index] == 45) { index += 1 }
                    if !digits() { break }
                }
            }
            argument += 1
            if argument == arity { argument = 0; segments += arity == 7 ? 4 : 1 }
        }
        return path ? max(0, segments - 1) : segments
    }
}
