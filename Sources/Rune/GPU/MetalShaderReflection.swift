import Foundation

public extension MetalShaderIR {
    /// Reflect resources used by WGSL entry points, including calls through
    /// helper functions. Retain parse failures so dependent pipeline creation
    /// reports them through the caller's error scope.
    init(label: String, wgsl: String, features: GpuRequiredFeatures? = nil) {
        self.init(label: label, wgsl: wgsl, features: features, constants: nil, scopes: nil)
    }

    /// Supply an explicit constant map to specialize overrides before layout
    /// and threadgroup reflection. Nil keeps unspecialized binding arrays.
    init(label: String, wgsl: String, features: GpuRequiredFeatures? = nil,
         constants: [String: Double]?, scopes: GpuErrorScopeStack? = nil) {
        let identity = MetalShaderSourceID(wgsl)
        let deferParse = features == nil && constants == nil && identity.builtinName != nil
        self.init(label: label, sourceID: identity, deferred: deferParse) {
            do {
                if let features { try WGSLToMSL.validateFeatures(wgsl, features: features) }
                let source = try constants.map { try WGSLToMSL.resolvingOverrides(wgsl, constants: $0) } ?? wgsl
                var parser = try MetalShaderReflection(source)
                return .success(try parser.parse())
            } catch {
                return .failure(MetalShaderError(String(describing: error)))
            }
        }
        if let scopes, !deferParse, case .failure(let error) = parsed {
            scopes.report(.validation, message: "\(label): \(error.message)")
        }
    }

}

/// The reflection pass operates on source tokens, before shader translation.
/// It only needs declarations and the graph of resource and function uses.
private struct MetalShaderReflection {
    typealias Words = [String]
    typealias Attributes = [String: Words]

    struct Variable {
        let attributes: Attributes
        let space: Words
        let type: Words
    }

    struct Function {
        let name: String
        let stage: MetalShaderStage?
        let parameters: Set<String>
        let workgroupSize: Words?
        let body: Range<Int>
    }

    struct Member {
        let attributes: Attributes
        let type: Words
    }

    let words: Words
    var cursor = 0
    var aliases: [String: Words] = [:]
    var records: [String: [Member]] = [:]
    var constants: [String: UInt32] = [:]
    var globals: [String: Variable] = [:]
    var functions: [Function] = []
    var workgroupVariables: [String] = []

    init(_ source: String) throws {
        words = try WGSLToMSL.tokenize(source).flatMap { token -> [String] in
            switch token.text {
            case ">>": [">", ">"]
            case ">=": [">", "="]
            case ">>=": [">", ">", "="]
            default: [token.text]
            }
        }
    }

    var next: String { cursor < words.count ? words[cursor] : "" }
    mutating func eat(_ word: String) -> Bool {
        guard next == word else { return false }
        cursor += 1
        return true
    }

    mutating func expect(_ word: String) throws {
        guard eat(word) else { throw MetalShaderError("WGSL: expected '\(word)', found '\(next)'") }
    }

    mutating func name() throws -> String {
        let value = next
        guard let c = value.first, c.isLetter || c == "_" else {
            throw MetalShaderError("WGSL: expected identifier, found '\(value)'")
        }
        cursor += 1
        return value
    }

    /// Excludes delimiters and advances past the matching close. Handles
    /// nested expressions without recursive descent through shader bodies.
    mutating func enclosed(_ open: String, _ close: String) throws -> Range<Int> {
        try expect(open)
        let start = cursor
        var depth = 1
        while cursor < words.count {
            let word = next
            cursor += 1
            if word == open { depth += 1 }
            if word == close {
                depth -= 1
                if depth == 0 { return start..<(cursor - 1) }
            }
        }
        throw MetalShaderError("WGSL: missing '\(close)'")
    }

    mutating func attributes() throws -> Attributes {
        var result: Attributes = [:]
        while eat("@") {
            let key = try name()
            guard result[key] == nil else { throw MetalShaderError("WGSL: duplicate @\(key)") }
            if next == "(" {
                let range = try enclosed("(", ")")
                result[key] = Array(words[range])
            } else {
                result[key] = []
            }
        }
        return result
    }

