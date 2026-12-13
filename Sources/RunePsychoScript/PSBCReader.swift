// PsychoScript module_bytes.rs, format 3. All multibyte fields are little
// endian. Indices on the wire are UInt32, including on a 32-bit WASI guest.
import Foundation

extension PSBC {
    struct Reader {
        private let bytes: [UInt8]
        let path: String
        private(set) var offset = 24
        var remaining: Int { bytes.count - offset }

        init(_ bytes: [UInt8], path: String) {
            self.bytes = bytes
            self.path = path
        }

        func invalid(_ reason: String) -> ScriptError {
            .syntax("\(path): invalid precompiled module: \(reason) at byte \(offset)")
        }

        mutating func byte() throws -> UInt8 {
            guard offset < bytes.count else { throw invalid("truncated data") }
            defer { offset += 1 }
            return bytes[offset]
        }

        mutating func flag() throws -> Bool {
            let value = try byte()
            guard value <= 1 else { throw invalid("invalid boolean") }
            return value != 0
        }

        mutating func unsigned() throws -> UInt32 {
            var value: UInt32 = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                let b = try byte()
                if shift == 28 && b > 15 { break }
                value |= UInt32(b & 127) << shift
                if b < 128 { return value }
            }
            throw invalid("invalid integer")
        }

        mutating func signed() throws -> UInt32 {
            let n = try unsigned()
            return (n >> 1) ^ (0 &- (n & 1))
        }

        mutating func count(_ minimum: Int = 1, limit: Int = .max) throws -> Int {
            guard let n = try Int(exactly: unsigned()), n <= limit, n <= remaining / minimum else {
                throw invalid("invalid length")
            }
            return n
        }

        mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
            guard n <= remaining else { throw invalid("truncated data") }
            defer { offset += n }
            return bytes[offset..<(offset + n)]
        }

        mutating func string() throws -> String {
            let size = try count(limit: maxModuleBytes)
            guard let text = try String(validating: take(size), as: UTF8.self) else {
                throw invalid("invalid UTF-8")
            }
            return text
        }

        mutating func arithmetic() throws -> UInt32 {
            let op = try byte()
            guard op <= 10 else { throw invalid("invalid arithmetic operator") }
            return UInt32(op)
        }

        mutating func instruction() throws -> Instruction {
            guard let op = try PSOpcode(rawValue: byte()) else { throw invalid("unknown opcode") }
            var a: UInt32 = 0, b: UInt32 = 0, c: UInt32 = 0
            switch op.operands {
            case .none: break
            case .unsigned: a = try unsigned()
            case .signed: a = try signed()
            case .flag: a = try flag() ? 1 : 0
            case .byte: a = try UInt32(byte())
            case .pair: a = try unsigned(); b = try unsigned()
            case .signedSecond: a = try unsigned(); b = try signed()
            case .flagSecond: a = try unsigned(); b = try flag() ? 1 : 0
            case .byteSecond: a = try unsigned(); b = try UInt32(byte())
            case .byteAndPair: a = try UInt32(byte()); b = try unsigned(); c = try unsigned()
            case .pairWithByte: a = try unsigned(); b = try UInt32(byte()); c = try unsigned()
            case .mathSigned: a = try arithmetic(); b = try signed()
            case .mathPair: a = try arithmetic(); b = try unsigned(); c = try unsigned()
            case .mathLocal: a = try arithmetic(); b = try unsigned()
            case .mathSignedJump: a = try arithmetic(); b = try signed(); c = try unsigned()
            }
            return Instruction(op: op, a: a, b: b, c: c)
        }

        mutating func module(format: UInt64) throws -> CompiledModule {
            let name = try string()
            guard name.utf8.elementsEqual(path.utf8) else {
                throw ScriptError.syntax("\(path): precompiled module name '\(name)' does not match path")
            }

            let source = try string()
            let flags = try byte()
            if format == localID || format == legacyID {
                guard flags == 0, format == localID ? remaining == 0 : remaining >= 12 else {
                    throw invalid("invalid source payload")
                }
                return try CompiledModule(name: name, body: source)
            }

            guard flags & ~7 == 0 else { throw invalid("unknown source flags") }
            let stripped = flags & 4 != 0
            guard !stripped || source.isEmpty else { throw invalid("stripped source must be empty") }
            let lineOffset = flags & 2 != 0 ? try unsigned() : 0
            let program = try readProgram(source: source)
            guard remaining == 0 else { throw invalid("trailing data") }
            try program.validate(path: path, length: source.utf8.count)

            // Keep the original source and its diagnostics when present. A
            // stripped module has only the checked portable instruction stream.
            if !stripped { return try CompiledModule(name: name, body: source) }
            return try CompiledModule(name: name, body: program.wrapper(name: path, lineOffset: lineOffset),
                                      stripSource: true)
        }
    }

    struct Instruction {
        let op: PSOpcode
        let a: UInt32
        let b: UInt32
        let c: UInt32
    }

    struct Prototype {
        let name, params, length, locals: UInt32
        let flags, kind: UInt8
        let captures: [Capture]
        let code: [Instruction]
        let positions: [UInt32]
    }

    struct Capture {
        let upvalue: Bool
        let index: UInt32
    }

    struct Program {
        let strings: [String]
        let atoms: [UInt32]
        let constants: [String]
        let globals: [UInt32]
        let templates: [String]
        let prototypes: [Prototype]
    }
}

