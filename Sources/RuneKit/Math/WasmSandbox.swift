import Foundation
import Rune
import RunePerf
#if os(WASI) && canImport(CRuneMathEmbedded)
import CRuneMathEmbedded
#endif

/// Pure-Swift WebAssembly 1.0 (+ sign-extension, saturating truncations, bulk memory)
/// sandboxed interpreter for `ratex-math.wasm` (`crates/rune-kit/src/math/sandbox.rs`).
///
/// - Pre-decodes every function once on module load into a flat 16-byte instruction array with
///   compiled control flow (zero runtime control stack) and pre-computed max frame stack height.
/// - Executes with an iterative call-frame stack and flat `UInt64` value/local stack so even
///   debug builds run real LaTeX formulas well within the 250 ms budget.
/// - Enforces all upstream host limits outside the guest: 16 KiB input cap, 40M instruction fuel,
///   16 MiB linear memory, 8 MiB healthy-instance recycle threshold, 256 call recursion depth,
///   512 KiB value stack height, 4 MiB wasm inflate cap, and 250 ms wall-clock deadline.
internal enum WasmSandboxLimits: Sendable {
    internal static let maxInputBytes = 16 * 1024
    internal static let fuelBudget: UInt64 = 40_000_000
    internal static let maxLinearMemory = 16 * 1024 * 1024
    internal static let recycleMemoryBytes = 8 * 1024 * 1024
    internal static let maxRecursionDepth = 256
    internal static let maxStackHeight = 512 * 1024
    internal static let maxWasmInflateBytes = 4 * 1024 * 1024
    internal static let maxTableElements = 1024
    internal static let wallDeadlineSeconds: Double = 0.250
    internal static let maxQueuedJobs = 64
    internal static let pageSize = 65_536
}

// MARK: - Bundle Resource Lookup

internal enum MathResources: Sendable {
    internal static func loadResource(name: String, ext: String) -> [UInt8]? {
        #if os(WASI)
        guard ext == "deflate" else { return nil }
        if MathBrowserWorker.reactor.enabled {
            let asset = MathWebAsset.allCases.first { $0.file == name + ".deflate" }
            return asset.flatMap { MathBrowserWorker.reactor.assets.bytes($0) }
        }
        #endif
        #if os(WASI) && RUNE_BROWSER_ASSETS
        return nil
        #elseif os(WASI) && canImport(CRuneMathEmbedded)
        let data: UnsafePointer<UInt8>?
        var length = 0
        switch name {
        case "ratex-math.wasm": data = rune_ratex_deflate(&length)
        case "katex-fonts.pack": data = rune_katex_deflate(&length)
        default: return nil
        }
        guard let data else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: length))
        #else
        #if os(macOS)
        let resources = Bundle.installedModule("RuneKit", fallback: .module)
        #else
        let resources = Bundle.module
        #endif
        let candidates: [URL?] = [
            resources.url(forResource: name, withExtension: ext, subdirectory: "Resources/Math"),
            resources.url(forResource: name, withExtension: ext, subdirectory: "Math"),
            resources.resourceURL.map { $0.appendingPathComponent("Resources/Math/\(name).\(ext)") },
            resources.resourceURL.map { $0.appendingPathComponent("Math/\(name).\(ext)") },
            resources.url(forResource: name, withExtension: ext),
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url) {
                return Array(data)
            }
        }
        return nil
        #endif
    }
}

// MARK: - Compiled Wasm Representation

internal enum WasmTrap: Error, Sendable, Equatable {
    case unreachable
    case divisionByZero
    case integerOverflow
    case invalidConversionToInteger
    case outOfBoundsMemory
    case undefinedTableElement
    case uninitializedTableElement
    case indirectCallTypeMismatch
    case callStackExhausted
    case outOfFuel
    case malformedModule
}

private struct WasmFuncType: Equatable, Hashable, Sendable {
    var params: [UInt8]
    var results: [UInt8]
}

private struct WasmInst: Sendable {
    var op: UInt8
    var aux: UInt8
    var height: UInt16
    var a: UInt32
    var imm: UInt64
}

private struct WasmBranchTarget: Sendable {
    var targetPC: UInt32
    var height: UInt16
    var arity: UInt8
    var isReturn: Bool
}

private struct WasmCompiledFunc: Sendable {
    var canonicalTypeId: UInt32
    var paramCount: Int
    var resultCount: Int
    var localCount: Int
    var nonParamLocalCount: Int
    var maxStackDepth: Int
    var code: [WasmInst]
    var brTables: [WasmBranchTarget]
}

private struct WasmGlobalDef: Sendable {
    var valType: UInt8
    var mutable: Bool
    var initValue: UInt64
}

private struct WasmElemSegment: Sendable {
    var offset: Int
    var funcIndices: [UInt32]
}

private struct WasmDataSegment: Sendable {
    var offset: Int
    var bytes: [UInt8]
}

private enum WasmOp {
    static let unreachable: UInt8 = 0x00
    static let br: UInt8 = 0x0C
    static let brIf: UInt8 = 0x0D
    static let brTable: UInt8 = 0x0E
    static let ret: UInt8 = 0x0F
    static let call: UInt8 = 0x10
    static let callIndirect: UInt8 = 0x11
    static let drop: UInt8 = 0x1A
    static let select: UInt8 = 0x1B
    static let localGet: UInt8 = 0x20
    static let localSet: UInt8 = 0x21
    static let localTee: UInt8 = 0x22
    static let globalGet: UInt8 = 0x23
    static let globalSet: UInt8 = 0x24
    static let i32Load: UInt8 = 0x28
    static let i64Load: UInt8 = 0x29
    static let f32Load: UInt8 = 0x2A
    static let f64Load: UInt8 = 0x2B
    static let i32Load8S: UInt8 = 0x2C
    static let i32Load8U: UInt8 = 0x2D
    static let i32Load16S: UInt8 = 0x2E
    static let i32Load16U: UInt8 = 0x2F
    static let i64Load8S: UInt8 = 0x30
    static let i64Load8U: UInt8 = 0x31
    static let i64Load16S: UInt8 = 0x32
    static let i64Load16U: UInt8 = 0x33
    static let i64Load32S: UInt8 = 0x34
    static let i64Load32U: UInt8 = 0x35
    static let i32Store: UInt8 = 0x36
    static let i64Store: UInt8 = 0x37
    static let f32Store: UInt8 = 0x38
    static let f64Store: UInt8 = 0x39
    static let i32Store8: UInt8 = 0x3A
    static let i32Store16: UInt8 = 0x3B
    static let i64Store8: UInt8 = 0x3C
    static let i64Store16: UInt8 = 0x3D
    static let i64Store32: UInt8 = 0x3E
    static let memorySize: UInt8 = 0x3F
    static let memoryGrow: UInt8 = 0x40
    static let constVal: UInt8 = 0x41 // Unified i32/i64/f32/f64 const

    // Extended 0xFC ops remapped into 0xC5..0xCE
    static let i32TruncSatF32S: UInt8 = 0xC5
    static let i32TruncSatF32U: UInt8 = 0xC6
    static let i32TruncSatF64S: UInt8 = 0xC7
    static let i32TruncSatF64U: UInt8 = 0xC8
    static let i64TruncSatF32S: UInt8 = 0xC9
    static let i64TruncSatF32U: UInt8 = 0xCA
    static let i64TruncSatF64S: UInt8 = 0xCB
    static let i64TruncSatF64U: UInt8 = 0xCC
    static let memoryCopy: UInt8 = 0xCD
    static let memoryFill: UInt8 = 0xCE

    // Synthetic compiled control/fuel ops
    static let brIfZero: UInt8 = 0xD0
    static let jump: UInt8 = 0xD1
    static let returnIf: UInt8 = 0xD2
    static let fuelCheck: UInt8 = 0xD3
}

// MARK: - Module Decoder & Compiler

internal final class WasmModule: @unchecked Sendable {
    fileprivate let types: [WasmFuncType]
    fileprivate let canonicalTypeIds: [UInt32]
    fileprivate typealias FunctionInfo = (
        canon: UInt32, params: Int, nonParams: Int, locals: Int,
        maxStack: Int, codeOff: Int, brOff: Int
    )
    // The decoded module owns the immutable instruction and branch arrays.
    // Each instance borrows them for its lifetime and owns isolated linear memory.
    fileprivate let codeStorage: UnsafeMutablePointer<WasmInst>
    fileprivate let brTableStorage: UnsafeMutablePointer<WasmBranchTarget>
    fileprivate let fnMeta: [FunctionInfo]
    fileprivate let lease: MemoryLease
    fileprivate let tableMin: Int
    fileprivate let tableMax: Int
    fileprivate let memoryMinPages: Int
    fileprivate let memoryMaxPages: Int
    fileprivate let hasMemory: Bool
    fileprivate let globals: [WasmGlobalDef]
    fileprivate let funcExports: [String: Int]
    fileprivate let memoryExportName: String?
    fileprivate let startFunc: Int?
    fileprivate let elements: [WasmElemSegment]
    fileprivate let dataSegments: [WasmDataSegment]