    mutating func type() throws -> Words {
        let start = cursor
        _ = try name()
        if next == "<" { _ = try enclosed("<", ">") }
        return Array(words[start..<cursor])
    }

    mutating func throughSemicolon() throws -> Words {
        let start = cursor
        while cursor < words.count && next != ";" { cursor += 1 }
        let value = Array(words[start..<cursor])
        try expect(";")
        return value
    }

    mutating func parse() throws -> [MetalShaderEntryPoint] {
        var declared: Set<String> = []
        while cursor < words.count {
            let attrs = try attributes()
            if eat(";") { continue }
            let declaration = try name()
            switch declaration {
            case "enable", "requires", "diagnostic", "const_assert":
                _ = try throughSemicolon()
                continue
            default: break
            }
            var space: Words = []
            if declaration == "var", next == "<" {
                let range = try enclosed("<", ">")
                space = Array(words[range])
            }
            let identifier = try name()
            guard declared.insert(identifier).inserted else {
                throw MetalShaderError("WGSL: duplicate declaration '\(identifier)'")
            }
            switch declaration {
            case "fn":
                let range = try enclosed("(", ")")
                var params: Set<String> = []
                for i in range where words[i] == ":" && i > range.lowerBound {
                    params.insert(words[i - 1])
                }
                if eat("->") {
                    _ = try attributes()
                    _ = try type()
                }
                let stages = attrs.keys.compactMap(MetalShaderStage.init(rawValue:))
                guard stages.count <= 1 else { throw MetalShaderError("WGSL: conflicting entry point stages") }
                let body = try enclosed("{", "}")
                let workgroup = attrs["workgroup_size"]
                guard (stages.first == .compute) == (workgroup != nil) else {
                    throw MetalShaderError("WGSL: @workgroup_size applies to compute entry points only and is required there")
                }
                functions.append(.init(name: identifier, stage: stages.first, parameters: params,
                                       workgroupSize: workgroup, body: body))
            case "var":
                let declaredType = eat(":") ? try type() : []
                if eat("=") { _ = try throughSemicolon() }
                else { try expect(";") }
                guard (attrs["group"] != nil) == (attrs["binding"] != nil) else {
                    throw MetalShaderError("WGSL: '\(identifier)' requires both @group and @binding")
                }
                if space.first == "workgroup" { workgroupVariables.append(identifier) }
                if attrs["group"] != nil || space.first == "immediate" || space.first == "workgroup" {
                    guard !declaredType.isEmpty else { throw MetalShaderError("WGSL: missing resource type") }
                    globals[identifier] = .init(attributes: attrs, space: space, type: declaredType)
                }
            case "const", "override":
                if eat(":") { _ = try type() }
                if eat("=") {
                    let value = try throughSemicolon()
                    if declaration == "const" { constants[identifier] = integer(value) }
                } else if declaration == "override" {
                    try expect(";")
                } else { throw MetalShaderError("WGSL: missing initializer for \(identifier)") }
            case "struct":
                try expect("{")
                var members: [Member] = []
                while !eat("}") {
                    let attrs = try attributes()
                    _ = try name()
                    try expect(":")
                    members.append(.init(attributes: attrs, type: try type()))
                    if next != "}" { try expect(",") }
                }
                records[identifier] = members
            case "alias":
                try expect("=")
                aliases[identifier] = try type()
                try expect(";")
            default:
                throw MetalShaderError("WGSL: unknown declaration '\(declaration)'")
            }
        }
        return try activeResources(declared: declared)
    }

    private func integer(_ tokens: Words) -> UInt32? {
        guard tokens.count == 1, var word = tokens.first else { return nil }
        if let constant = constants[word] { return constant }
        if word.hasSuffix("u") || word.hasSuffix("i") { word.removeLast() }
        if word.hasPrefix("0x") || word.hasPrefix("0X") { return UInt32(word.dropFirst(2), radix: 16) }
        return UInt32(word)
    }