extension PSBC.Reader {
    private mutating func strings() throws -> [String] {
        let bytes = try take(count(limit: maxModuleBytes))
        var result = PSBC.baseStrings
        var start = bytes.startIndex
        for _ in 0..<(try count(limit: 4_000_000 - result.count)) {
            let n = try tableLength(available: bytes.endIndex - start)
            guard let str = String(validating: bytes[start..<(start + n)], as: UTF8.self) else {
                throw invalid("invalid string table boundary")
            }
            result.append(str)
            start += n
        }
        guard start == bytes.endIndex else { throw invalid("unused string table bytes") }
        return result
    }

    // A delta length indexes the text blob preceding this table. It is
    // independent of how many bytes remain after the length itself.
    private mutating func tableLength(available: Int) throws -> Int {
        guard let n = try Int(exactly: unsigned()), n <= available else { throw invalid("invalid string offset") }
        return n
    }

    private mutating func index(_ bound: Int) throws -> UInt32 {
        let i = try unsigned()
        guard i < bound else { throw invalid("index out of bounds") }
        return i
    }

    private mutating func atom(_ atoms: [UInt32]) throws -> UInt32 {
        let i = try index(atoms.count)
        guard atoms[Int(i)] != UInt32.max else { throw invalid("invalid atom") }
        return i
    }

    private mutating func constant(_ stringCount: Int) throws -> String {
        switch try byte() {
        case 0: return "void 0"
        case 1: return "null"
        case 2: return "false"
        case 3: return "true"
        case 4:
            let bits = try take(8).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let value = Double(bitPattern: bits)
            if value.isNaN { return "NaN" }
            if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
            return String(value)
        case 5: return "strings[\(try index(stringCount))]"
        default: throw invalid("unknown literal")
        }
    }

    private mutating func bigInt() throws -> String {
        let sign = try byte()
        if sign == 0 { return "0n" }
        guard sign <= 2 else { throw invalid("invalid bigint sign") }
        let capacity = ((1 << 20) - 64) / 8
        let magnitude = try take(count(limit: capacity + 1))
        if magnitude.count > capacity {
            guard magnitude.last == 0 || (sign == 2 && magnitude.last == 1 && magnitude.dropLast().allSatisfy({ $0 == 0 })) else {
                throw invalid("bigint exceeds capacity")
            }
        }
        guard !magnitude.isEmpty else { return "0n" }
        let hex = Array("0123456789abcdef".utf8)
        var digits = [UInt8]()
        digits.reserveCapacity(magnitude.count * 2)
        for value in magnitude.reversed() {
            digits.append(hex[Int(value >> 4)])
            digits.append(hex[Int(value & 15)])
        }
        return (sign == 1 ? "0x" : "-0x") + String(decoding: digits, as: UTF8.self) + "n"
    }