    internal init(bytes: [UInt8]) throws {
        var r = WasmReader(bytes: bytes)
        guard bytes.count >= 8,
              bytes[0] == 0x00, bytes[1] == 0x61, bytes[2] == 0x73, bytes[3] == 0x6D,
              bytes[4] == 0x01, bytes[5] == 0x00, bytes[6] == 0x00, bytes[7] == 0x00
        else {
            throw WasmTrap.malformedModule
        }
        r.pos = 8

        var types: [WasmFuncType] = []
        var funcTypeIndices: [UInt32] = []
        var tableMin = 0
        var tableMax = 0
        var memoryMinPages = 0
        var memoryMaxPages = WasmSandboxLimits.maxLinearMemory / WasmSandboxLimits.pageSize
        var hasMemory = false
        var globals: [WasmGlobalDef] = []
        var funcExports: [String: Int] = [:]
        var memoryExportName: String? = nil
        var startFunc: Int? = nil
        var elements: [WasmElemSegment] = []
        var dataSegments: [WasmDataSegment] = []
        var codeSectionRange: Range<Int>? = nil

        while r.pos < bytes.count {
            let secId = try r.u8()
            let secLen = Int(try r.uleb32())
            guard r.pos + secLen <= bytes.count else { throw WasmTrap.malformedModule }
            let secEnd = r.pos + secLen

            switch secId {
            case 0: // custom
                r.pos = secEnd

            case 1: // type
                let count = Int(try r.uleb32())
                types.reserveCapacity(count)
                for _ in 0..<count {
                    guard try r.u8() == 0x60 else { throw WasmTrap.malformedModule }
                    let pCount = Int(try r.uleb32())
                    var params: [UInt8] = []
                    params.reserveCapacity(pCount)
                    for _ in 0..<pCount { params.append(try r.u8()) }
                    let rCount = Int(try r.uleb32())
                    var results: [UInt8] = []
                    results.reserveCapacity(rCount)
                    for _ in 0..<rCount { results.append(try r.u8()) }
                    types.append(WasmFuncType(params: params, results: results))
                }

            case 2: // import (sandbox forbids host imports)
                let count = Int(try r.uleb32())
                guard count == 0 else { throw WasmTrap.malformedModule }

            case 3: // function
                let count = Int(try r.uleb32())
                funcTypeIndices.reserveCapacity(count)
                for _ in 0..<count {
                    let ti = try r.uleb32()
                    guard Int(ti) < types.count else { throw WasmTrap.malformedModule }
                    funcTypeIndices.append(ti)
                }

            case 4: // table
                let count = Int(try r.uleb32())
                guard count <= 1 else { throw WasmTrap.malformedModule }
                if count == 1 {
                    let elemType = try r.u8()
                    guard elemType == 0x70 else { throw WasmTrap.malformedModule }
                    let flags = try r.u8()
                    let mn = Int(try r.uleb32())
                    let mx: Int
                    if (flags & 1) != 0 {
                        mx = Int(try r.uleb32())
                    } else {
                        mx = WasmSandboxLimits.maxTableElements
                    }
                    guard mn <= WasmSandboxLimits.maxTableElements else { throw WasmTrap.malformedModule }
                    tableMin = mn
                    tableMax = min(mx, WasmSandboxLimits.maxTableElements)
                }

            case 5: // memory
                let count = Int(try r.uleb32())
                guard count <= 1 else { throw WasmTrap.malformedModule }
                if count == 1 {
                    hasMemory = true
                    let flags = try r.u8()
                    let mn = Int(try r.uleb32())
                    let hostMaxPages = WasmSandboxLimits.maxLinearMemory / WasmSandboxLimits.pageSize
                    let mx: Int
                    if (flags & 1) != 0 {
                        mx = Int(try r.uleb32())
                    } else {
                        mx = hostMaxPages
                    }
                    guard mn <= hostMaxPages else { throw WasmTrap.malformedModule }
                    memoryMinPages = mn
                    memoryMaxPages = min(mx, hostMaxPages)
                }

            case 6: // global
                let count = Int(try r.uleb32())
                globals.reserveCapacity(count)
                for _ in 0..<count {
                    let vt = try r.u8()
                    let mutByte = try r.u8()
                    guard mutByte == 0 || mutByte == 1 else { throw WasmTrap.malformedModule }
                    let initVal = try r.readConstExpr(globals: globals)
                    globals.append(WasmGlobalDef(valType: vt, mutable: mutByte == 1, initValue: initVal))
                }

            case 7: // export
                let count = Int(try r.uleb32())
                for _ in 0..<count {
                    let nameLen = Int(try r.uleb32())
                    let nameBytes = try r.take(nameLen)
                    let name = String(decoding: nameBytes, as: UTF8.self)
                    let kind = try r.u8()
                    let idx = Int(try r.uleb32())
                    switch kind {
                    case 0: funcExports[name] = idx
                    case 2:
                        if idx == 0 { memoryExportName = name }
                    default: break
                    }
                }

            case 8: // start
                startFunc = Int(try r.uleb32())

            case 9: // element
                let count = Int(try r.uleb32())
                elements.reserveCapacity(count)
                for _ in 0..<count {
                    let flags = try r.uleb32()
                    guard flags == 0 else { throw WasmTrap.malformedModule }
                    let offset = Int(Int32(bitPattern: UInt32(truncatingIfNeeded: try r.readConstExpr(globals: globals))))
                    guard offset >= 0 else { throw WasmTrap.malformedModule }
                    let eCount = Int(try r.uleb32())
                    var indices: [UInt32] = []
                    indices.reserveCapacity(eCount)
                    for _ in 0..<eCount {
                        indices.append(try r.uleb32())
                    }
                    elements.append(WasmElemSegment(offset: offset, funcIndices: indices))
                }

            case 10: // code
                codeSectionRange = r.pos..<secEnd
                r.pos = secEnd

            case 11: // data
                let count = Int(try r.uleb32())
                dataSegments.reserveCapacity(count)
                for _ in 0..<count {
                    let flags = try r.uleb32()
                    guard flags == 0 else { throw WasmTrap.malformedModule }
                    let offset = Int(Int32(bitPattern: UInt32(truncatingIfNeeded: try r.readConstExpr(globals: globals))))
                    guard offset >= 0 else { throw WasmTrap.malformedModule }
                    let dLen = Int(try r.uleb32())
                    let segBytes = Array(try r.take(dLen))
                    dataSegments.append(WasmDataSegment(offset: offset, bytes: segBytes))
                }

            case 12: // data count
                _ = try r.uleb32()

            default:
                throw WasmTrap.malformedModule
            }

            guard r.pos == secEnd else { throw WasmTrap.malformedModule }
        }

        // Canonicalize function types structurally for O(1) call_indirect type checks.
        var canonMap: [WasmFuncType: UInt32] = [:]
        var canonicalTypeIds: [UInt32] = []
        canonicalTypeIds.reserveCapacity(types.count)
        var nextCanonId: UInt32 = 0
        for ty in types {
            if let existing = canonMap[ty] {
                canonicalTypeIds.append(existing)
            } else {
                canonMap[ty] = nextCanonId
                canonicalTypeIds.append(nextCanonId)
                nextCanonId += 1
            }
        }

        // Decode & compile all functions.
        var functions: [WasmCompiledFunc] = []
        if let range = codeSectionRange {
            var cr = WasmReader(bytes: bytes)
            cr.pos = range.lowerBound
            let bodyCount = Int(try cr.uleb32())
            guard bodyCount == funcTypeIndices.count else { throw WasmTrap.malformedModule }
            functions.reserveCapacity(bodyCount)
            for i in 0..<bodyCount {
                let bodySize = Int(try cr.uleb32())
                guard cr.pos + bodySize <= range.upperBound else { throw WasmTrap.malformedModule }
                let bodyEnd = cr.pos + bodySize
                let compiled = try WasmModule.compileFunction(
                    reader: &cr,
                    bodyEnd: bodyEnd,
                    typeIndex: funcTypeIndices[i],
                    types: types,
                    canonicalTypeIds: canonicalTypeIds,
                    funcTypeIndices: funcTypeIndices,
                    globalsCount: globals.count
                )
                guard cr.pos == bodyEnd else { throw WasmTrap.malformedModule }
                functions.append(compiled)
            }
            guard cr.pos == range.upperBound else { throw WasmTrap.malformedModule }
        } else {
            guard funcTypeIndices.isEmpty else { throw WasmTrap.malformedModule }
        }

        self.types = types
        self.canonicalTypeIds = canonicalTypeIds
        self.tableMin = tableMin
        self.tableMax = tableMax
        self.memoryMinPages = memoryMinPages
        self.memoryMaxPages = memoryMaxPages
        self.hasMemory = hasMemory
        self.globals = globals
        self.funcExports = funcExports
        self.memoryExportName = memoryExportName
        self.startFunc = startFunc
        self.elements = elements
        self.dataSegments = dataSegments
        // Flatten all function code and branch tables once per module for fast raw-pointer indexing.
        var totalInsts = 0
        var totalBr = 0
        var metadata: [FunctionInfo] = []
        metadata.reserveCapacity(functions.count)
        for fn in functions {
            metadata.append((
                fn.canonicalTypeId, fn.paramCount, fn.nonParamLocalCount, fn.localCount,
                fn.maxStackDepth, totalInsts, totalBr
            ))
            totalInsts += fn.code.count
            totalBr += fn.brTables.count
        }
        fnMeta = metadata
        let cPtr = UnsafeMutablePointer<WasmInst>.allocate(capacity: max(totalInsts, 1))
        let bPtr = UnsafeMutablePointer<WasmBranchTarget>.allocate(capacity: max(totalBr, 1))
        var ci = 0
        var bi = 0
        for fn in functions {
            fn.code.withUnsafeBufferPointer { source in
                if let ptr = source.baseAddress {
                    cPtr.advanced(by: ci).initialize(from: ptr, count: source.count)
                }
                ci += source.count
            }
            fn.brTables.withUnsafeBufferPointer { source in
                if let ptr = source.baseAddress {
                    bPtr.advanced(by: bi).initialize(from: ptr, count: source.count)
                }
                bi += source.count
            }
        }
        self.codeStorage = cPtr
        self.brTableStorage = bPtr


        let instructions = max(totalInsts, 1) * MemoryLayout<WasmInst>.stride
        let branches = max(totalBr, 1) * MemoryLayout<WasmBranchTarget>.stride
        let tables = metadata.capacity * MemoryLayout<FunctionInfo>.stride
        let data = dataSegments.reduce(0) { $0 + $1.bytes.capacity }
        let elementBytes = elements.reduce(0) { $0 + $1.funcIndices.capacity * MemoryLayout<UInt32>.stride }
        let signatures = types.reduce(0) { $0 + $1.params.capacity + $1.results.capacity }
        let fixed = globals.capacity * MemoryLayout<WasmGlobalDef>.stride
            + types.capacity * MemoryLayout<WasmFuncType>.stride
            + canonicalTypeIds.capacity * MemoryLayout<UInt32>.stride
        lease = MathCacheLimits.gauge.track(Int64(instructions + branches + tables + data + elementBytes + signatures + fixed))
    }

    deinit {
        codeStorage.deallocate()
        brTableStorage.deallocate()
    }

    private enum ControlKind {
        case function
        case block
        case loop
        case ifBlock
    }

    private struct ControlFrame {
        var kind: ControlKind
        var startPC: Int
        var elseJumpPC: Int?
        var entryHeight: Int
        var paramCount: Int
        var resultCount: Int
        var outerUnreachable: Bool
        var unreachable: Bool
        var endPatches: [Int]
        var tablePatches: [Int]
    }