    private func workgroup(_ attribute: Words?) throws -> SIMD3<UInt32>? {
        guard let attribute else { return nil }
        let dimensions = attribute.split(separator: ",")
        guard (1...3).contains(dimensions.count) else { throw MetalShaderError("WGSL: invalid workgroup size") }
        var result = SIMD3<UInt32>(repeating: 1)
        for (axis, expression) in dimensions.enumerated() {
            // An unevaluated override or expression is resolved at specialization.
            guard let size = integer(Array(expression)) else { return nil }
            guard size > 0 else { throw MetalShaderError("WGSL: workgroup dimensions must be positive") }
            result[axis] = size
        }
        return result
    }

    private func activeResources(declared: Set<String>) throws -> [MetalShaderEntryPoint] {
        let indices = Dictionary(uniqueKeysWithValues: functions.enumerated().map { ($1.name, $0) })
        var graph: [(calls: Set<Int>, refs: Set<String>)] = []
        for fn in functions {
            var scopes = [fn.parameters]
            var calls: Set<Int> = []
            var refs: Set<String> = []
            var i = fn.body.lowerBound
            while i < fn.body.upperBound {
                let word = words[i]
                i += 1
                switch word {
                case "{": scopes.append([])
                case "}":
                    guard scopes.count > 1 else { throw MetalShaderError("WGSL: unbalanced scope") }
                    scopes.removeLast()
                case "var", "let", "const":
                    if i < fn.body.upperBound, words[i] == "<" {
                        while i < fn.body.upperBound && words[i] != ">" { i += 1 }
                        i += 1
                    }
                    guard i < fn.body.upperBound else { throw MetalShaderError("WGSL: missing local name") }
                    scopes[scopes.count - 1].insert(words[i])
                    i += 1
                default:
                    guard i < 2 || words[i - 2] != "." else { continue }
                    if let callee = indices[word], i < fn.body.upperBound, words[i] == "(" {
                        calls.insert(callee)
                    } else if !scopes.contains(where: { $0.contains(word) }) {
                        if globals[word] != nil {
                            refs.insert(word)
                        } else if i >= 2, i < fn.body.upperBound,
                                  ["return", "=", "+", "-", "*", "/", "%", "==", "!="].contains(words[i - 2]),
                                  word.first?.isLetter == true || word.first == "_",
                                  words[i] != "(", words[i] != "<", !declared.contains(word),
                                  word != "true", word != "false", word != "_" {
                            throw MetalShaderError("WGSL: unknown identifier '\(word)'")
                        }
                    }
                }
            }
            graph.append((calls, refs))
        }
        var result: [MetalShaderEntryPoint] = []
        for (index, fn) in functions.enumerated() {
            guard let stage = fn.stage else { continue }
            var pending = [index]
            var visited: Set<Int> = []
            var referenced: Set<String> = []
            while let current = pending.popLast() {
                guard visited.insert(current).inserted else { continue }
                pending.append(contentsOf: graph[current].calls)
                referenced.formUnion(graph[current].refs)
            }
            var immediates: UInt32 = 0
            var memory: [UInt32] = []
            for name in workgroupVariables where referenced.remove(name) != nil {
                guard let variable = globals[name], stage == .compute else {
                    throw MetalShaderError("WGSL: workgroup storage is only available to compute shaders")
                }
                memory.append(try layout(variable.type, maximum: 1 << 30).size)
            }
            var resources: [MetalShaderBinding] = []
            var used: Set<MetalResourceBinding> = []
            for name in referenced.sorted() {
                guard let variable = globals[name] else { continue }
                if variable.space.first == "immediate" {
                    immediates = max(immediates, try layout(variable.type).size)
                } else {
                    let resource = try binding(variable)
                    guard used.insert(.init(group: resource.group, binding: resource.binding)).inserted else {
                        throw MetalShaderError("WGSL: duplicate active resource at group \(resource.group), binding \(resource.binding)")
                    }
                    resources.append(resource)
                }
            }
            resources.sort { ($0.group, $0.binding) < ($1.group, $1.binding) }
            result.append(.init(name: fn.name, stage: stage, immediateSize: immediates, resources: resources,
                                workgroupSize: try workgroup(fn.workgroupSize), workgroupMemory: memory))
        }
        return result
    }