    private mutating func template(_ stringCount: Int) throws -> String {
        var cooked: [String] = []
        for _ in 0..<(try count()) {
            cooked.append(try flag() ? "strings[\(try index(stringCount))]" : "void 0")
        }
        guard try count() == cooked.count else { throw invalid("invalid template length") }
        var raw: [String] = []
        for _ in cooked { raw.append("strings[\(try index(stringCount))]") }
        return "template([\(cooked.joined(separator: ","))],[\(raw.joined(separator: ","))])"
    }

    mutating func readProgram(source: String) throws -> PSBC.Program {
        let strings = try strings()
        var atoms = PSBC.baseAtoms
        for _ in 0..<(try count(limit: 4_000_000 - atoms.count)) { atoms.append(try index(strings.count)) }
        _ = try flag() // names_constructor is a Rust VM optimization.
        var constants: [String] = []
        for _ in 0..<(try count()) { constants.append(try constant(strings.count)) }
        var last: UInt32?
        for _ in 0..<(try count(2)) {
            let slot = try index(constants.count)
            guard last.map({ $0 < slot }) ?? true, constants[Int(slot)] == "void 0" else {
                throw invalid("invalid bigint slot")
            }
            constants[Int(slot)] = try bigInt()
            last = slot
        }

        var globals: [UInt32] = []
        for _ in 0..<(try count()) { globals.append(try atom(atoms)) }
        var templates: [String] = []
        for _ in 0..<(try count(2)) { templates.append(try template(strings.count)) }
        var prototypes: [PSBC.Prototype] = []
        let sourceBytes = Array(source.utf8)
        for _ in 0..<(try count(10)) {
            prototypes.append(try prototype(entry: prototypes.isEmpty, atoms: atoms, source: sourceBytes))
        }
        guard !prototypes.isEmpty else { throw invalid("missing entry point") }
        return PSBC.Program(strings: strings, atoms: atoms, constants: constants, globals: globals,
                            templates: templates, prototypes: prototypes)
    }

    private mutating func prototype(entry: Bool, atoms: [UInt32], source: [UInt8]) throws -> PSBC.Prototype {
        let name = try atom(atoms)
        let params = try unsigned(), length = try unsigned(), locals = try unsigned()
        let flags = try byte(), kind = try byte()
        guard params <= locals, locals <= 65_535, flags & 8 == 0, kind <= 2 else {
            throw invalid("invalid function signature")
        }
        if entry {
            guard flags == 16, params == 0, length == 0, kind == 0 else { throw invalid("invalid module entry") }
        } else if flags & 16 != 0 { throw invalid("duplicate module entry") }
        if try flag() {
            let start = try unsigned(), end = try unsigned()
            func boundary(_ index: UInt32) -> Bool {
                index == source.count || (index < source.count && source[Int(index)] & 0xc0 != 0x80)
            }
            guard start <= end, boundary(start), boundary(end) else { throw invalid("invalid source span") }
        }
        var captures: [PSBC.Capture] = []
        let count = try count(2)
        if entry && count != 0 { throw invalid("module entry cannot capture variables") }
        for _ in 0..<count {
            captures.append(try PSBC.Capture(upvalue: flag(), index: unsigned()))
        }
        var code: [PSBC.Instruction] = []
        for _ in 0..<(try self.count(2)) { code.append(try instruction()) }
        guard let end = code.last?.op, end == .returnValue || end == .throwError else {
            throw invalid("unterminated function")
        }
        var position: UInt32 = 0
        var positions: [UInt32] = []
        for _ in code {
            position &+= try signed()
            positions.append(position)
        }

        // Callee labels and property lookup sites are optional diagnostics.
        for isSite in [false, true] {
            var lastPC: UInt32?
            for _ in 0..<(try self.count(isSite ? 3 : 2)) {
                let pc = try index(code.count)
                guard lastPC.map({ $0 < pc }) ?? true else { throw invalid("invalid call site") }
                lastPC = pc
                if isSite {
                    _ = try unsigned()
                    _ = try unsigned()
                } else {
                    _ = try string()
                }
            }
        }
        return PSBC.Prototype(name: name, params: params, length: length, locals: locals, flags: flags, kind: kind,
                              captures: captures, code: code, positions: positions)
    }
}