    private static func compileFunction(
        reader r: inout WasmReader,
        bodyEnd: Int,
        typeIndex: UInt32,
        types: [WasmFuncType],
        canonicalTypeIds: [UInt32],
        funcTypeIndices: [UInt32],
        globalsCount: Int
    ) throws -> WasmCompiledFunc {
        let fnType = types[Int(typeIndex)]
        let paramCount = fnType.params.count
        let resultCount = fnType.results.count

        let localDeclCount = Int(try r.uleb32())
        var nonParamLocals = 0
        for _ in 0..<localDeclCount {
            let n = Int(try r.uleb32())
            _ = try r.u8() // valtype
            let (next, ov) = nonParamLocals.addingReportingOverflow(n)
            guard !ov && next <= 65_535 else { throw WasmTrap.malformedModule }
            nonParamLocals = next
        }
        let totalLocals = paramCount + nonParamLocals

        var code: [WasmInst] = []
        var brTables: [WasmBranchTarget] = []
        var controlStack: [ControlFrame] = [
            ControlFrame(
                kind: .function,
                startPC: 0,
                elseJumpPC: nil,
                entryHeight: 0,
                paramCount: 0,
                resultCount: resultCount,
                outerUnreachable: false,
                unreachable: false,
                endPatches: [],
                tablePatches: []
            ),
        ]

        var stackHeight = 0
        var maxStackDepth = resultCount

        // Basic-block fuel tracking.
        var fuelPC: Int? = 0
        var blockFuel: UInt64 = 0
        code.append(WasmInst(op: WasmOp.fuelCheck, aux: 0, height: 0, a: 0, imm: 0))

        func closeFuelBlock() {
            if let fpc = fuelPC {
                code[fpc].imm = blockFuel
                fuelPC = nil
                blockFuel = 0
            }
        }

        func openFuelBlock() {
            closeFuelBlock()
            fuelPC = code.count
            blockFuel = 0
            code.append(WasmInst(op: WasmOp.fuelCheck, aux: 0, height: 0, a: 0, imm: 0))
        }

        @inline(__always)
        func pop(_ n: Int) throws {
            stackHeight -= n
            if stackHeight < 0 { throw WasmTrap.malformedModule }
        }

        @inline(__always)
        func push(_ n: Int) throws {
            stackHeight += n
            if stackHeight > maxStackDepth {
                maxStackDepth = stackHeight
            }
            if maxStackDepth > 65_535 { throw WasmTrap.malformedModule }
        }

        func readBlockType() throws -> (Int, Int) {
            guard r.pos < bodyEnd else { throw WasmTrap.malformedModule }
            let b = r.bytes[r.pos]
            if b == 0x40 {
                r.pos += 1
                return (0, 0)
            }
            if b == 0x7F || b == 0x7E || b == 0x7D || b == 0x7C {
                r.pos += 1
                return (0, 1)
            }
            let ti = Int(try r.sleb32())
            guard ti >= 0 && ti < types.count else { throw WasmTrap.malformedModule }
            return (types[ti].params.count, types[ti].results.count)
        }

        while r.pos < bodyEnd {
            let op = try r.u8()
            let topIdx = controlStack.count - 1
            let isUnreachable = controlStack[topIdx].unreachable

            if !isUnreachable {
                blockFuel &+= 1
            }

            switch op {
            case 0x00: // unreachable
                if !isUnreachable {
                    closeFuelBlock()
                    code.append(WasmInst(op: WasmOp.unreachable, aux: 0, height: 0, a: 0, imm: 0))
                    controlStack[topIdx].unreachable = true
                }

            case 0x01: // nop
                break

            case 0x02: // block
                let (p, res) = try readBlockType()
                if !isUnreachable {
                    try pop(p)
                    let entryH = stackHeight
                    try push(p)
                    controlStack.append(ControlFrame(
                        kind: .block,
                        startPC: code.count,
                        elseJumpPC: nil,
                        entryHeight: entryH,
                        paramCount: p,
                        resultCount: res,
                        outerUnreachable: false,
                        unreachable: false,
                        endPatches: [],
                        tablePatches: []
                    ))
                } else {
                    controlStack.append(ControlFrame(
                        kind: .block,
                        startPC: code.count,
                        elseJumpPC: nil,
                        entryHeight: stackHeight,
                        paramCount: p,
                        resultCount: res,
                        outerUnreachable: true,
                        unreachable: true,
                        endPatches: [],
                        tablePatches: []
                    ))
                }

            case 0x03: // loop
                let (p, res) = try readBlockType()
                if !isUnreachable {
                    try pop(p)
                    let entryH = stackHeight
                    try push(p)
                    openFuelBlock()
                    let loopPC = fuelPC!
                    controlStack.append(ControlFrame(
                        kind: .loop,
                        startPC: loopPC,
                        elseJumpPC: nil,
                        entryHeight: entryH,
                        paramCount: p,
                        resultCount: res,
                        outerUnreachable: false,
                        unreachable: false,
                        endPatches: [],
                        tablePatches: []
                    ))
                } else {
                    controlStack.append(ControlFrame(
                        kind: .loop,
                        startPC: code.count,
                        elseJumpPC: nil,
                        entryHeight: stackHeight,
                        paramCount: p,
                        resultCount: res,
                        outerUnreachable: true,
                        unreachable: true,
                        endPatches: [],
                        tablePatches: []
                    ))
                }

            case 0x04: // if
                let (p, res) = try readBlockType()
                if !isUnreachable {
                    try pop(1 + p)
                    let entryH = stackHeight
                    try push(p)
                    closeFuelBlock()
                    let ifPC = code.count
                    code.append(WasmInst(op: WasmOp.brIfZero, aux: 0, height: 0, a: 0, imm: 0))
                    openFuelBlock()
                    controlStack.append(ControlFrame(
                        kind: .ifBlock,
                        startPC: ifPC,
                        elseJumpPC: nil,
                        entryHeight: entryH,
                        paramCount: p,
                        resultCount: res,
                        outerUnreachable: false,
                        unreachable: false,
                        endPatches: [],
                        tablePatches: []
                    ))
                } else {
                    controlStack.append(ControlFrame(
                        kind: .ifBlock,
                        startPC: code.count,
                        elseJumpPC: nil,
                        entryHeight: stackHeight,
                        paramCount: p,
                        resultCount: res,
                        outerUnreachable: true,
                        unreachable: true,
                        endPatches: [],
                        tablePatches: []
                    ))
                }

            case 0x05: // else
                guard controlStack[topIdx].kind == .ifBlock && controlStack[topIdx].elseJumpPC == nil else {
                    throw WasmTrap.malformedModule
                }
                if !controlStack[topIdx].outerUnreachable {
                    if !isUnreachable {
                        closeFuelBlock()
                        let jumpPC = code.count
                        code.append(WasmInst(op: WasmOp.jump, aux: 0, height: 0, a: 0, imm: 0))
                        controlStack[topIdx].elseJumpPC = jumpPC
                        controlStack[topIdx].endPatches.append(jumpPC)
                    } else {
                        controlStack[topIdx].elseJumpPC = -1
                    }
                    let elsePC = code.count
                    code[controlStack[topIdx].startPC].a = UInt32(elsePC)
                    stackHeight = controlStack[topIdx].entryHeight + controlStack[topIdx].paramCount
                    controlStack[topIdx].unreachable = false
                    openFuelBlock()
                } else {
                    controlStack[topIdx].elseJumpPC = -1
                }

            case 0x0B: // end
                let frame = controlStack.removeLast()
                closeFuelBlock()
                if controlStack.isEmpty {
                    let retPC = code.count
                    code.append(WasmInst(op: WasmOp.ret, aux: UInt8(frame.resultCount), height: 0, a: 0, imm: 0))
                    for pc in frame.endPatches { code[pc].a = UInt32(retPC) }
                    for ti in frame.tablePatches { brTables[ti].targetPC = UInt32(retPC) }
                } else if !frame.outerUnreachable {
                    let endPC = code.count
                    if frame.kind == .ifBlock && frame.elseJumpPC == nil {
                        code[frame.startPC].a = UInt32(endPC)
                    }
                    for pc in frame.endPatches { code[pc].a = UInt32(endPC) }
                    for ti in frame.tablePatches { brTables[ti].targetPC = UInt32(endPC) }
                    stackHeight = frame.entryHeight + frame.resultCount
                    if stackHeight > maxStackDepth { maxStackDepth = stackHeight }
                    openFuelBlock()
                }

            case 0x0C: // br
                let depth = Int(try r.uleb32())
                if !isUnreachable {
                    let targetIdx = controlStack.count - 1 - depth
                    guard targetIdx >= 0 else { throw WasmTrap.malformedModule }
                    closeFuelBlock()
                    let target = controlStack[targetIdx]
                    if target.kind == .function {
                        code.append(WasmInst(op: WasmOp.ret, aux: UInt8(target.resultCount), height: 0, a: 0, imm: 0))
                    } else if target.kind == .loop {
                        code.append(WasmInst(
                            op: WasmOp.br,
                            aux: UInt8(target.paramCount),
                            height: UInt16(target.entryHeight),
                            a: UInt32(target.startPC),
                            imm: 0
                        ))
                    } else {
                        let pc = code.count
                        code.append(WasmInst(
                            op: WasmOp.br,
                            aux: UInt8(target.resultCount),
                            height: UInt16(target.entryHeight),
                            a: 0,
                            imm: 0
                        ))
                        controlStack[targetIdx].endPatches.append(pc)
                    }
                    controlStack[topIdx].unreachable = true
                }

            case 0x0D: // br_if
                let depth = Int(try r.uleb32())
                if !isUnreachable {
                    try pop(1)
                    let targetIdx = controlStack.count - 1 - depth
                    guard targetIdx >= 0 else { throw WasmTrap.malformedModule }
                    closeFuelBlock()
                    let target = controlStack[targetIdx]
                    if target.kind == .function {
                        code.append(WasmInst(op: WasmOp.returnIf, aux: UInt8(target.resultCount), height: 0, a: 0, imm: 0))
                    } else if target.kind == .loop {
                        code.append(WasmInst(
                            op: WasmOp.brIf,
                            aux: UInt8(target.paramCount),
                            height: UInt16(target.entryHeight),
                            a: UInt32(target.startPC),
                            imm: 0
                        ))
                    } else {
                        let pc = code.count
                        code.append(WasmInst(
                            op: WasmOp.brIf,
                            aux: UInt8(target.resultCount),
                            height: UInt16(target.entryHeight),
                            a: 0,
                            imm: 0
                        ))
                        controlStack[targetIdx].endPatches.append(pc)
                    }
                    openFuelBlock()
                }

            case 0x0E: // br_table
                let count = Int(try r.uleb32())
                var depths: [Int] = []
                depths.reserveCapacity(count + 1)
                for _ in 0...count {
                    depths.append(Int(try r.uleb32()))
                }
                if !isUnreachable {
                    try pop(1)
                    closeFuelBlock()
                    let tableStart = brTables.count
                    for d in depths {
                        let targetIdx = controlStack.count - 1 - d
                        guard targetIdx >= 0 else { throw WasmTrap.malformedModule }
                        let target = controlStack[targetIdx]
                        if target.kind == .function {
                            brTables.append(WasmBranchTarget(
                                targetPC: 0,
                                height: 0,
                                arity: UInt8(target.resultCount),
                                isReturn: true
                            ))
                        } else if target.kind == .loop {
                            brTables.append(WasmBranchTarget(
                                targetPC: UInt32(target.startPC),
                                height: UInt16(target.entryHeight),
                                arity: UInt8(target.paramCount),
                                isReturn: false
                            ))
                        } else {
                            let ti = brTables.count
                            brTables.append(WasmBranchTarget(
                                targetPC: 0,
                                height: UInt16(target.entryHeight),
                                arity: UInt8(target.resultCount),
                                isReturn: false
                            ))
                            controlStack[targetIdx].tablePatches.append(ti)
                        }
                    }
                    code.append(WasmInst(
                        op: WasmOp.brTable,
                        aux: 0,
                        height: 0,
                        a: UInt32(tableStart),
                        imm: UInt64(count)
                    ))
                    controlStack[topIdx].unreachable = true
                }

            case 0x0F: // return
                if !isUnreachable {
                    closeFuelBlock()
                    code.append(WasmInst(op: WasmOp.ret, aux: UInt8(resultCount), height: 0, a: 0, imm: 0))
                    controlStack[topIdx].unreachable = true
                }

            case 0x10: // call
                let calleeIdx = Int(try r.uleb32())
                guard calleeIdx < funcTypeIndices.count else { throw WasmTrap.malformedModule }
                if !isUnreachable {
                    let cType = types[Int(funcTypeIndices[calleeIdx])]
                    try pop(cType.params.count)
                    try push(cType.results.count)
                    closeFuelBlock()
                    code.append(WasmInst(op: WasmOp.call, aux: 0, height: 0, a: UInt32(calleeIdx), imm: 0))
                    openFuelBlock()
                }

            case 0x11: // call_indirect
                let ti = Int(try r.uleb32())
                let tableIdx = try r.uleb32()
                guard ti < types.count && tableIdx == 0 else { throw WasmTrap.malformedModule }
                if !isUnreachable {
                    let cType = types[ti]
                    try pop(1 + cType.params.count)
                    try push(cType.results.count)
                    closeFuelBlock()
                    code.append(WasmInst(
                        op: WasmOp.callIndirect,
                        aux: 0,
                        height: 0,
                        a: canonicalTypeIds[ti],
                        imm: 0
                    ))
                    openFuelBlock()
                }

            case 0x1A: // drop
                if !isUnreachable {
                    try pop(1)
                    code.append(WasmInst(op: WasmOp.drop, aux: 0, height: 0, a: 0, imm: 0))
                }

            case 0x1B: // select
                if !isUnreachable {
                    try pop(2)
                    code.append(WasmInst(op: WasmOp.select, aux: 0, height: 0, a: 0, imm: 0))
                }

            case 0x20: // local.get
                let idx = Int(try r.uleb32())
                guard idx < totalLocals else { throw WasmTrap.malformedModule }
                if !isUnreachable {
                    try push(1)
                    code.append(WasmInst(op: WasmOp.localGet, aux: 0, height: 0, a: UInt32(idx), imm: 0))
                }

            case 0x21: // local.set
                let idx = Int(try r.uleb32())
                guard idx < totalLocals else { throw WasmTrap.malformedModule }
                if !isUnreachable {
                    try pop(1)
                    code.append(WasmInst(op: WasmOp.localSet, aux: 0, height: 0, a: UInt32(idx), imm: 0))
                }

            case 0x22: // local.tee
                let idx = Int(try r.uleb32())
                guard idx < totalLocals else { throw WasmTrap.malformedModule }
                if !isUnreachable {
                    guard stackHeight >= 1 else { throw WasmTrap.malformedModule }
                    code.append(WasmInst(op: WasmOp.localTee, aux: 0, height: 0, a: UInt32(idx), imm: 0))
                }

            case 0x23: // global.get
                let idx = Int(try r.uleb32())
                guard idx < globalsCount else { throw WasmTrap.malformedModule }
                if !isUnreachable {
                    try push(1)
                    code.append(WasmInst(op: WasmOp.globalGet, aux: 0, height: 0, a: UInt32(idx), imm: 0))
                }

            case 0x24: // global.set
                let idx = Int(try r.uleb32())
                guard idx < globalsCount else { throw WasmTrap.malformedModule }
                if !isUnreachable {
                    try pop(1)
                    code.append(WasmInst(op: WasmOp.globalSet, aux: 0, height: 0, a: UInt32(idx), imm: 0))
                }

            case 0x28...0x35: // loads
                _ = try r.uleb32() // align
                let offset = try r.uleb32()
                if !isUnreachable {
                    guard stackHeight >= 1 else { throw WasmTrap.malformedModule }
                    code.append(WasmInst(op: op, aux: 0, height: 0, a: offset, imm: 0))
                }

            case 0x36...0x3E: // stores
                _ = try r.uleb32() // align
                let offset = try r.uleb32()
                if !isUnreachable {
                    try pop(2)
                    code.append(WasmInst(op: op, aux: 0, height: 0, a: offset, imm: 0))
                }

            case 0x3F: // memory.size
                let memIdx = try r.uleb32()
                guard memIdx == 0 else { throw WasmTrap.malformedModule }
                if !isUnreachable {
                    try push(1)
                    code.append(WasmInst(op: WasmOp.memorySize, aux: 0, height: 0, a: 0, imm: 0))
                }

            case 0x40: // memory.grow
                let memIdx = try r.uleb32()
                guard memIdx == 0 else { throw WasmTrap.malformedModule }
                if !isUnreachable {
                    guard stackHeight >= 1 else { throw WasmTrap.malformedModule }
                    code.append(WasmInst(op: WasmOp.memoryGrow, aux: 0, height: 0, a: 0, imm: 0))
                }

            case 0x41: // i32.const
                let v = UInt32(bitPattern: try r.sleb32())
                if !isUnreachable {
                    try push(1)
                    code.append(WasmInst(op: WasmOp.constVal, aux: 0, height: 0, a: 0, imm: UInt64(v)))
                }

            case 0x42: // i64.const
                let v = UInt64(bitPattern: try r.sleb64())
                if !isUnreachable {
                    try push(1)
                    code.append(WasmInst(op: WasmOp.constVal, aux: 0, height: 0, a: 0, imm: v))
                }

            case 0x43: // f32.const
                let v = try r.u32LE()
                if !isUnreachable {
                    try push(1)
                    code.append(WasmInst(op: WasmOp.constVal, aux: 0, height: 0, a: 0, imm: UInt64(v)))
                }

            case 0x44: // f64.const
                let v = try r.u64LE()
                if !isUnreachable {
                    try push(1)
                    code.append(WasmInst(op: WasmOp.constVal, aux: 0, height: 0, a: 0, imm: v))
                }

            case 0x45, 0x50,
                 0x67...0x69, 0x79...0x7B,
                 0x8B...0x91, 0x99...0x9F,
                 0xA7...0xBB,
                 0xC0...0xC4: // unary numeric / conversion / sign-ext
                if !isUnreachable {
                    guard stackHeight >= 1 else { throw WasmTrap.malformedModule }
                    code.append(WasmInst(op: op, aux: 0, height: 0, a: 0, imm: 0))
                }

            case 0xBC...0xBF: // reinterpret (no-op on bit-pattern stack; already counted in fuel)
                if !isUnreachable {
                    guard stackHeight >= 1 else { throw WasmTrap.malformedModule }
                }

            case 0x46...0x4F, 0x51...0x66,
                 0x6A...0x78, 0x7C...0x8A,
                 0x92...0x98, 0xA0...0xA6: // binary numeric / comparison
                if !isUnreachable {
                    try pop(1)
                    code.append(WasmInst(op: op, aux: 0, height: 0, a: 0, imm: 0))
                }

            case 0xFC: // saturating trunc & bulk memory
                let sub = try r.uleb32()
                switch sub {
                case 0...7:
                    if !isUnreachable {
                        guard stackHeight >= 1 else { throw WasmTrap.malformedModule }
                        code.append(WasmInst(op: WasmOp.i32TruncSatF32S + UInt8(sub), aux: 0, height: 0, a: 0, imm: 0))
                    }
                case 10: // memory.copy
                    let dstMem = try r.uleb32()
                    let srcMem = try r.uleb32()
                    guard dstMem == 0 && srcMem == 0 else { throw WasmTrap.malformedModule }
                    if !isUnreachable {
                        try pop(3)
                        code.append(WasmInst(op: WasmOp.memoryCopy, aux: 0, height: 0, a: 0, imm: 0))
                    }
                case 11: // memory.fill
                    let dstMem = try r.uleb32()
                    guard dstMem == 0 else { throw WasmTrap.malformedModule }
                    if !isUnreachable {
                        try pop(3)
                        code.append(WasmInst(op: WasmOp.memoryFill, aux: 0, height: 0, a: 0, imm: 0))
                    }
                default:
                    throw WasmTrap.malformedModule
                }

            default:
                throw WasmTrap.malformedModule
            }
        }

        guard controlStack.isEmpty else { throw WasmTrap.malformedModule }
        return WasmCompiledFunc(
            canonicalTypeId: canonicalTypeIds[Int(typeIndex)],
            paramCount: paramCount,
            resultCount: resultCount,
            localCount: totalLocals,
            nonParamLocalCount: nonParamLocals,
            maxStackDepth: maxStackDepth,
            code: code,
            brTables: brTables
        )
    }
}