    /// Split a generic type into its outer name and top-level arguments.
    /// Resolve aliases before inspecting the type or measuring immediates.
    private func decompose(_ source: Words) throws -> (String, [Words]) {
        var type = source
        var visited: Set<String> = []
        while type.count == 1, let alias = aliases[type[0]] {
            guard visited.insert(type[0]).inserted else { throw MetalShaderError("WGSL: cyclic alias") }
            type = alias
        }
        guard let name = type.first else { throw MetalShaderError("WGSL: missing type") }
        if type.count == 1 { return (name, []) }
        guard type.count >= 4, type[1] == "<", type.last == ">" else {
            throw MetalShaderError("WGSL: malformed generic type '\(name)'")
        }
        var depth = 0
        var args: [Words] = []
        var start = 2
        for i in 2..<(type.count - 1) {
            if type[i] == "<" { depth += 1 }
            if type[i] == ">" { depth -= 1 }
            if type[i] == "," && depth == 0 {
                args.append(Array(type[start..<i]))
                start = i + 1
            }
        }
        if start < type.count - 1 { args.append(Array(type[start..<(type.count - 1)])) }
        return (name, args)
    }

    private func binding(_ variable: Variable) throws -> MetalShaderBinding {
        guard let group = integer(variable.attributes["group"] ?? []),
              let binding = integer(variable.attributes["binding"] ?? []) else {
            throw MetalShaderError("WGSL: invalid group or binding index")
        }
        var (name, args) = try decompose(variable.type)
        var extent: MetalShaderBinding.Extent = .single
        if name == "binding_array" {
            guard let base = args.first, args.count <= 2 else {
                throw MetalShaderError("WGSL: missing binding_array base type")
            }
            if args.count == 1 { extent = .unbounded }
            else if let count = integer(args[1]) { extent = .fixed(count) }
            else { extent = .overrideSized }
            (name, args) = try decompose(base)
        }
        let type: GpuBindingType
        switch variable.space.first {
        case "uniform": type = .buffer(type: .uniform)
        case "storage":
            let writable = variable.space.contains("read_write") || variable.space.contains("write")
            type = .buffer(type: .storage(readOnly: !writable))
        default:
            switch name {
            case "sampler": type = .sampler(.filtering)
            case "sampler_comparison": type = .sampler(.comparison)
            case "texture_external": type = .externalTexture
            case "acceleration_structure":
                type = .accelerationStructure(vertexReturn: args.contains(["vertex_return"]))
            default:
                type = try image(name, args)
            }
        }
        return .init(group: group, binding: binding, type: type, extent: extent)
    }

    private func image(_ name: String, _ args: [Words]) throws -> GpuBindingType {
        guard name.hasPrefix("texture_") else { throw MetalShaderError("Unsupported shader resource '\(name)'") }
        var suffix = name.dropFirst("texture_".count)
        let storage = suffix.hasPrefix("storage_")
        let depth = suffix.hasPrefix("depth_")
        if storage { suffix.removeFirst("storage_".count) }
        if depth { suffix.removeFirst("depth_".count) }
        let multisampled = suffix.hasPrefix("multisampled_")
        if multisampled { suffix.removeFirst("multisampled_".count) }
        let dimension: GpuTextureViewDimension
        switch suffix {
        case "1d": dimension = .d1
        case "2d": dimension = .d2
        case "2d_array": dimension = .d2Array
        case "3d": dimension = .d3
        case "cube": dimension = .cube
        case "cube_array": dimension = .cubeArray
        default: throw MetalShaderError("Unsupported shader texture '\(name)'")
        }
        if storage {
            guard args.count == 2, let format = GpuTextureFormat.allCases.first(where: {
                $0.rawValue.lowercased() == args[0].first
            }) else { throw MetalShaderError("Unsupported storage texture format") }
            let access: GpuStorageTextureAccess
            switch args[1].first {
            case "read": access = .readOnly
            case "write": access = .writeOnly
            case "read_write": access = .readWrite
            case "atomic": access = .atomic
            default: throw MetalShaderError("Unsupported storage texture access")
            }
            return .storageTexture(access: access, format: format, viewDimension: dimension)
        }
        let sample: GpuTextureSampleType
        if depth { sample = .depth }
        else {
            guard args.count == 1 else { throw MetalShaderError("Missing texture component type") }
            switch try decompose(args[0]).0 {
            case "u32": sample = .uint
            case "i32": sample = .sint
            case "f32": sample = .float(filterable: true)
            default: throw MetalShaderError("Unsupported texture component type")
            }
        }
        return .texture(sampleType: sample, viewDimension: dimension, multisampled: multisampled)
    }