private struct WasmReader {
    let bytes: [UInt8]
    var pos: Int = 0

    mutating func u8() throws -> UInt8 {
        guard pos < bytes.count else { throw WasmTrap.malformedModule }
        let b = bytes[pos]
        pos += 1
        return b
    }

    mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
        guard n >= 0 && pos + n <= bytes.count else { throw WasmTrap.malformedModule }
        let slice = bytes[pos..<(pos + n)]
        pos += n
        return slice
    }

    mutating func u32LE() throws -> UInt32 {
        guard pos + 4 <= bytes.count else { throw WasmTrap.malformedModule }
        let v = UInt32(bytes[pos])
            | (UInt32(bytes[pos + 1]) << 8)
            | (UInt32(bytes[pos + 2]) << 16)
            | (UInt32(bytes[pos + 3]) << 24)
        pos += 4
        return v
    }

    mutating func u64LE() throws -> UInt64 {
        let lo = UInt64(try u32LE())
        let hi = UInt64(try u32LE())
        return lo | (hi << 32)
    }

    mutating func uleb32() throws -> UInt32 {
        var result: UInt32 = 0
        var shift: UInt32 = 0
        for _ in 0..<5 {
            let b = try u8()
            result |= UInt32(b & 0x7F) << shift
            if (b & 0x80) == 0 { return result }
            shift += 7
        }
        throw WasmTrap.malformedModule
    }

    mutating func sleb32() throws -> Int32 {
        var result: Int32 = 0
        var shift: Int32 = 0
        for _ in 0..<5 {
            let b = try u8()
            result |= Int32(b & 0x7F) << shift
            shift += 7
            if (b & 0x80) == 0 {
                if shift < 32 && (b & 0x40) != 0 {
                    result |= (~0 << shift)
                }
                return result
            }
        }
        throw WasmTrap.malformedModule
    }

    mutating func sleb64() throws -> Int64 {
        var result: Int64 = 0
        var shift: Int64 = 0
        for _ in 0..<10 {
            let b = try u8()
            result |= Int64(b & 0x7F) << shift
            shift += 7
            if (b & 0x80) == 0 {
                if shift < 64 && (b & 0x40) != 0 {
                    result |= (~0 << shift)
                }
                return result
            }
        }
        throw WasmTrap.malformedModule
    }

    mutating func readConstExpr(globals: [WasmGlobalDef]) throws -> UInt64 {
        let op = try u8()
        let val: UInt64
        switch op {
        case 0x41: val = UInt64(UInt32(bitPattern: try sleb32()))
        case 0x42: val = UInt64(bitPattern: try sleb64())
        case 0x43: val = UInt64(try u32LE())
        case 0x44: val = try u64LE()
        case 0x23:
            let gi = Int(try uleb32())
            guard gi < globals.count else { throw WasmTrap.malformedModule }
            val = globals[gi].initValue
        default:
            throw WasmTrap.malformedModule
        }
        guard try u8() == 0x0B else { throw WasmTrap.malformedModule }
        return val
    }
}

// MARK: - Runtime Instance & Fast Interpreter

private final class WasmLinearMemory {
    var ptr: UnsafeMutablePointer<UInt8>
    var byteLength: Int
    var pages: Int
    let maxPages: Int

    init(minPages: Int, maxPages: Int) {
        self.pages = minPages
        self.maxPages = maxPages
        let len = minPages * WasmSandboxLimits.pageSize
        self.byteLength = len
        let allocSize = max(len, 1)
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: allocSize)
        p.initialize(repeating: 0, count: allocSize)
        self.ptr = p
    }

    deinit {
        ptr.deallocate()
    }

    func grow(deltaPages: Int) -> Int32 {
        let oldPages = pages
        let (newPages, ov) = oldPages.addingReportingOverflow(deltaPages)
        if ov || deltaPages < 0 || newPages > maxPages {
            return -1
        }
        let newLen = newPages * WasmSandboxLimits.pageSize
        if newLen > WasmSandboxLimits.maxLinearMemory {
            return -1
        }
        if deltaPages == 0 {
            return Int32(oldPages)
        }
        let newPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: max(newLen, 1))
        if byteLength > 0 {
            newPtr.initialize(from: ptr, count: byteLength)
        }
        if newLen > byteLength {
            newPtr.advanced(by: byteLength).initialize(repeating: 0, count: newLen - byteLength)
        }
        ptr.deallocate()
        ptr = newPtr
        byteLength = newLen
        pages = newPages
        return Int32(oldPages)
    }
}

private struct CallFrame {
    var funcIndex: Int
    var pc: Int
    var localsBase: Int
    var stackBase: Int
}

internal final class WasmInstance {
    private let module: WasmModule
    private let memory: WasmLinearMemory
    private var globals: [UInt64]
    private var table: [Int32]
    private let stackSlots: Int
    private let stackBuf: UnsafeMutablePointer<UInt64>
    private let frameBuf: UnsafeMutablePointer<CallFrame>
    internal var fuel: UInt64 = WasmSandboxLimits.fuelBudget

    internal init(module: WasmModule) throws {
        self.module = module
        self.memory = WasmLinearMemory(minPages: module.memoryMinPages, maxPages: module.memoryMaxPages)
        self.globals = module.globals.map(\.initValue)
        self.table = [Int32](repeating: -1, count: module.tableMin)
        self.stackSlots = WasmSandboxLimits.maxStackHeight / MemoryLayout<UInt64>.stride
        self.stackBuf = UnsafeMutablePointer<UInt64>.allocate(capacity: stackSlots)
        self.stackBuf.initialize(repeating: 0, count: stackSlots)
        self.frameBuf = UnsafeMutablePointer<CallFrame>.allocate(capacity: WasmSandboxLimits.maxRecursionDepth + 2)
        self.frameBuf.initialize(repeating: CallFrame(funcIndex: 0, pc: 0, localsBase: 0, stackBase: 0), count: WasmSandboxLimits.maxRecursionDepth + 2)

        // Initialize element segments.
        for seg in module.elements {
            guard seg.offset >= 0 && seg.offset + seg.funcIndices.count <= table.count else {
                throw WasmTrap.outOfBoundsMemory
            }
            for (i, fi) in seg.funcIndices.enumerated() {
                table[seg.offset + i] = Int32(fi)
            }
        }

        // Initialize data segments.
        for seg in module.dataSegments {
            guard seg.offset >= 0 && seg.offset + seg.bytes.count <= memory.byteLength else {
                throw WasmTrap.outOfBoundsMemory
            }
            if !seg.bytes.isEmpty {
                seg.bytes.withUnsafeBufferPointer { src in
                    memory.ptr.advanced(by: seg.offset).update(from: src.baseAddress!, count: seg.bytes.count)
                }
            }
        }

        if let start = module.startFunc {
            _ = try call(funcIndex: start, args: [])
        }
    }

    deinit {
        stackBuf.deallocate()
        frameBuf.deallocate()
    }

    internal var liveBytes: Int {
        let tables = globals.capacity * MemoryLayout<UInt64>.stride + table.capacity * MemoryLayout<Int32>.stride
        let frames = (WasmSandboxLimits.maxRecursionDepth + 2) * MemoryLayout<CallFrame>.stride
        return memory.byteLength + WasmSandboxLimits.maxStackHeight + frames + tables
    }

    internal var memoryByteSize: Int {
        memory.byteLength
    }

    internal func writeMemory(offset: Int, bytes: [UInt8]) -> Bool {
        guard offset >= 0 && offset + bytes.count <= memory.byteLength else { return false }
        if !bytes.isEmpty {
            bytes.withUnsafeBufferPointer { src in
                memory.ptr.advanced(by: offset).update(from: src.baseAddress!, count: bytes.count)
            }
        }
        return true
    }

    internal func readMemory(offset: Int, count: Int) -> [UInt8]? {
        guard offset >= 0 && count >= 0 && offset + count <= memory.byteLength else { return nil }
        var out = [UInt8](repeating: 0, count: count)
        if count > 0 {
            out.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.update(from: memory.ptr.advanced(by: offset), count: count)
            }
        }
        return out
    }

    internal func exportedFunc(_ name: String) -> Int? {
        module.funcExports[name]
    }

    internal func call(name: String, args: [UInt64]) throws -> [UInt64] {
        guard let idx = module.funcExports[name] else { throw WasmTrap.malformedModule }
        return try call(funcIndex: idx, args: args)
    }

    // The same guest limits apply to debug hosts. Keep the dispatch loop
    // optimized so per-instruction debug overhead does not exhaust its deadline.
    @_optimize(speed)
    internal func call(funcIndex entryFunc: Int, args: [UInt64]) throws -> [UInt64] {
        let fnMeta = module.fnMeta
        guard entryFunc >= 0 && entryFunc < fnMeta.count else { throw WasmTrap.malformedModule }
        let entryFn = fnMeta[entryFunc]
        guard args.count == entryFn.params else { throw WasmTrap.malformedModule }
        guard entryFn.locals + entryFn.maxStack <= stackSlots else {
            throw WasmTrap.callStackExhausted
        }

        let stack = stackBuf
        let frames = frameBuf
        let allCode = module.codeStorage
        let allBr = module.brTableStorage
        let maxRec = WasmSandboxLimits.maxRecursionDepth
        let maxSlots = stackSlots

        // Prepare entry locals.
        for i in 0..<args.count {
            stack[i] = args[i]
        }
        if entryFn.nonParams > 0 {
            stack.advanced(by: entryFn.params).initialize(repeating: 0, count: entryFn.nonParams)
        }

        var curFunc = entryFunc
        var localsBase = 0
        var stackBase = entryFn.locals
        var sp = stackBase
        var pc = 0
        var codeBase = allCode.advanced(by: fnMeta[curFunc].codeOff)
        var brBase = allBr.advanced(by: fnMeta[curFunc].brOff)
        var frameDepth = 0

        var memPtr = memory.ptr
        var memSize = UInt64(memory.byteLength)
        var remFuel = fuel

        defer { fuel = remFuel }

        return try fnMeta.withUnsafeBufferPointer { fnPtr in
            let funcs = fnPtr.baseAddress!
            let funcCount = fnPtr.count
            return try table.withUnsafeBufferPointer { tblBuf in
                let tblPtr = tblBuf.baseAddress
                let tblCount = tblBuf.count
                return try globals.withUnsafeMutableBufferPointer { globBuf in
                    let globPtr = globBuf.baseAddress

                    while true {
                        let inst = codeBase[pc]
                        pc &+= 1

                        switch inst.op {
                        case WasmOp.fuelCheck:
                            let cost = inst.imm
                            if remFuel < cost {
                                remFuel = 0
                                throw WasmTrap.outOfFuel
                            }
                            remFuel &-= cost

                        case WasmOp.localGet:
                            stack[sp] = stack[localsBase &+ Int(inst.a)]
                            sp &+= 1

                        case WasmOp.localSet:
                            sp &-= 1
                            stack[localsBase &+ Int(inst.a)] = stack[sp]

                        case WasmOp.localTee:
                            stack[localsBase &+ Int(inst.a)] = stack[sp &- 1]

                        case WasmOp.constVal:
                            stack[sp] = inst.imm
                            sp &+= 1

                        case WasmOp.drop:
                            sp &-= 1

                        case WasmOp.select:
                            let c = UInt32(truncatingIfNeeded: stack[sp &- 1])
                            if c == 0 {
                                stack[sp &- 3] = stack[sp &- 2]
                            }
                            sp &-= 2

                        case WasmOp.globalGet:
                            stack[sp] = globPtr![Int(inst.a)]
                            sp &+= 1

                        case WasmOp.globalSet:
                            sp &-= 1
                            globPtr![Int(inst.a)] = stack[sp]

                        // MARK: Control Flow
                        case WasmOp.unreachable:
                            throw WasmTrap.unreachable

                        case WasmOp.jump:
                            pc = Int(inst.a)

                        case WasmOp.brIfZero:
                            sp &-= 1
                            if UInt32(truncatingIfNeeded: stack[sp]) == 0 {
                                pc = Int(inst.a)
                            }

                        case WasmOp.br:
                            let arity = Int(inst.aux)
                            let newBase = stackBase &+ Int(inst.height)
                            if arity == 1 {
                                stack[newBase] = stack[sp &- 1]
                                sp = newBase &+ 1
                            } else if arity == 0 {
                                sp = newBase
                            } else {
                                let src = sp &- arity
                                for i in 0..<arity { stack[newBase &+ i] = stack[src &+ i] }
                                sp = newBase &+ arity
                            }
                            pc = Int(inst.a)

                        case WasmOp.brIf:
                            sp &-= 1
                            if UInt32(truncatingIfNeeded: stack[sp]) != 0 {
                                let arity = Int(inst.aux)
                                let newBase = stackBase &+ Int(inst.height)
                                if arity == 1 {
                                    stack[newBase] = stack[sp &- 1]
                                    sp = newBase &+ 1
                                } else if arity == 0 {
                                    sp = newBase
                                } else {
                                    let src = sp &- arity
                                    for i in 0..<arity { stack[newBase &+ i] = stack[src &+ i] }
                                    sp = newBase &+ arity
                                }
                                pc = Int(inst.a)
                            }

                        case WasmOp.brTable:
                            sp &-= 1
                            let idx = UInt64(UInt32(truncatingIfNeeded: stack[sp]))
                            let count = inst.imm
                            let entry = brBase[Int(inst.a) &+ Int(idx < count ? idx : count)]
                            let arity = Int(entry.arity)
                            if entry.isReturn {
                                if arity == 1 {
                                    stack[localsBase] = stack[sp &- 1]
                                    sp = localsBase &+ 1
                                } else if arity == 0 {
                                    sp = localsBase
                                } else {
                                    let src = sp &- arity
                                    for i in 0..<arity { stack[localsBase &+ i] = stack[src &+ i] }
                                    sp = localsBase &+ arity
                                }
                                if frameDepth == 0 {
                                    var out: [UInt64] = []
                                    out.reserveCapacity(arity)
                                    for i in 0..<arity { out.append(stack[i]) }
                                    return out
                                }
                                frameDepth &-= 1
                                let caller = frames[frameDepth]
                                curFunc = caller.funcIndex
                                pc = caller.pc
                                localsBase = caller.localsBase
                                stackBase = caller.stackBase
                                let cm = funcs[curFunc]
                                codeBase = allCode.advanced(by: cm.codeOff)
                                brBase = allBr.advanced(by: cm.brOff)
                            } else {
                                let newBase = stackBase &+ Int(entry.height)
                                if arity == 1 {
                                    stack[newBase] = stack[sp &- 1]
                                    sp = newBase &+ 1
                                } else if arity == 0 {
                                    sp = newBase
                                } else {
                                    let src = sp &- arity
                                    for i in 0..<arity { stack[newBase &+ i] = stack[src &+ i] }
                                    sp = newBase &+ arity
                                }
                                pc = Int(entry.targetPC)
                            }

                        case WasmOp.returnIf:
                            sp &-= 1
                            if UInt32(truncatingIfNeeded: stack[sp]) != 0 {
                                let arity = Int(inst.aux)
                                if arity == 1 {
                                    stack[localsBase] = stack[sp &- 1]
                                    sp = localsBase &+ 1
                                } else if arity == 0 {
                                    sp = localsBase
                                } else {
                                    let src = sp &- arity
                                    for i in 0..<arity { stack[localsBase &+ i] = stack[src &+ i] }
                                    sp = localsBase &+ arity
                                }
                                if frameDepth == 0 {
                                    var out: [UInt64] = []
                                    out.reserveCapacity(arity)
                                    for i in 0..<arity { out.append(stack[i]) }
                                    return out
                                }
                                frameDepth &-= 1
                                let caller = frames[frameDepth]
                                curFunc = caller.funcIndex
                                pc = caller.pc
                                localsBase = caller.localsBase
                                stackBase = caller.stackBase
                                let cm = funcs[curFunc]
                                codeBase = allCode.advanced(by: cm.codeOff)
                                brBase = allBr.advanced(by: cm.brOff)
                            }

                        case WasmOp.ret:
                            let arity = Int(inst.aux)
                            if arity == 1 {
                                stack[localsBase] = stack[sp &- 1]
                                sp = localsBase &+ 1
                            } else if arity == 0 {
                                sp = localsBase
                            } else {
                                let src = sp &- arity
                                for i in 0..<arity { stack[localsBase &+ i] = stack[src &+ i] }
                                sp = localsBase &+ arity
                            }
                            if frameDepth == 0 {
                                var out: [UInt64] = []
                                out.reserveCapacity(arity)
                                for i in 0..<arity { out.append(stack[i]) }
                                return out
                            }
                            frameDepth &-= 1
                            let caller = frames[frameDepth]
                            curFunc = caller.funcIndex
                            pc = caller.pc
                            localsBase = caller.localsBase
                            stackBase = caller.stackBase
                            let cm = funcs[curFunc]
                            codeBase = allCode.advanced(by: cm.codeOff)
                            brBase = allBr.advanced(by: cm.brOff)

                        case WasmOp.call:
                            if frameDepth >= maxRec {
                                throw WasmTrap.callStackExhausted
                            }
                            let calleeIdx = Int(inst.a)
                            let fm = funcs[calleeIdx]
                            let newLocalsBase = sp &- fm.params
                            let newStackBase = newLocalsBase &+ fm.locals
                            if newStackBase &+ fm.maxStack > maxSlots {
                                throw WasmTrap.callStackExhausted
                            }
                            frames[frameDepth] = CallFrame(funcIndex: curFunc, pc: pc, localsBase: localsBase, stackBase: stackBase)
                            frameDepth &+= 1
                            if fm.nonParams > 0 {
                                let zp = stack.advanced(by: newLocalsBase &+ fm.params)
                                for i in 0..<fm.nonParams { zp[i] = 0 }
                            }
                            curFunc = calleeIdx
                            localsBase = newLocalsBase
                            stackBase = newStackBase
                            sp = newStackBase
                            pc = 0
                            codeBase = allCode.advanced(by: fm.codeOff)
                            brBase = allBr.advanced(by: fm.brOff)

                        case WasmOp.callIndirect:
                            sp &-= 1
                            let elemIdx = Int(UInt32(truncatingIfNeeded: stack[sp]))
                            if elemIdx >= tblCount {
                                throw WasmTrap.undefinedTableElement
                            }
                            let rawFuncIdx = tblPtr![elemIdx]
                            if rawFuncIdx < 0 {
                                throw WasmTrap.uninitializedTableElement
                            }
                            let calleeIdx = Int(rawFuncIdx)
                            if calleeIdx >= funcCount {
                                throw WasmTrap.undefinedTableElement
                            }
                            let fm = funcs[calleeIdx]
                            if fm.canon != inst.a {
                                throw WasmTrap.indirectCallTypeMismatch
                            }
                            if frameDepth >= maxRec {
                                throw WasmTrap.callStackExhausted
                            }
                            let newLocalsBase = sp &- fm.params
                            let newStackBase = newLocalsBase &+ fm.locals
                            if newStackBase &+ fm.maxStack > maxSlots {
                                throw WasmTrap.callStackExhausted
                            }
                            frames[frameDepth] = CallFrame(funcIndex: curFunc, pc: pc, localsBase: localsBase, stackBase: stackBase)
                            frameDepth &+= 1
                            if fm.nonParams > 0 {
                                let zp = stack.advanced(by: newLocalsBase &+ fm.params)
                                for i in 0..<fm.nonParams { zp[i] = 0 }
                            }
                            curFunc = calleeIdx
                            localsBase = newLocalsBase
                            stackBase = newStackBase
                            sp = newStackBase
                            pc = 0
                            codeBase = allCode.advanced(by: fm.codeOff)
                            brBase = allBr.advanced(by: fm.brOff)

                        // MARK: Memory Loads
                        case WasmOp.i32Load, WasmOp.f32Load:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 4 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(loadU32LE(memPtr, Int(addr)))

                        case WasmOp.i64Load, WasmOp.f64Load:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 8 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = loadU64LE(memPtr, Int(addr))

                        case WasmOp.i32Load8S:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 1 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: Int32(Int8(bitPattern: memPtr[Int(addr)]))))

                        case WasmOp.i32Load8U:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 1 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(memPtr[Int(addr)])

                        case WasmOp.i32Load16S:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 2 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: Int32(Int16(bitPattern: loadU16LE(memPtr, Int(addr))))))

                        case WasmOp.i32Load16U:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 2 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(loadU16LE(memPtr, Int(addr)))

                        case WasmOp.i64Load8S:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 1 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(bitPattern: Int64(Int8(bitPattern: memPtr[Int(addr)])))

                        case WasmOp.i64Load8U:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 1 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(memPtr[Int(addr)])

                        case WasmOp.i64Load16S:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 2 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(bitPattern: Int64(Int16(bitPattern: loadU16LE(memPtr, Int(addr)))))

                        case WasmOp.i64Load16U:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 2 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(loadU16LE(memPtr, Int(addr)))

                        case WasmOp.i64Load32S:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 4 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(bitPattern: Int64(Int32(bitPattern: loadU32LE(memPtr, Int(addr)))))

                        case WasmOp.i64Load32U:
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1])) &+ UInt64(inst.a)
                            if addr &+ 4 > memSize { throw WasmTrap.outOfBoundsMemory }
                            stack[sp &- 1] = UInt64(loadU32LE(memPtr, Int(addr)))

                        // MARK: Memory Stores
                        case WasmOp.i32Store, WasmOp.f32Store:
                            sp &-= 2
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp])) &+ UInt64(inst.a)
                            if addr &+ 4 > memSize { throw WasmTrap.outOfBoundsMemory }
                            storeU32LE(memPtr, Int(addr), UInt32(truncatingIfNeeded: stack[sp &+ 1]))

                        case WasmOp.i64Store, WasmOp.f64Store:
                            sp &-= 2
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp])) &+ UInt64(inst.a)
                            if addr &+ 8 > memSize { throw WasmTrap.outOfBoundsMemory }
                            storeU64LE(memPtr, Int(addr), stack[sp &+ 1])

                        case WasmOp.i32Store8, WasmOp.i64Store8:
                            sp &-= 2
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp])) &+ UInt64(inst.a)
                            if addr &+ 1 > memSize { throw WasmTrap.outOfBoundsMemory }
                            memPtr[Int(addr)] = UInt8(truncatingIfNeeded: stack[sp &+ 1])

                        case WasmOp.i32Store16, WasmOp.i64Store16:
                            sp &-= 2
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp])) &+ UInt64(inst.a)
                            if addr &+ 2 > memSize { throw WasmTrap.outOfBoundsMemory }
                            storeU16LE(memPtr, Int(addr), UInt16(truncatingIfNeeded: stack[sp &+ 1]))

                        case WasmOp.i64Store32:
                            sp &-= 2
                            let addr = UInt64(UInt32(truncatingIfNeeded: stack[sp])) &+ UInt64(inst.a)
                            if addr &+ 4 > memSize { throw WasmTrap.outOfBoundsMemory }
                            storeU32LE(memPtr, Int(addr), UInt32(truncatingIfNeeded: stack[sp &+ 1]))

                        case WasmOp.memorySize:
                            stack[sp] = UInt64(memory.pages)
                            sp &+= 1

                        case WasmOp.memoryGrow:
                            let delta = Int(UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let res = memory.grow(deltaPages: delta)
                            memPtr = memory.ptr
                            memSize = UInt64(memory.byteLength)
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: res))

                        case WasmOp.memoryCopy:
                            sp &-= 3
                            let dst = UInt64(UInt32(truncatingIfNeeded: stack[sp]))
                            let src = UInt64(UInt32(truncatingIfNeeded: stack[sp &+ 1]))
                            let n = UInt64(UInt32(truncatingIfNeeded: stack[sp &+ 2]))
                            let copyFuel = n >> 5
                            if remFuel < copyFuel {
                                remFuel = 0
                                throw WasmTrap.outOfFuel
                            }
                            remFuel &-= copyFuel
                            if dst &+ n > memSize || src &+ n > memSize {
                                throw WasmTrap.outOfBoundsMemory
                            }
                            if n > 0 {
                                UnsafeMutableRawPointer(memPtr.advanced(by: Int(dst)))
                                    .copyMemory(from: UnsafeRawPointer(memPtr.advanced(by: Int(src))), byteCount: Int(n))
                            }

                        case WasmOp.memoryFill:
                            sp &-= 3
                            let dst = UInt64(UInt32(truncatingIfNeeded: stack[sp]))
                            let val = UInt8(truncatingIfNeeded: stack[sp &+ 1])
                            let n = UInt64(UInt32(truncatingIfNeeded: stack[sp &+ 2]))
                            let fillFuel = n >> 5
                            if remFuel < fillFuel {
                                remFuel = 0
                                throw WasmTrap.outOfFuel
                            }
                            remFuel &-= fillFuel
                            if dst &+ n > memSize {
                                throw WasmTrap.outOfBoundsMemory
                            }
                            if n > 0 {
                                memPtr.advanced(by: Int(dst)).initialize(repeating: val, count: Int(n))
                            }

                        // MARK: i32 Comparisons
                        case 0x45: // i32.eqz
                            stack[sp &- 1] = UInt32(truncatingIfNeeded: stack[sp &- 1]) == 0 ? 1 : 0
                        case 0x46: // i32.eq
                            sp &-= 1
                            stack[sp &- 1] = UInt32(truncatingIfNeeded: stack[sp &- 1]) == UInt32(truncatingIfNeeded: stack[sp]) ? 1 : 0
                        case 0x47: // i32.ne
                            sp &-= 1
                            stack[sp &- 1] = UInt32(truncatingIfNeeded: stack[sp &- 1]) != UInt32(truncatingIfNeeded: stack[sp]) ? 1 : 0
                        case 0x48: // i32.lt_s
                            sp &-= 1
                            stack[sp &- 1] = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) < Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0
                        case 0x49: // i32.lt_u
                            sp &-= 1
                            stack[sp &- 1] = UInt32(truncatingIfNeeded: stack[sp &- 1]) < UInt32(truncatingIfNeeded: stack[sp]) ? 1 : 0
                        case 0x4A: // i32.gt_s
                            sp &-= 1
                            stack[sp &- 1] = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) > Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0
                        case 0x4B: // i32.gt_u
                            sp &-= 1
                            stack[sp &- 1] = UInt32(truncatingIfNeeded: stack[sp &- 1]) > UInt32(truncatingIfNeeded: stack[sp]) ? 1 : 0
                        case 0x4C: // i32.le_s
                            sp &-= 1
                            stack[sp &- 1] = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) <= Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0
                        case 0x4D: // i32.le_u
                            sp &-= 1
                            stack[sp &- 1] = UInt32(truncatingIfNeeded: stack[sp &- 1]) <= UInt32(truncatingIfNeeded: stack[sp]) ? 1 : 0
                        case 0x4E: // i32.ge_s
                            sp &-= 1
                            stack[sp &- 1] = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) >= Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0
                        case 0x4F: // i32.ge_u
                            sp &-= 1
                            stack[sp &- 1] = UInt32(truncatingIfNeeded: stack[sp &- 1]) >= UInt32(truncatingIfNeeded: stack[sp]) ? 1 : 0

                        // MARK: i64 Comparisons
                        case 0x50: // i64.eqz
                            stack[sp &- 1] = stack[sp &- 1] == 0 ? 1 : 0
                        case 0x51: // i64.eq
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] == stack[sp] ? 1 : 0
                        case 0x52: // i64.ne
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] != stack[sp] ? 1 : 0
                        case 0x53: // i64.lt_s
                            sp &-= 1; stack[sp &- 1] = Int64(bitPattern: stack[sp &- 1]) < Int64(bitPattern: stack[sp]) ? 1 : 0
                        case 0x54: // i64.lt_u
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] < stack[sp] ? 1 : 0
                        case 0x55: // i64.gt_s
                            sp &-= 1; stack[sp &- 1] = Int64(bitPattern: stack[sp &- 1]) > Int64(bitPattern: stack[sp]) ? 1 : 0
                        case 0x56: // i64.gt_u
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] > stack[sp] ? 1 : 0
                        case 0x57: // i64.le_s
                            sp &-= 1; stack[sp &- 1] = Int64(bitPattern: stack[sp &- 1]) <= Int64(bitPattern: stack[sp]) ? 1 : 0
                        case 0x58: // i64.le_u
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] <= stack[sp] ? 1 : 0
                        case 0x59: // i64.ge_s
                            sp &-= 1; stack[sp &- 1] = Int64(bitPattern: stack[sp &- 1]) >= Int64(bitPattern: stack[sp]) ? 1 : 0
                        case 0x5A: // i64.ge_u
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] >= stack[sp] ? 1 : 0

                        // MARK: f32 Comparisons
                        case 0x5B: // f32.eq
                            sp &-= 1
                            stack[sp &- 1] = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) == Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0
                        case 0x5C: // f32.ne
                            sp &-= 1
                            stack[sp &- 1] = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) != Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0
                        case 0x5D: // f32.lt
                            sp &-= 1
                            stack[sp &- 1] = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) < Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0
                        case 0x5E: // f32.gt
                            sp &-= 1
                            stack[sp &- 1] = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) > Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0
                        case 0x5F: // f32.le
                            sp &-= 1
                            stack[sp &- 1] = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) <= Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0
                        case 0x60: // f32.ge
                            sp &-= 1
                            stack[sp &- 1] = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) >= Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp])) ? 1 : 0

                        // MARK: f64 Comparisons
                        case 0x61: // f64.eq
                            sp &-= 1; stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]) == Double(bitPattern: stack[sp]) ? 1 : 0
                        case 0x62: // f64.ne
                            sp &-= 1; stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]) != Double(bitPattern: stack[sp]) ? 1 : 0
                        case 0x63: // f64.lt
                            sp &-= 1; stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]) < Double(bitPattern: stack[sp]) ? 1 : 0
                        case 0x64: // f64.gt
                            sp &-= 1; stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]) > Double(bitPattern: stack[sp]) ? 1 : 0
                        case 0x65: // f64.le
                            sp &-= 1; stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]) <= Double(bitPattern: stack[sp]) ? 1 : 0
                        case 0x66: // f64.ge
                            sp &-= 1; stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]) >= Double(bitPattern: stack[sp]) ? 1 : 0

                        // MARK: i32 Arithmetic
                        case 0x67: // i32.clz
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]).leadingZeroBitCount)
                        case 0x68: // i32.ctz
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]).trailingZeroBitCount)
                        case 0x69: // i32.popcnt
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]).nonzeroBitCount)
                        case 0x6A: // i32.add
                            sp &-= 1
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) &+ UInt32(truncatingIfNeeded: stack[sp]))
                        case 0x6B: // i32.sub
                            sp &-= 1
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) &- UInt32(truncatingIfNeeded: stack[sp]))
                        case 0x6C: // i32.mul
                            sp &-= 1
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) &* UInt32(truncatingIfNeeded: stack[sp]))
                        case 0x6D: // i32.div_s
                            sp &-= 1
                            let a = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let b = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp]))
                            if b == 0 { throw WasmTrap.divisionByZero }
                            if a == Int32.min && b == -1 { throw WasmTrap.integerOverflow }
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: a / b))
                        case 0x6E: // i32.div_u
                            sp &-= 1
                            let a = UInt32(truncatingIfNeeded: stack[sp &- 1])
                            let b = UInt32(truncatingIfNeeded: stack[sp])
                            if b == 0 { throw WasmTrap.divisionByZero }
                            stack[sp &- 1] = UInt64(a / b)
                        case 0x6F: // i32.rem_s
                            sp &-= 1
                            let a = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let b = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp]))
                            if b == 0 { throw WasmTrap.divisionByZero }
                            stack[sp &- 1] = (a == Int32.min && b == -1) ? 0 : UInt64(UInt32(bitPattern: a % b))
                        case 0x70: // i32.rem_u
                            sp &-= 1
                            let a = UInt32(truncatingIfNeeded: stack[sp &- 1])
                            let b = UInt32(truncatingIfNeeded: stack[sp])
                            if b == 0 { throw WasmTrap.divisionByZero }
                            stack[sp &- 1] = UInt64(a % b)
                        case 0x71: // i32.and
                            sp &-= 1
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) & UInt32(truncatingIfNeeded: stack[sp]))
                        case 0x72: // i32.or
                            sp &-= 1
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) | UInt32(truncatingIfNeeded: stack[sp]))
                        case 0x73: // i32.xor
                            sp &-= 1
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) ^ UInt32(truncatingIfNeeded: stack[sp]))
                        case 0x74: // i32.shl
                            sp &-= 1
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) &<< UInt32(truncatingIfNeeded: stack[sp]))
                        case 0x75: // i32.shr_s
                            sp &-= 1
                            let a = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let b = Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp]))
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: a &>> b))
                        case 0x76: // i32.shr_u
                            sp &-= 1
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) &>> UInt32(truncatingIfNeeded: stack[sp]))
                        case 0x77: // i32.rotl
                            sp &-= 1
                            let a = UInt32(truncatingIfNeeded: stack[sp &- 1])
                            let k = UInt32(truncatingIfNeeded: stack[sp]) & 31
                            stack[sp &- 1] = UInt64(k == 0 ? a : (a << k) | (a >> (32 &- k)))
                        case 0x78: // i32.rotr
                            sp &-= 1
                            let a = UInt32(truncatingIfNeeded: stack[sp &- 1])
                            let k = UInt32(truncatingIfNeeded: stack[sp]) & 31
                            stack[sp &- 1] = UInt64(k == 0 ? a : (a >> k) | (a << (32 &- k)))

                        // MARK: i64 Arithmetic
                        case 0x79: // i64.clz
                            stack[sp &- 1] = UInt64(stack[sp &- 1].leadingZeroBitCount)
                        case 0x7A: // i64.ctz
                            stack[sp &- 1] = UInt64(stack[sp &- 1].trailingZeroBitCount)
                        case 0x7B: // i64.popcnt
                            stack[sp &- 1] = UInt64(stack[sp &- 1].nonzeroBitCount)
                        case 0x7C: // i64.add
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] &+ stack[sp]
                        case 0x7D: // i64.sub
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] &- stack[sp]
                        case 0x7E: // i64.mul
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] &* stack[sp]
                        case 0x7F: // i64.div_s
                            sp &-= 1
                            let a = Int64(bitPattern: stack[sp &- 1])
                            let b = Int64(bitPattern: stack[sp])
                            if b == 0 { throw WasmTrap.divisionByZero }
                            if a == Int64.min && b == -1 { throw WasmTrap.integerOverflow }
                            stack[sp &- 1] = UInt64(bitPattern: a / b)
                        case 0x80: // i64.div_u
                            sp &-= 1
                            let b = stack[sp]
                            if b == 0 { throw WasmTrap.divisionByZero }
                            stack[sp &- 1] = stack[sp &- 1] / b
                        case 0x81: // i64.rem_s
                            sp &-= 1
                            let a = Int64(bitPattern: stack[sp &- 1])
                            let b = Int64(bitPattern: stack[sp])
                            if b == 0 { throw WasmTrap.divisionByZero }
                            stack[sp &- 1] = (a == Int64.min && b == -1) ? 0 : UInt64(bitPattern: a % b)
                        case 0x82: // i64.rem_u
                            sp &-= 1
                            let b = stack[sp]
                            if b == 0 { throw WasmTrap.divisionByZero }
                            stack[sp &- 1] = stack[sp &- 1] % b
                        case 0x83: // i64.and
                            sp &-= 1; stack[sp &- 1] &= stack[sp]
                        case 0x84: // i64.or
                            sp &-= 1; stack[sp &- 1] |= stack[sp]
                        case 0x85: // i64.xor
                            sp &-= 1; stack[sp &- 1] ^= stack[sp]
                        case 0x86: // i64.shl
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] &<< stack[sp]
                        case 0x87: // i64.shr_s
                            sp &-= 1
                            stack[sp &- 1] = UInt64(bitPattern: Int64(bitPattern: stack[sp &- 1]) &>> Int64(bitPattern: stack[sp]))
                        case 0x88: // i64.shr_u
                            sp &-= 1; stack[sp &- 1] = stack[sp &- 1] &>> stack[sp]
                        case 0x89: // i64.rotl
                            sp &-= 1
                            let a = stack[sp &- 1]
                            let k = stack[sp] & 63
                            stack[sp &- 1] = k == 0 ? a : (a << k) | (a >> (64 &- k))
                        case 0x8A: // i64.rotr
                            sp &-= 1
                            let a = stack[sp &- 1]
                            let k = stack[sp] & 63
                            stack[sp &- 1] = k == 0 ? a : (a >> k) | (a << (64 &- k))

                        // MARK: f32 Arithmetic
                        case 0x8B: // f32.abs
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) & 0x7FFF_FFFF)
                        case 0x8C: // f32.neg
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]) ^ 0x8000_0000)
                        case 0x8D: // f32.ceil
                            stack[sp &- 1] = UInt64(Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])).rounded(.up).bitPattern)
                        case 0x8E: // f32.floor
                            stack[sp &- 1] = UInt64(Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])).rounded(.down).bitPattern)
                        case 0x8F: // f32.trunc
                            stack[sp &- 1] = UInt64(Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])).rounded(.towardZero).bitPattern)
                        case 0x90: // f32.nearest
                            stack[sp &- 1] = UInt64(Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])).rounded(.toNearestOrEven).bitPattern)
                        case 0x91: // f32.sqrt
                            stack[sp &- 1] = UInt64(Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])).squareRoot().bitPattern)
                        case 0x92: // f32.add
                            sp &-= 1
                            let r = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) + Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp]))
                            stack[sp &- 1] = UInt64(r.bitPattern)
                        case 0x93: // f32.sub
                            sp &-= 1
                            let r = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) - Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp]))
                            stack[sp &- 1] = UInt64(r.bitPattern)
                        case 0x94: // f32.mul
                            sp &-= 1
                            let r = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) * Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp]))
                            stack[sp &- 1] = UInt64(r.bitPattern)
                        case 0x95: // f32.div
                            sp &-= 1
                            let r = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1])) / Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp]))
                            stack[sp &- 1] = UInt64(r.bitPattern)
                        case 0x96: // f32.min
                            sp &-= 1
                            let a = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let b = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp]))
                            stack[sp &- 1] = UInt64(wasmMinF32(a, b).bitPattern)
                        case 0x97: // f32.max
                            sp &-= 1
                            let a = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let b = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp]))
                            stack[sp &- 1] = UInt64(wasmMaxF32(a, b).bitPattern)
                        case 0x98: // f32.copysign
                            sp &-= 1
                            let a = UInt32(truncatingIfNeeded: stack[sp &- 1])
                            let b = UInt32(truncatingIfNeeded: stack[sp])
                            stack[sp &- 1] = UInt64((a & 0x7FFF_FFFF) | (b & 0x8000_0000))

                        // MARK: f64 Arithmetic
                        case 0x99: // f64.abs
                            stack[sp &- 1] &= 0x7FFF_FFFF_FFFF_FFFF
                        case 0x9A: // f64.neg
                            stack[sp &- 1] ^= 0x8000_0000_0000_0000
                        case 0x9B: // f64.ceil
                            stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]).rounded(.up).bitPattern
                        case 0x9C: // f64.floor
                            stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]).rounded(.down).bitPattern
                        case 0x9D: // f64.trunc
                            stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]).rounded(.towardZero).bitPattern
                        case 0x9E: // f64.nearest
                            stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]).rounded(.toNearestOrEven).bitPattern
                        case 0x9F: // f64.sqrt
                            stack[sp &- 1] = Double(bitPattern: stack[sp &- 1]).squareRoot().bitPattern
                        case 0xA0: // f64.add
                            sp &-= 1; stack[sp &- 1] = (Double(bitPattern: stack[sp &- 1]) + Double(bitPattern: stack[sp])).bitPattern
                        case 0xA1: // f64.sub
                            sp &-= 1; stack[sp &- 1] = (Double(bitPattern: stack[sp &- 1]) - Double(bitPattern: stack[sp])).bitPattern
                        case 0xA2: // f64.mul
                            sp &-= 1; stack[sp &- 1] = (Double(bitPattern: stack[sp &- 1]) * Double(bitPattern: stack[sp])).bitPattern
                        case 0xA3: // f64.div
                            sp &-= 1; stack[sp &- 1] = (Double(bitPattern: stack[sp &- 1]) / Double(bitPattern: stack[sp])).bitPattern
                        case 0xA4: // f64.min
                            sp &-= 1
                            stack[sp &- 1] = wasmMinF64(Double(bitPattern: stack[sp &- 1]), Double(bitPattern: stack[sp])).bitPattern
                        case 0xA5: // f64.max
                            sp &-= 1
                            stack[sp &- 1] = wasmMaxF64(Double(bitPattern: stack[sp &- 1]), Double(bitPattern: stack[sp])).bitPattern
                        case 0xA6: // f64.copysign
                            sp &-= 1
                            stack[sp &- 1] = (stack[sp &- 1] & 0x7FFF_FFFF_FFFF_FFFF) | (stack[sp] & 0x8000_0000_0000_0000)

                        // MARK: Conversions & Sign Extensions
                        case 0xA7: // i32.wrap_i64
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]))
                        case 0xA8: // i32.trunc_f32_s
                            let x = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            if x.isNaN { throw WasmTrap.invalidConversionToInteger }
                            if x < -2_147_483_648.0 || x >= 2_147_483_648.0 { throw WasmTrap.integerOverflow }
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: Int32(x.rounded(.towardZero))))
                        case 0xA9: // i32.trunc_f32_u
                            let x = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            if x.isNaN { throw WasmTrap.invalidConversionToInteger }
                            if x <= -1.0 || x >= 4_294_967_296.0 { throw WasmTrap.integerOverflow }
                            let t = x.rounded(.towardZero)
                            stack[sp &- 1] = UInt64(t == 0 ? 0 : UInt32(t))
                        case 0xAA: // i32.trunc_f64_s
                            let x = Double(bitPattern: stack[sp &- 1])
                            if x.isNaN { throw WasmTrap.invalidConversionToInteger }
                            if x <= -2_147_483_649.0 || x >= 2_147_483_648.0 { throw WasmTrap.integerOverflow }
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: Int32(x.rounded(.towardZero))))
                        case 0xAB: // i32.trunc_f64_u
                            let x = Double(bitPattern: stack[sp &- 1])
                            if x.isNaN { throw WasmTrap.invalidConversionToInteger }
                            if x <= -1.0 || x >= 4_294_967_296.0 { throw WasmTrap.integerOverflow }
                            let t = x.rounded(.towardZero)
                            stack[sp &- 1] = UInt64(t == 0 ? 0 : UInt32(t))
                        case 0xAC: // i64.extend_i32_s
                            stack[sp &- 1] = UInt64(bitPattern: Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))))
                        case 0xAD: // i64.extend_i32_u
                            stack[sp &- 1] = UInt64(UInt32(truncatingIfNeeded: stack[sp &- 1]))
                        case 0xAE: // i64.trunc_f32_s
                            let x = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            if x.isNaN { throw WasmTrap.invalidConversionToInteger }
                            if x < -9_223_372_036_854_775_808.0 || x >= 9_223_372_036_854_775_808.0 { throw WasmTrap.integerOverflow }
                            stack[sp &- 1] = UInt64(bitPattern: Int64(x.rounded(.towardZero)))
                        case 0xAF: // i64.trunc_f32_u
                            let x = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            if x.isNaN { throw WasmTrap.invalidConversionToInteger }
                            if x <= -1.0 || x >= 18_446_744_073_709_551_616.0 { throw WasmTrap.integerOverflow }
                            let t = x.rounded(.towardZero)
                            stack[sp &- 1] = t == 0 ? 0 : UInt64(t)
                        case 0xB0: // i64.trunc_f64_s
                            let x = Double(bitPattern: stack[sp &- 1])
                            if x.isNaN { throw WasmTrap.invalidConversionToInteger }
                            if x < -9_223_372_036_854_775_808.0 || x >= 9_223_372_036_854_775_808.0 { throw WasmTrap.integerOverflow }
                            stack[sp &- 1] = UInt64(bitPattern: Int64(x.rounded(.towardZero)))
                        case 0xB1: // i64.trunc_f64_u
                            let x = Double(bitPattern: stack[sp &- 1])
                            if x.isNaN { throw WasmTrap.invalidConversionToInteger }
                            if x <= -1.0 || x >= 18_446_744_073_709_551_616.0 { throw WasmTrap.integerOverflow }
                            let t = x.rounded(.towardZero)
                            stack[sp &- 1] = t == 0 ? 0 : UInt64(t)
                        case 0xB2: // f32.convert_i32_s
                            stack[sp &- 1] = UInt64(Float(Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))).bitPattern)
                        case 0xB3: // f32.convert_i32_u
                            stack[sp &- 1] = UInt64(Float(UInt32(truncatingIfNeeded: stack[sp &- 1])).bitPattern)
                        case 0xB4: // f32.convert_i64_s
                            stack[sp &- 1] = UInt64(Float(Int64(bitPattern: stack[sp &- 1])).bitPattern)
                        case 0xB5: // f32.convert_i64_u
                            stack[sp &- 1] = UInt64(Float(stack[sp &- 1]).bitPattern)
                        case 0xB6: // f32.demote_f64
                            stack[sp &- 1] = UInt64(Float(Double(bitPattern: stack[sp &- 1])).bitPattern)
                        case 0xB7: // f64.convert_i32_s
                            stack[sp &- 1] = Double(Int32(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))).bitPattern
                        case 0xB8: // f64.convert_i32_u
                            stack[sp &- 1] = Double(UInt32(truncatingIfNeeded: stack[sp &- 1])).bitPattern
                        case 0xB9: // f64.convert_i64_s
                            stack[sp &- 1] = Double(Int64(bitPattern: stack[sp &- 1])).bitPattern
                        case 0xBA: // f64.convert_i64_u
                            stack[sp &- 1] = Double(stack[sp &- 1]).bitPattern
                        case 0xBB: // f64.promote_f32
                            stack[sp &- 1] = Double(Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))).bitPattern
                        case 0xC0: // i32.extend8_s
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: Int32(Int8(truncatingIfNeeded: stack[sp &- 1]))))
                        case 0xC1: // i32.extend16_s
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: Int32(Int16(truncatingIfNeeded: stack[sp &- 1]))))
                        case 0xC2: // i64.extend8_s
                            stack[sp &- 1] = UInt64(bitPattern: Int64(Int8(truncatingIfNeeded: stack[sp &- 1])))
                        case 0xC3: // i64.extend16_s
                            stack[sp &- 1] = UInt64(bitPattern: Int64(Int16(truncatingIfNeeded: stack[sp &- 1])))
                        case 0xC4: // i64.extend32_s
                            stack[sp &- 1] = UInt64(bitPattern: Int64(Int32(truncatingIfNeeded: stack[sp &- 1])))

                        // MARK: Saturating Truncations (0xFC 0..7)
                        case WasmOp.i32TruncSatF32S:
                            let x = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let r: Int32
                            if x.isNaN { r = 0 }
                            else if x < -2_147_483_648.0 { r = Int32.min }
                            else if x >= 2_147_483_648.0 { r = Int32.max }
                            else { r = Int32(x.rounded(.towardZero)) }
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: r))
                        case WasmOp.i32TruncSatF32U:
                            let x = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let r: UInt32
                            if x.isNaN || x <= 0.0 { r = 0 }
                            else if x >= 4_294_967_296.0 { r = UInt32.max }
                            else { r = UInt32(x.rounded(.towardZero)) }
                            stack[sp &- 1] = UInt64(r)
                        case WasmOp.i32TruncSatF64S:
                            let x = Double(bitPattern: stack[sp &- 1])
                            let r: Int32
                            if x.isNaN { r = 0 }
                            else if x <= -2_147_483_648.0 { r = Int32.min }
                            else if x >= 2_147_483_648.0 { r = Int32.max }
                            else { r = Int32(x.rounded(.towardZero)) }
                            stack[sp &- 1] = UInt64(UInt32(bitPattern: r))
                        case WasmOp.i32TruncSatF64U:
                            let x = Double(bitPattern: stack[sp &- 1])
                            let r: UInt32
                            if x.isNaN || x <= 0.0 { r = 0 }
                            else if x >= 4_294_967_296.0 { r = UInt32.max }
                            else { r = UInt32(x.rounded(.towardZero)) }
                            stack[sp &- 1] = UInt64(r)
                        case WasmOp.i64TruncSatF32S:
                            let x = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let r: Int64
                            if x.isNaN { r = 0 }
                            else if x < -9_223_372_036_854_775_808.0 { r = Int64.min }
                            else if x >= 9_223_372_036_854_775_808.0 { r = Int64.max }
                            else { r = Int64(x.rounded(.towardZero)) }
                            stack[sp &- 1] = UInt64(bitPattern: r)
                        case WasmOp.i64TruncSatF32U:
                            let x = Float(bitPattern: UInt32(truncatingIfNeeded: stack[sp &- 1]))
                            let r: UInt64
                            if x.isNaN || x <= 0.0 { r = 0 }
                            else if x >= 18_446_744_073_709_551_616.0 { r = UInt64.max }
                            else { r = UInt64(x.rounded(.towardZero)) }
                            stack[sp &- 1] = r
                        case WasmOp.i64TruncSatF64S:
                            let x = Double(bitPattern: stack[sp &- 1])
                            let r: Int64
                            if x.isNaN { r = 0 }
                            else if x < -9_223_372_036_854_775_808.0 { r = Int64.min }
                            else if x >= 9_223_372_036_854_775_808.0 { r = Int64.max }
                            else { r = Int64(x.rounded(.towardZero)) }
                            stack[sp &- 1] = UInt64(bitPattern: r)
                        case WasmOp.i64TruncSatF64U:
                            let x = Double(bitPattern: stack[sp &- 1])
                            let r: UInt64
                            if x.isNaN || x <= 0.0 { r = 0 }
                            else if x >= 18_446_744_073_709_551_616.0 { r = UInt64.max }
                            else { r = UInt64(x.rounded(.towardZero)) }
                            stack[sp &- 1] = r

                        default:
                            throw WasmTrap.unreachable
                        }
                    }
                }
            }
        }
    }
}