    /// WGSL host-shareable alignment. Matrices use the aligned column
    /// stride, arrays include their tail padding, and records round their
    /// final size up to the maximum member alignment.
    private func layout(_ type: Words, depth: Int = 0,
                        maximum: UInt32 = UInt32(MetalComputePassState.maxImmediateSize)) throws -> (alignment: UInt32, size: UInt32) {
        guard depth < 64 else { throw MetalShaderError("WGSL: recursive immediate declaration") }
        let (name, args) = try decompose(type)
        func round(_ n: UInt32, to alignment: UInt32) -> UInt32 {
            ((n + alignment - 1) / alignment) * alignment
        }
        switch name {
        case "i32", "u32", "f32", "bool", "atomic": return (4, 4)
        case "f16": return (2, 2)
        case "array":
            guard args.count == 2, let count = integer(args[1]), count > 0 else {
                throw MetalShaderError("WGSL: immediates require fixed-size arrays")
            }
            let element = try layout(args[0], depth: depth + 1, maximum: maximum)
            let stride = round(element.size, to: element.alignment)
            guard stride > 0 && count <= maximum / stride else { throw MetalShaderError("Immediate array exceeds \(maximum) bytes") }
            return (element.alignment, stride * count)
        default:
            if let shape = WGSLToMSL.Translator.vectorShape(name) {
                let scalar: UInt32
                if let element = shape.scalar { scalar = element == "half" ? 2 : 4 }
                else if let argument = args.first { scalar = try layout(argument, depth: depth + 1, maximum: maximum).size }
                else { throw MetalShaderError("Missing component type for '\(name)'") }
                guard scalar == 2 || scalar == 4 else { throw MetalShaderError("Invalid component type for '\(name)'") }
                let dimensions = shape.shape.split(separator: "x").compactMap { UInt32($0) }
                guard let rows = dimensions.last else { throw MetalShaderError("Malformed vector or matrix '\(name)'") }
                let alignment = (rows == 3 ? 4 : rows) * scalar
                let size = dimensions.count == 2 ? dimensions[0] * alignment : rows * scalar
                return (alignment, size)
            }
            guard let members = records[name], !members.isEmpty else {
                throw MetalShaderError("WGSL: invalid immediate type '\(name)'")
            }
            var size: UInt32 = 0
            var alignment: UInt32 = 1
            for member in members {
                var field = try layout(member.type, depth: depth + 1, maximum: maximum)
                if let requested = member.attributes["align"] {
                    guard let n = integer(requested), n >= field.alignment, n <= maximum, n.nonzeroBitCount == 1 else {
                        throw MetalShaderError("WGSL: invalid immediate member alignment")
                    }
                    field.alignment = n
                }
                if let requested = member.attributes["size"] {
                    guard let n = integer(requested), n >= field.size, n <= maximum else {
                        throw MetalShaderError("WGSL: invalid immediate member size")
                    }
                    field.size = n
                }
                size = round(size, to: field.alignment) + field.size
                guard size <= maximum else { throw MetalShaderError("Immediate structure exceeds \(maximum) bytes") }
                alignment = max(alignment, field.alignment)
            }
            return (alignment, round(size, to: alignment))
        }
    }
}