@inline(__always)
private func loadU16LE(_ p: UnsafeMutablePointer<UInt8>, _ o: Int) -> UInt16 {
    UInt16(p[o]) | (UInt16(p[o &+ 1]) << 8)
}

@inline(__always)
private func loadU32LE(_ p: UnsafeMutablePointer<UInt8>, _ o: Int) -> UInt32 {
    UInt32(p[o])
        | (UInt32(p[o &+ 1]) << 8)
        | (UInt32(p[o &+ 2]) << 16)
        | (UInt32(p[o &+ 3]) << 24)
}

@inline(__always)
private func loadU64LE(_ p: UnsafeMutablePointer<UInt8>, _ o: Int) -> UInt64 {
    UInt64(loadU32LE(p, o)) | (UInt64(loadU32LE(p, o &+ 4)) << 32)
}

@inline(__always)
private func storeU16LE(_ p: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: UInt16) {
    p[o] = UInt8(truncatingIfNeeded: v)
    p[o &+ 1] = UInt8(truncatingIfNeeded: v >> 8)
}

@inline(__always)
private func storeU32LE(_ p: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: UInt32) {
    p[o] = UInt8(truncatingIfNeeded: v)
    p[o &+ 1] = UInt8(truncatingIfNeeded: v >> 8)
    p[o &+ 2] = UInt8(truncatingIfNeeded: v >> 16)
    p[o &+ 3] = UInt8(truncatingIfNeeded: v >> 24)
}

@inline(__always)
private func storeU64LE(_ p: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: UInt64) {
    storeU32LE(p, o, UInt32(truncatingIfNeeded: v))
    storeU32LE(p, o &+ 4, UInt32(truncatingIfNeeded: v >> 32))
}

@inline(__always)
private func wasmMinF32(_ a: Float, _ b: Float) -> Float {
    if a.isNaN || b.isNaN { return .nan }
    if a == 0 && b == 0 {
        return (a.sign == .minus || b.sign == .minus) ? -0.0 : 0.0
    }
    return a < b ? a : b
}

@inline(__always)
private func wasmMaxF32(_ a: Float, _ b: Float) -> Float {
    if a.isNaN || b.isNaN { return .nan }
    if a == 0 && b == 0 {
        return (a.sign == .plus || b.sign == .plus) ? 0.0 : -0.0
    }
    return a > b ? a : b
}

@inline(__always)
private func wasmMinF64(_ a: Double, _ b: Double) -> Double {
    if a.isNaN || b.isNaN { return .nan }
    if a == 0 && b == 0 {
        return (a.sign == .minus || b.sign == .minus) ? -0.0 : 0.0
    }
    return a < b ? a : b
}

@inline(__always)
private func wasmMaxF64(_ a: Double, _ b: Double) -> Double {
    if a.isNaN || b.isNaN { return .nan }
    if a == 0 && b == 0 {
        return (a.sign == .plus || b.sign == .plus) ? 0.0 : -0.0
    }
    return a > b ? a : b
}

// MARK: - Shared Module & Sandbox Wrapper

private final class SharedWasmModuleBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var cached: WasmModule?

    static let shared = SharedWasmModuleBox()

    func get() -> WasmModule? {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        guard let compressed = MathResources.loadResource(name: "ratex-math.wasm", ext: "deflate"),
              let wasmBytes = MathDeflate.inflateRawDeflate(
                  compressed, maxBytes: WasmSandboxLimits.maxWasmInflateBytes
              ),
              let module = try? WasmModule(bytes: wasmBytes) else { return nil }
        cached = module
        return module
    }
}

/// Reusable guest sandbox holding one compiled `ratex-math.wasm` module and one live instance.
/// Recycles the instance automatically on trap, OOM, fuel exhaustion, wire error, or >8 MiB memory.
internal final class MathSandbox {
    private let module: WasmModule
    private var instance: WasmInstance?
    private let instanceLease = MemoryLease.empty(gauge: MathCacheLimits.gauge)
    var moduleBytes: Int { Int(module.lease.bytes) }
    var liveBytes: Int { moduleBytes + Int(instanceLease.bytes) }
    private let allocInputFunc: Int
    private let renderTexFunc: Int
    private let outPtrFunc: Int
    internal var lastFuelConsumed: UInt64 = 0
    internal var instanceGeneration: UInt64 = 0

    internal init?() {
        guard let mod = SharedWasmModuleBox.shared.get(),
              let allocIdx = mod.funcExports["alloc_input"],
              let renderIdx = mod.funcExports["render_tex"],
              let outIdx = mod.funcExports["out_ptr"]
        else {
            return nil
        }
        self.module = mod
        self.allocInputFunc = allocIdx
        self.renderTexFunc = renderIdx
        self.outPtrFunc = outIdx

    }

    private func ensureInstance() -> WasmInstance? {
        if let inst = instance { return inst }
        guard let fresh = try? WasmInstance(module: module) else { return nil }
        instance = fresh
        instanceGeneration &+= 1
        // RaTeX lazily initializes its static lookup tables on first use. Warm
        // only the trusted literal, before processing any user-supplied bytes.
        // evalWire meters this initialization independently and recycles traps.
        guard evalWire("x") != nil, instance === fresh else {
            recycle()
            return nil
        }
        lastFuelConsumed = 0
        return fresh
    }

    internal func releaseInstance() {
        instance = nil
        instanceLease.set(0)
    }

    internal func recycle() { releaseInstance() }

    /// Runs `tex` inside the Wasm sandbox and returns the raw (still untrusted) `RM01` wire bytes.
    internal func evalWire(
        _ tex: String,
        fuelBudget: UInt64 = WasmSandboxLimits.fuelBudget
    ) -> [UInt8]? {
        guard !tex.isEmpty, tex.utf8.count <= WasmSandboxLimits.maxInputBytes,
              let inst = ensureInstance() else { return nil }
        defer { instanceLease.set(Int64(instance?.liveBytes ?? 0)) }
        let utf8 = Array(tex.utf8)
        inst.fuel = fuelBudget

        let ptr: UInt32
        do {
            let res = try inst.call(funcIndex: allocInputFunc, args: [UInt64(UInt32(utf8.count))])
            guard let first = res.first else {
                recycle()
                return nil
            }
            ptr = UInt32(truncatingIfNeeded: first)
            if ptr == 0 {
                return nil
            }
        } catch {
            lastFuelConsumed = fuelBudget &- inst.fuel
            recycle()
            return nil
        }

        guard inst.writeMemory(offset: Int(ptr), bytes: utf8) else {
            recycle()
            return nil
        }

        let outLen: Int
        do {
            let res = try inst.call(funcIndex: renderTexFunc, args: [UInt64(UInt32(utf8.count))])
            lastFuelConsumed = fuelBudget &- inst.fuel
            guard let first = res.first else {
                recycle()
                return nil
            }
            let n = Int(UInt32(truncatingIfNeeded: first))
            if n == 0 {
                if inst.memoryByteSize > WasmSandboxLimits.recycleMemoryBytes {
                    recycle()
                }
                return nil
            }
            guard n <= MathWire.maxWireBytes else {
                recycle()
                return nil
            }
            outLen = n
        } catch {
            lastFuelConsumed = fuelBudget &- inst.fuel
            recycle()
            return nil
        }

        let outPtr: UInt32
        do {
            let res = try inst.call(funcIndex: outPtrFunc, args: [])
            guard let first = res.first else {
                recycle()
                return nil
            }
            outPtr = UInt32(truncatingIfNeeded: first)
        } catch {
            recycle()
            return nil
        }

        guard let outBytes = inst.readMemory(offset: Int(outPtr), count: outLen) else {
            recycle()
            return nil
        }
        if inst.memoryByteSize > WasmSandboxLimits.recycleMemoryBytes {
            recycle()
        }
        return outBytes
    }

    internal func renderOne(
        _ tex: String,
        bodyPt: Float,
        ink: Color,
        scale: Float,
        deadlineSeconds: Double = WasmSandboxLimits.wallDeadlineSeconds
    ) -> MathRaster.Rasterized? {
        guard ensureInstance() != nil else { return nil }
        MathRaster.prewarm()
        let start = ContinuousClock.now
        guard let bytes = evalWire(tex) else { return nil }
        if elapsedSeconds(since: start) > deadlineSeconds {
            return nil
        }
        guard let dl = MathWire.decode(bytes) else {
            recycle()
            return nil
        }
        if elapsedSeconds(since: start) > deadlineSeconds {
            return nil
        }
        guard let rast = MathRaster.rasterize(dl, bodyPt: bodyPt, ink: ink, scale: scale) else {
            return nil
        }
        if elapsedSeconds(since: start) > deadlineSeconds {
            return nil
        }
        return rast
    }
}

@inline(__always)
private func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
    let d = start.duration(to: ContinuousClock.now)
    return Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
}
